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
    var pendingExec: ExecRequest? = nil
    var rootfs: URL? = nil
    var vfs: VirtualFS? = nil
    private(set) var extraNotes: [String] = []
    private let boxLock = NSLock() // трейс/pendingExec могут писаться с нескольких гостевых потоков

    init(dispatcher: SyscallDispatcher) {
        self.dispatcher = dispatcher
    }

    func addExtraNote(_ note: String) {
        boxLock.lock()
        extraNotes.append(note)
        boxLock.unlock()
    }

    func takePendingExec() -> ExecRequest? {
        boxLock.lock()
        let req = pendingExec
        pendingExec = nil
        boxLock.unlock()
        return req
    }

    func dispatch(num: Int64, args: [Int64], afterPC: UInt64) -> Int64 {
        // Вызывается с гостевого потока: из signal-обработчика (brk-путь, лок вреден — см. гард
        // в мосте) или обычным вызовом из AOT-стаба (прямой путь). Трейс читается после guest_run.
        let outcome = dispatcher.handle(number: Int(num),
                                        args: args.map { UInt64(bitPattern: $0) },
                                        afterPC: afterPC)
        let name = SyscallTable.lookup(Int(num))?.name ?? "?"
        let resultText: String
        switch outcome {
        case .value(let value):
            resultText = "→ \(value)"
        case .exit(let code):
            resultText = "→ exit(\(code))"
        case .exec(let req):
            resultText = "→ execve(\(req.path))"
        }
        boxLock.lock()
        trace.append("#\(num) \(name) \(args[0]) \(args[1]) \(args[2]) \(resultText)")
        if trace.count > traceLimit {
            trace.removeFirst(trace.count - traceLimit)
        }
        boxLock.unlock()
        switch outcome {
        case .value(let value):
            return value
        case .exit(let code):
            guest_set_exit_code(code)
            return Int64.min // сентинел выхода для C-моста
        case .exec(let req):
            boxLock.lock()
            pendingExec = req
            boxLock.unlock()
            return Int64.min + 1 // сентинел execve для C-моста
        }
    }

    func traceTail(_ count: Int) -> [String] {
        Array(trace.suffix(count))
    }
}

@_cdecl("guestSyscallEntry")
func guestSyscallEntry(_ num: Int64, _ a0: Int64, _ a1: Int64, _ a2: Int64,
                       _ a3: Int64, _ a4: Int64, _ a5: Int64,
                       _ afterPC: UInt64,
                       _ ctx: UnsafeMutableRawPointer?) -> Int64 {
    guard let ctx = ctx else { return -38 }
    let box = Unmanaged<GuestRunBox>.fromOpaque(ctx).takeUnretainedValue()
    return box.dispatch(num: num, args: [a0, a1, a2, a3, a4, a5], afterPC: afterPC)
}

/// Резолвер execve для гостевых потоков (fork-ребёнок сразу делает execve):
/// мост longjmp'нулся сюда из потока — грузим новую программу из pendingExec
/// бокса, регистрируем образы и отдаём entry/sp. Старые образы потока не снимаем
/// (утекают до конца процесса — приемлемо для exec-цепочек).
@_cdecl("guestExecResolve")
func guestExecResolve(_ ctx: UnsafeMutableRawPointer?,
                      _ entryOut: UnsafeMutablePointer<UInt64>?,
                      _ spOut: UnsafeMutablePointer<UInt64>?) -> Int64 {
    guard let ctx = ctx, let entryOut = entryOut, let spOut = spOut else { return -1 }
    let box = Unmanaged<GuestRunBox>.fromOpaque(ctx).takeUnretainedValue()
    guard let req = box.takePendingExec(), let rootfs = box.rootfs, let vfs = box.vfs else { return -1 }
    let (prep, error) = GuestProcessRunner.prepareProgram(rootfs: rootfs, vfs: vfs,
                                                          guestPath: req.path, argvAll: req.argv,
                                                          envStrings: req.envp, cwd: box.dispatcher.cwd)
    guard let prep = prep else {
        box.addExtraNote("execve \(req.path) в потоке гостя не удался: \(error ?? "?")")
        return -1
    }
    box.dispatcher.registerRegion(start: prep.mainImage.hostBase, length: prep.mainImage.length)
    if let interp = prep.interpImage {
        box.dispatcher.registerRegion(start: interp.hostBase, length: interp.length)
    }
    box.dispatcher.registerRegion(start: prep.stackBase, length: prep.stackSize)
    box.addExtraNote("execve в потоке гостя: \(req.path)")
    entryOut.pointee = prep.entryHost
    spOut.pointee = prep.sp
    return 0
}

