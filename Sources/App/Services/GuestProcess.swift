import Foundation
import Darwin
import CryptoKit

// MARK: - Результат запуска гостевого процесса

struct GuestRunOutcome {
    var exitCode: Int32? = nil
    /// 0 — завершился exit'ом, 1 — SIGSEGV, 2 — SIGILL, 3 — остановлен (abort/таймаут)
    var faultKind: Int = 0
    var faultAddress: UInt64 = 0
    var faultPC: UInt64 = 0
    var faultInsn: UInt64 = 0
    var traceTail: [String] = []
    var errorText: String? = nil
    var notes: [String] = []
    var abortedByTimeout: Bool = false
}

/// Собирает вывод гостя и отдаёт в UI пачками не чаще ~12 раз в секунду:
/// иначе потоковый гость (yes, cat большого файла) завалит главный поток.
final class GuestOutputPump {
    private let lock = NSLock()
    private var pending = Data()
    private var scheduled = false
    private let onMain: (String) -> Void

    init(onMain: @escaping (String) -> Void) {
        self.onMain = onMain
    }

    func append(_ bytes: [UInt8]) {
        lock.lock()
        pending.append(contentsOf: bytes)
        let shouldSchedule = !scheduled
        scheduled = true
        lock.unlock()
        if shouldSchedule {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.flush()
            }
        }
    }

    func finish() {
        flush()
    }

    private func flush() {
        lock.lock()
        let data = pending
        pending.removeAll(keepingCapacity: true)
        scheduled = false
        lock.unlock()
        if !data.isEmpty {
            onMain(String(decoding: data, as: UTF8.self))
        }
    }
}

/// Контекст колбэка моста: держит диспетчер и трейс последних syscall'ов.
final class GuestRunBox {
    let dispatcher: SyscallDispatcher
    private var trace: [String] = []
    private let traceLimit = 600
    var timedOut: Bool = false

    init(dispatcher: SyscallDispatcher) {
        self.dispatcher = dispatcher
    }

    func dispatch(num: Int64, args: [Int64]) -> Int64 {
        // Вызывается только с гостевого потока внутри обработчика сигнала: лок не нужен
        // и вреден (повторный вход из сигнала — deadlock). Трейс читается после guest_run.
        let outcome = dispatcher.handle(number: Int(num), args: args.map { UInt64(bitPattern: $0) })
        let name = SyscallTable.lookup(Int(num))?.name ?? "?"
        let resultText: String
        switch outcome {
        case .value(let value):
            resultText = "→ \(value)"
        case .exit(let code):
            resultText = "→ exit(\(code))"
        }
        trace.append("#\(num) \(name) \(args[0]) \(args[1]) \(args[2]) \(resultText)")
        if trace.count > traceLimit {
            trace.removeFirst(trace.count - traceLimit)
        }
        switch outcome {
        case .value(let value):
            return value
        case .exit:
            return Int64.min // магический код выхода для C-моста
        }
    }

    func traceTail(_ count: Int) -> [String] {
        Array(trace.suffix(count))
    }
}

@_cdecl("guestSyscallEntry")
func guestSyscallEntry(_ num: Int64, _ a0: Int64, _ a1: Int64, _ a2: Int64,
                       _ a3: Int64, _ a4: Int64, _ a5: Int64,
                       _ ctx: UnsafeMutableRawPointer?) -> Int64 {
    guard let ctx = ctx else { return -38 }
    let box = Unmanaged<GuestRunBox>.fromOpaque(ctx).takeUnretainedValue()
    return box.dispatch(num: num, args: [a0, a1, a2, a3, a4, a5])
}

// MARK: - Образ, смапленный в настоящую память процесса

private struct MappedImage {
    var hostBase: UInt64
    var bias: UInt64 // hostBase - alignedMinVaddr (wrapping)
    var alignedMinVaddr: UInt64
    var length: Int
    var phdrVaddr: UInt64 // адрес phdr'ов в виртуальных координатах программы
    var phNum: UInt64
    var entryHost: UInt64
    var fixedAtVaddr: Bool

    func hostAddress(ofVaddr vaddr: UInt64) -> UInt64 {
        vaddr &+ bias
    }
}

// MARK: - Раннер

enum GuestProcessRunner {
    private static let svcMask: UInt32 = 0xFFE0_001F
    private static let svcOpcode: UInt32 = 0xD400_0001
    private static let brkOpcode: UInt32 = 0xD420_0000
    private static let runTimeoutSeconds: Double = 60

    static func run(rootfs: URL, guestPath: String, args: [String], cwd: String,
                    onOutput: @escaping (String) -> Void) -> GuestRunOutcome {
        var outcome = GuestRunOutcome()
        let vfs = VirtualFS(root: rootfs)
        let hostURL = vfs.url(forNormalized: guestPath)
        guard FileManager.default.fileExists(atPath: hostURL.path) else {
            outcome.errorText = "Файл не найден в RootFS: \(guestPath)"
            return outcome
        }
        let data: Data
        do {
            data = try Data(contentsOf: hostURL)
        } catch {
            outcome.errorText = "Не удалось прочитать \(guestPath): \(error.localizedDescription)"
            return outcome
        }
        guard data.count < 256 * 1024 * 1024 else {
            outcome.errorText = "Файл слишком большой для запуска: \(data.count / 1024 / 1024) МБ"
            return outcome
        }
        let info: ELFInfo
        do {
            info = try ELFParser.parse(data: data)
        } catch {
            outcome.errorText = "Не ELF-файл"
            return outcome
        }
        guard info.isAArch64 else {
            outcome.errorText = "Не AArch64 (\(info.machine)) — запуск невозможен"
            return outcome
        }
        guard !info.segments.isEmpty else {
            outcome.errorText = "В ELF нет сегментов PT_LOAD"
            return outcome
        }

        func unmap(_ image: MappedImage) {
            guest_munmap(UnsafeMutableRawPointer(bitPattern: UInt(image.hostBase)), image.length)
        }

        let aotDir = rootfs.deletingLastPathComponent().appendingPathComponent("aot-cache", isDirectory: true)
        guard let mappedMain = mapImage(data: data, info: info, preferFixed: true, aotCacheDir: aotDir) else {
            outcome.errorText = "Не удалось выделить память под образ (errno \(guest_last_errno())). На iOS исполнению кода нужен JIT-entitlement у приложения (сайдлоадер с JIT)."
            return outcome
        }
        let mainImage = mappedMain.image
        outcome.notes.append(mappedMain.fromCache
            ? "AOT-кэш: главная программа уже переведена (svc→brk), взят закэшированный образ"
            : "AOT: главная программа переведена сейчас (svc→brk) и закэширована для следующих запусков")
        if mainImage.fixedAtVaddr {
            outcome.notes.append("Образ загружен по родному адресу 0x\(String(mainImage.alignedMinVaddr, radix: 16))")
        } else if info.elfTypeCode == 2 {
            outcome.notes.append("Фиксированный адрес 0x\(String(mainImage.alignedMinVaddr, radix: 16)) недоступен — образ по bias 0x\(String(mainImage.bias, radix: 16)); абсолютные ссылки могут упасть, трейс покажет где")
        } else {
            outcome.notes.append("Образ (PIE) загружен со сдвигом bias 0x\(String(mainImage.bias, radix: 16))")
        }

        var entryHost = mainImage.entryHost
        var atBase: UInt64 = 0
        var interpImage: MappedImage? = nil

        if let interpPath = info.interpreter {
            let normalizedInterp = vfs.normalize(interpPath, cwd: "/") ?? interpPath
            let interpURL = vfs.url(forNormalized: normalizedInterp)
            guard FileManager.default.fileExists(atPath: interpURL.path) else {
                unmap(mainImage)
                outcome.errorText = "Интерпретатор \(interpPath) не найден в RootFS"
                return outcome
            }
            do {
                let interpData = try Data(contentsOf: interpURL)
                let interpInfo = try ELFParser.parse(data: interpData)
                guard let mappedInterp = mapImage(data: interpData, info: interpInfo, preferFixed: false, aotCacheDir: aotDir) else {
                    unmap(mainImage)
                    outcome.errorText = "Не удалось загрузить интерпретатор \(interpPath) (errno \(guest_last_errno()))"
                    return outcome
                }
                let img = mappedInterp.image
                interpImage = img
                entryHost = img.entryHost
                atBase = img.hostBase
                outcome.notes.append("Динамический запуск: интерпретатор musl \(interpPath) по адресу 0x\(String(img.hostBase, radix: 16)), библиотеки он подгрузит сам через наши syscall'и")
                outcome.notes.append(mappedInterp.fromCache
                    ? "AOT-кэш: интерпретатор уже переведён, взят из кэша"
                    : "AOT: интерпретатор переведён сейчас и закэширован")
            } catch {
                unmap(mainImage)
                outcome.errorText = "Интерпретатор \(interpPath) не читается как ELF"
                return outcome
            }
        }

        // Гостевой стек: строки сверху вниз, затем argc/argv/envpenv/auxv.
        let stackSize = 8 * 1024 * 1024
        guard let stackMapped = guest_mmap_any(stackSize + 4096) else {
            unmap(mainImage)
            if let interpImage = interpImage { unmap(interpImage) }
            outcome.errorText = "Не удалось выделить гостевой стек (errno \(guest_last_errno()))"
            return outcome
        }
        // Защитная страница снизу стека: переполнение ловится как SIGSEGV, а не краш.
        _ = guest_mprotect(stackMapped, 4096, 0)
        let stackPtr = stackMapped.advanced(by: 4096)
        let stackBase = UInt64(UInt(bitPattern: stackPtr))
        let argvAll = [guestPath] + args
        let envStrings = [
            "PATH=/bin:/usr/bin:/sbin:/usr/sbin",
            "HOME=/root",
            "TERM=xterm-256color",
            "USER=root",
        ]

        var auxv: [(UInt64, UInt64)] = [
            (3, mainImage.hostAddress(ofVaddr: mainImage.phdrVaddr)), // AT_PHDR
            (4, 56),                                                    // AT_PHENT
            (5, mainImage.phNum),                                       // AT_PHNUM
            (6, 4096),                                                  // AT_PAGESZ
            (7, atBase),                                                // AT_BASE
            (8, 0),                                                     // AT_FLAGS
            (9, mainImage.entryHost),                                   // AT_ENTRY
            (11, UInt64(Darwin.getuid())),                              // AT_UID
            (12, UInt64(Darwin.geteuid())),                             // AT_EUID
            (13, UInt64(Darwin.getgid())),                              // AT_GID
            (14, UInt64(Darwin.getegid())),                             // AT_EGID
            (16, 0),                                                    // AT_HWCAP
            (17, 100),                                                  // AT_CLKTCK
            (23, 0),                                                    // AT_SECURE
        ]

        var cursor = stackBase + UInt64(stackSize)
        func pushBytes(_ bytes: [UInt8]) -> UInt64 {
            cursor -= UInt64(bytes.count)
            let dest = UnsafeMutableRawPointer(bitPattern: UInt(cursor))!
            bytes.withUnsafeBufferPointer { src in
                Darwin.memcpy(dest, src.baseAddress!, bytes.count)
            }
            return cursor
        }
        func pushString(_ string: String) -> UInt64 {
            var bytes = [UInt8](string.utf8)
            bytes.append(0)
            return pushBytes(bytes)
        }

        let execfnPtr = pushString(guestPath)
        let envPtrs: [UInt64] = envStrings.map { pushString($0) }
        let argvPtrs: [UInt64] = argvAll.map { pushString($0) }
        var randomBytes = [UInt8](repeating: 0, count: 16)
        randomBytes.withUnsafeMutableBufferPointer { Darwin.arc4random_buf($0.baseAddress, 16) }
        let randomPtr = pushBytes(randomBytes)

        auxv.append((25, randomPtr))  // AT_RANDOM
        auxv.append((31, execfnPtr))  // AT_EXECFN
        auxv.append((0, 0))           // AT_NULL

        let slots = 1 + (argvPtrs.count + 1) + (envPtrs.count + 1) + auxv.count
        let sp = (cursor &- UInt64(slots * 8)) & ~UInt64(0xF)
        let stackSlotPtr = UnsafeMutableRawPointer(bitPattern: UInt(sp))!
        var slot = 0
        func putSlot(_ value: UInt64) {
            stackSlotPtr.storeBytes(of: value, toByteOffset: slot * 8, as: UInt64.self)
            slot += 1
        }
        putSlot(UInt64(argvPtrs.count))
        for ptrValue in argvPtrs { putSlot(ptrValue) }
        putSlot(0)
        for ptrValue in envPtrs { putSlot(ptrValue) }
        putSlot(0)
        for pair in auxv {
            putSlot(pair.0)
            putSlot(pair.1)
        }

        // Диспетчер в прямом режиме: гостевые указатели — настоящие хостовые.
        let memory = GuestMemory(baseAddress: 0, size: 0)
        let dispatcher = SyscallDispatcher(memory: memory, vfs: vfs, cwd: cwd)
        dispatcher.directMode = true
        dispatcher.stdinEOF = true
        dispatcher.registerRegion(start: mainImage.hostBase, length: mainImage.length)
        if let interp = interpImage {
            dispatcher.registerRegion(start: interp.hostBase, length: interp.length)
        }
        dispatcher.registerRegion(start: stackBase, length: stackSize)
        let pump = GuestOutputPump(onMain: onOutput)
        dispatcher.stdoutSink = { bytes in pump.append(bytes) }
        dispatcher.stderrSink = { bytes in pump.append(bytes) }

        let box = GuestRunBox(dispatcher: dispatcher)
        let ctxPtr = Unmanaged.passUnretained(box).toOpaque()
        let fnPtr = unsafeBitCast(guestSyscallEntry, to: guest_syscall_fn_t.self)

        let timeoutWork = DispatchWorkItem {
            box.timedOut = true
            guest_request_abort()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + runTimeoutSeconds, execute: timeoutWork)

        var exitCode: Int32 = 0
        var faultAddress: UInt64 = 0
        var faultPC: UInt64 = 0
        var faultInsn: UInt64 = 0
        let rc = guest_run(entryHost, sp, fnPtr, ctxPtr, &exitCode, &faultAddress, &faultPC, &faultInsn)
        timeoutWork.cancel()

        outcome.faultKind = Int(rc)
        outcome.exitCode = exitCode
        outcome.faultAddress = faultAddress
        outcome.faultPC = faultPC
        outcome.faultInsn = faultInsn
        outcome.abortedByTimeout = box.timedOut
        outcome.traceTail = box.traceTail(25)
        pump.finish()

        // Снимает образ, интерпретатор, стек и все mmap гостя одной операцией.
        dispatcher.teardown()
        return outcome
    }