// MARK: - Образ, смапленный в настоящую память процесса

struct MappedImage {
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

    // MARK: - Подготовка программы (начальный старт и execve)

    struct PreparedProgram {
        var entryHost: UInt64
        var sp: UInt64
        var mainImage: MappedImage
        var interpImage: MappedImage?
        var stackPtr: UnsafeMutableRawPointer // база маппинга целиком (с guard-страницей)
        var stackLength: Int                    // с guard-страницей
        var stackBase: UInt64                   // usable-стек за guard-страницей
        var stackSize: Int
        var notes: [String] = []
    }

    static func unmapPrepared(_ prep: PreparedProgram) {
        guest_munmap(UnsafeMutableRawPointer(bitPattern: UInt(prep.mainImage.hostBase)), prep.mainImage.length)
        if let interp = prep.interpImage {
            guest_munmap(UnsafeMutableRawPointer(bitPattern: UInt(interp.hostBase)), interp.length)
        }
        guest_munmap(prep.stackPtr, prep.stackLength)
    }

    private static func mapNote(kind: String, fromCache: Bool, direct: Bool) -> String {
        let mode = direct ? "прямые вызовы стабов syscall'ов" : "brk-trap режим (прямые стабы недоступны)"
        return "AOT: \(kind) — \(mode), образ\(fromCache ? " из кэша" : " переведён сейчас")"
    }

    static func prepareProgram(rootfs: URL, vfs: VirtualFS, guestPath: String,
                               argvAll: [String], envStrings: [String],
                               cwd: String) -> (prepared: PreparedProgram?, error: String?) {
        func fail(_ message: String) -> (PreparedProgram?, String?) { return (nil, message) }
        let hostURL = vfs.url(forNormalized: guestPath)
        guard FileManager.default.fileExists(atPath: hostURL.path) else {
            return fail("Файл не найден в RootFS: \(guestPath)")
        }
        let data: Data
        do {
            data = try Data(contentsOf: hostURL)
        } catch {
            return fail("Не удалось прочитать \(guestPath): \(error.localizedDescription)")
        }
        guard data.count < 256 * 1024 * 1024 else {
            return fail("Файл слишком большой для запуска: \(data.count / 1024 / 1024) МБ")
        }
        let info: ELFInfo
        do {
            info = try ELFParser.parse(data: data)
        } catch {
            return fail("Не ELF-файл: \(guestPath)")
        }
        guard info.isAArch64 else {
            return fail("Не AArch64 (\(info.machine)) — запуск невозможен: \(guestPath)")
        }
        guard !info.segments.isEmpty else {
            return fail("В ELF нет сегментов PT_LOAD: \(guestPath)")
        }

        var notes: [String] = []
        let aotDir = rootfs.deletingLastPathComponent().appendingPathComponent("aot-cache", isDirectory: true)
        guard let mappedMain = mapImage(data: data, info: info, preferFixed: true, aotCacheDir: aotDir) else {
            return fail("Не удалось выделить память под образ (errno \(guest_last_errno())). На iOS исполнению кода нужен JIT-entitlement у приложения (сайдлоадер с JIT).")
        }
        let mainImage = mappedMain.image
        notes.append(mapNote(kind: "главная программа", fromCache: mappedMain.fromCache, direct: mappedMain.direct))
        if mainImage.fixedAtVaddr {
            notes.append("Образ загружен по родному адресу 0x\(String(mainImage.alignedMinVaddr, radix: 16))")
        } else if info.elfTypeCode == 2 {
            notes.append("Фиксированный адрес 0x\(String(mainImage.alignedMinVaddr, radix: 16)) недоступен — образ по bias 0x\(String(mainImage.bias, radix: 16)); абсолютные ссылки могут упасть, трейс покажет где")
        } else {
            notes.append("Образ (PIE) загружен со сдвигом bias 0x\(String(mainImage.bias, radix: 16))")
        }

        var entryHost = mainImage.entryHost
        var atBase: UInt64 = 0
        var interpImage: MappedImage? = nil

        if let interpPath = info.interpreter {
            let normalizedInterp = vfs.normalize(interpPath, cwd: "/") ?? interpPath
            let interpURL = vfs.url(forNormalized: normalizedInterp)
            guard FileManager.default.fileExists(atPath: interpURL.path) else {
                guest_munmap(UnsafeMutableRawPointer(bitPattern: UInt(mainImage.hostBase)), mainImage.length)
                return fail("Интерпретатор \(interpPath) не найден в RootFS")
            }
            do {
                let interpData = try Data(contentsOf: interpURL)
                let interpInfo = try ELFParser.parse(data: interpData)
                guard let mappedInterp = mapImage(data: interpData, info: interpInfo, preferFixed: false, aotCacheDir: aotDir) else {
                    guest_munmap(UnsafeMutableRawPointer(bitPattern: UInt(mainImage.hostBase)), mainImage.length)
                    return fail("Не удалось загрузить интерпретатор \(interpPath) (errno \(guest_last_errno()))")
                }
                let img = mappedInterp.image
                interpImage = img
                entryHost = img.entryHost
                atBase = img.hostBase
                notes.append("Динамический запуск: интерпретатор musl \(interpPath) по адресу 0x\(String(img.hostBase, radix: 16)), библиотеки он подгрузит сам через наши syscall'и")
                notes.append(mapNote(kind: "интерпретатор", fromCache: mappedInterp.fromCache, direct: mappedInterp.direct))
            } catch {
                guest_munmap(UnsafeMutableRawPointer(bitPattern: UInt(mainImage.hostBase)), mainImage.length)
                return fail("Интерпретатор \(interpPath) не читается как ELF")
            }
        }

        // Гостевой стек: строки сверху вниз, затем argc/argv/envpenv/auxv.
        let stackSize = 8 * 1024 * 1024
        guard let stackMapped = guest_mmap_any(stackSize + 4096) else {
            guest_munmap(UnsafeMutableRawPointer(bitPattern: UInt(mainImage.hostBase)), mainImage.length)
            if let interpImage = interpImage {
                guest_munmap(UnsafeMutableRawPointer(bitPattern: UInt(interpImage.hostBase)), interpImage.length)
            }
            return fail("Не удалось выделить гостевой стек (errno \(guest_last_errno()))")
        }
        // Защитная страница снизу стека: переполнение ловится как SIGSEGV, а не краш.
        _ = guest_mprotect(stackMapped, 4096, 0)
        let stackPtr = stackMapped.advanced(by: 4096)
        let stackBase = UInt64(UInt(bitPattern: stackPtr))

        var auxv: [(UInt64, UInt64)] = [
            (3, mainImage.hostAddress(ofVaddr: mainImage.phdrVaddr)), // AT_PHDR
            (4, 56),                                                    // AT_PHENT
            (5, mainImage.phNum),                                       // AT_PHNUM
            (6, 4096),                                                  // AT_PAGESZ
            (7, atBase),                                                // AT_BASE
            (8, 0),                                                     // AT_FLAGS
            (9, mainImage.entryHost),                                   // AT_ENTRY
            (11, UInt64(Darwin.getuid())),                              // AT_UID
            (12, UInt64(Darwin.geteuid())),                             // AT_UID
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

        return (PreparedProgram(entryHost: entryHost, sp: sp, mainImage: mainImage,
                                interpImage: interpImage, stackPtr: stackMapped,
                                stackLength: stackSize + 4096, stackBase: stackBase,
                                stackSize: stackSize, notes: notes), nil)
    }

    // MARK: - Запуск с циклом execve главного потока

    static func run(rootfs: URL, guestPath: String, args: [String], cwd: String,
                    onOutput: @escaping (String) -> Void) -> GuestRunOutcome {
        var outcome = GuestRunOutcome()
        let vfs = VirtualFS(root: rootfs)
        // Диспетчер в прямом режиме: гостевые указатели — настоящие хостовые.
        let memory = GuestMemory(baseAddress: 0, size: 0)
        let dispatcher = SyscallDispatcher(memory: memory, vfs: vfs, cwd: cwd)
        dispatcher.directMode = true
        dispatcher.stdinEOF = true
        let pump = GuestOutputPump(onMain: onOutput)
        dispatcher.stdoutSink = { bytes in pump.append(bytes) }
        dispatcher.stderrSink = { bytes in pump.append(bytes) }

        let box = GuestRunBox(dispatcher: dispatcher)
        box.rootfs = rootfs
        box.vfs = vfs
        let ctxPtr = Unmanaged.passUnretained(box).toOpaque()
        let fnPtr = unsafeBitCast(guestSyscallEntry, to: guest_syscall_fn_t.self)
        let execPtr = unsafeBitCast(guestExecResolve, to: guest_exec_resolve_fn_t.self)
        dispatcher.spawnCtx = ctxPtr
        dispatcher.spawnFn = fnPtr
        dispatcher.spawnExecResolve = execPtr

        let timeoutWork = DispatchWorkItem {
            box.timedOut = true
            guest_request_abort()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + runTimeoutSeconds, execute: timeoutWork)

        let defaultEnv = [
            "PATH=/bin:/usr/bin:/sbin:/usr/sbin",
            "HOME=/root",
            "TERM=xterm-256color",
            "USER=root",
        ]
        var request = ExecRequest(path: guestPath, argv: [guestPath] + args, envp: defaultEnv)
        var firstLaunch = true
        while true {
            let (prep, prepError) = prepareProgram(rootfs: rootfs, vfs: vfs, guestPath: request.path,
                                                   argvAll: request.argv, envStrings: request.envp,
                                                   cwd: dispatcher.cwd)
            guard let prep = prep else {
                outcome.errorText = prepError
                if !firstLaunch { outcome.faultKind = 7 }
                break
            }
            firstLaunch = false
            outcome.notes.append(contentsOf: prep.notes)
            dispatcher.registerRegion(start: prep.mainImage.hostBase, length: prep.mainImage.length)
            if let interp = prep.interpImage {
                dispatcher.registerRegion(start: interp.hostBase, length: interp.length)
            }
            dispatcher.registerRegion(start: prep.stackBase, length: prep.stackSize)

            var exitCode: Int32 = 0
            var faultAddress: UInt64 = 0
            var faultPC: UInt64 = 0
            var faultInsn: UInt64 = 0
            let rc = guest_run(prep.entryHost, prep.sp, fnPtr, ctxPtr, &exitCode, &faultAddress, &faultPC, &faultInsn)

            if rc == 7, let pending = box.takePendingExec() {
                // execve главного потока: снимаем старую программу целиком, грузим новую.
                // Диспетчер (fd, cwd) сохраняется — как настоящий exec.
                dispatcher.unregisterRegion(start: prep.mainImage.hostBase, length: prep.mainImage.length)
                if let interp = prep.interpImage {
                    dispatcher.unregisterRegion(start: interp.hostBase, length: interp.length)
                }
                dispatcher.unregisterRegion(start: prep.stackBase, length: prep.stackSize)
                unmapPrepared(prep)
                outcome.notes.append("execve: \(pending.path)")
                request = pending
                continue
            }

            outcome.faultKind = Int(rc)
            outcome.exitCode = exitCode
            outcome.faultAddress = faultAddress
            outcome.faultPC = faultPC
            outcome.faultInsn = faultInsn
            dispatcher.unregisterRegion(start: prep.mainImage.hostBase, length: prep.mainImage.length)
            if let interp = prep.interpImage {
                dispatcher.unregisterRegion(start: interp.hostBase, length: interp.length)
            }
            dispatcher.unregisterRegion(start: prep.stackBase, length: prep.stackSize)
            unmapPrepared(prep)
            break
        }
        timeoutWork.cancel()

        outcome.abortedByTimeout = box.timedOut
        outcome.traceTail = box.traceTail(25)
        outcome.notes.append(contentsOf: box.extraNotes)
        // Даём гостевым потокам остановиться (мост уже взвёл общий abort),
        // пока бокс и регионы ещё живы.
        for _ in 0..<40 {
            if guest_live_thread_count() == 0 { break }
            Darwin.usleep(50_000)
        }
        pump.finish()
        // Снимает все оставшиеся mmap гостя одной операцией.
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
    private static func mapImage(data: Data, info: ELFInfo, preferFixed: Bool, aotCacheDir: URL) -> (image: MappedImage, fromCache: Bool, direct: Bool)? {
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

        // Прямой AOT поверх замапленного образа: переводим brk-точки в прямые
        // вызовы стабов диспетчера (патчер моста ставит трамплины рядом с образом).
        var directApplied = false
        for segment in info.segments where (segment.flags & 1) == 1 && segment.filesz >= 4 {
            let destOff = Int(segment.vaddr - alignedMin)
            let segCount = Int(segment.filesz)
            guard destOff + segCount <= length else { continue }
            if guest_patch_direct(base.advanced(by: destOff), segCount, 1) != 0 {
                directApplied = true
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
        ), fromCache: fromCache, direct: directApplied)
    }
}