    /// AOT: возвращает образ файла с уже переведёнными svc->brk.
    /// Ключ кэша — SHA-256 исходного файла: совпал хэш — берём готовый образ с диска,
    /// не сканируем заново. Иначе патчим сейчас и кладём в кэш для следующих запусков.
    private static func aotBytes(data: Data, info: ELFInfo, cacheDir: URL) -> (bytes: Data, fromCache: Bool) {
        let key = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let fm = FileManager.default
        try? fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let cacheURL = cacheDir.appendingPathComponent(key + ".img")
        if let cached = try? Data(contentsOf: cacheURL), cached.count == data.count {
            return (cached, true)
        }
        var patched = [UInt8](data)
        for segment in info.segments where (segment.flags & 1) == 1 && segment.filesz >= 4 {
            var fileOff = Int(segment.offset)
            let end = fileOff + Int(segment.filesz) - 4
            while fileOff <= end && fileOff + 4 <= patched.count {
                let word = UInt32(patched[fileOff])
                    | UInt32(patched[fileOff + 1]) << 8
                    | UInt32(patched[fileOff + 2]) << 16
                    | UInt32(patched[fileOff + 3]) << 24
                if word & svcMask == svcOpcode {
                    // brk #0 = 0xD4200000, little-endian: 00 00 20 D4
                    patched[fileOff] = 0x00
                    patched[fileOff + 1] = 0x00
                    patched[fileOff + 2] = 0x20
                    patched[fileOff + 3] = 0xD4
                }
                fileOff += 4
            }
        }
        let patchedData = Data(patched)
        try? patchedData.write(to: cacheURL, options: .atomic)
        return (patchedData, false)
    }

    /// Маппит сегменты ELF в настоящую память и копирует уже AOT-переведённые данные.
    private static func mapImage(data: Data, info: ELFInfo, preferFixed: Bool, aotCacheDir: URL) -> (image: MappedImage, fromCache: Bool)? {
        let pageMask: UInt64 = ~UInt64(0xFFF)
        let alignedMin = (info.segments.map { $0.vaddr }.min() ?? 0) & pageMask
        let maxEndRaw = info.segments.map { $0.vaddr + $0.memsz }.max() ?? 0
        let alignedMax = (maxEndRaw + 0xFFF) & pageMask
        let span = alignedMax &- alignedMin
        guard span > 0 && span < 512 * 1024 * 1024 else { return nil }
        let length = Int(span)

        var ptr: UnsafeMutableRawPointer? = nil
        var fixed = false
        if preferFixed && info.elfTypeCode == 2 {
            ptr = guest_mmap_fixed(alignedMin, length)
            fixed = ptr != nil
        }
        if ptr == nil {
            ptr = guest_mmap_any(length)
            fixed = false
        }
        guard let base = ptr else { return nil }
        let hostBase = UInt64(UInt(bitPattern: base))
        let bias = hostBase &- alignedMin

        let (imageBytes, fromCache) = aotBytes(data: data, info: info, cacheDir: aotCacheDir)
        imageBytes.withUnsafeBytes { raw in
            guard let srcBase = raw.baseAddress else { return }
            for segment in info.segments where segment.filesz > 0 {
                let destOff = Int(segment.vaddr - alignedMin)
                let srcOff = Int(segment.offset)
                let count = Int(segment.filesz)
                guard srcOff + count <= imageBytes.count, destOff + count <= length else { continue }
                Darwin.memcpy(base.advanced(by: destOff), srcBase.advanced(by: srcOff), count)
            }
        }

        // phoff/phnum читаем из заголовка напрямую (в ELFInfo их нет).
        func readU64(_ offset: Int) -> UInt64 {
            guard offset + 8 <= data.count else { return 0 }
            return data.withUnsafeBytes { raw in
                raw.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            }
        }
        func readU16(_ offset: Int) -> UInt64 {
            guard offset + 2 <= data.count else { return 0 }
            return UInt64(data.withUnsafeBytes { raw in
                raw.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
            })
        }
        let phoff = readU64(32)
        let phNum = readU16(56)
        var phdrVaddr = alignedMin + phoff
        for segment in info.segments {
            if phoff >= segment.offset && phoff + phNum * 56 <= segment.offset + segment.filesz {
                phdrVaddr = segment.vaddr + (phoff - segment.offset)
                break
            }
        }

        let entryVaddr = info.entry != 0 ? info.entry : alignedMin
        return (image: MappedImage(
            hostBase: hostBase,
            bias: bias,
            alignedMinVaddr: alignedMin,
            length: length,
            phdrVaddr: phdrVaddr,
            phNum: phNum,
            entryHost: entryVaddr &+ bias,
            fixedAtVaddr: fixed && bias == 0
        ), fromCache: fromCache)
    }
}
