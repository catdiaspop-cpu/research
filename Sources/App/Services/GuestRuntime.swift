import Foundation
import Darwin

// MARK: - GuestMemory: плоское гостевое адресное пространство

final class GuestMemory {
    let baseAddress: UInt64
    private(set) var storage: [UInt8]

    init(baseAddress: UInt64, size: Int) {
        self.baseAddress = baseAddress
        self.storage = [UInt8](repeating: 0, count: size)
    }

    var endAddress: UInt64 { baseAddress + UInt64(storage.count) }

    func offset(of guestAddress: UInt64) -> Int? {
        guard guestAddress >= baseAddress else { return nil }
        let off = guestAddress - baseAddress
        guard off < UInt64(storage.count) else { return nil }
        return Int(off)
    }

    func readBytes(atGuestAddress addr: UInt64, count: Int) -> [UInt8]? {
        guard let off = offset(of: addr), count >= 0, off + count <= storage.count else { return nil }
        return Array(storage[off..<(off + count)])
    }

    @discardableResult
    func writeBytes(atGuestAddress addr: UInt64, bytes: [UInt8]) -> Bool {
        guard let off = offset(of: addr), off + bytes.count <= storage.count else { return false }
        storage.replaceSubrange(off..<(off + bytes.count), with: bytes)
        return true
    }

    func readCString(atGuestAddress addr: UInt64, maxBytes: Int = 8192) -> String? {
        guard let off = offset(of: addr) else { return nil }
        let limit = min(storage.count, off + maxBytes)
        var end = off
        while end < limit && storage[end] != 0 { end += 1 }
        guard end < limit || (end < storage.count && storage[end] == 0) else { return nil }
        return String(decoding: storage[off..<end], as: UTF8.self)
    }

    @discardableResult
    func writeCString(atGuestAddress addr: UInt64, _ string: String) -> Bool {
        var bytes = [UInt8](string.utf8)
        bytes.append(0)
        return writeBytes(atGuestAddress: addr, bytes: bytes)
    }

    func readUInt32(atGuestAddress addr: UInt64) -> UInt32? {
        guard let b = readBytes(atGuestAddress: addr, count: 4) else { return nil }
        return UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24
    }

    @discardableResult
    func writeUInt32(atGuestAddress addr: UInt64, value: UInt32) -> Bool {
        writeBytes(atGuestAddress: addr, bytes: [
            UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF),
        ])
    }

    /// Хост-указатель внутрь буфера образа. Валиден, пока размер storage не менялся.
    func hostPointer(atOffset offset: Int) -> UnsafeMutableRawPointer? {
        guard offset >= 0 && offset < storage.count else { return nil }
        return storage.withUnsafeMutableBufferPointer { ptr in
            UnsafeMutableRawPointer(ptr.baseAddress!.advanced(by: offset))
        }
    }
}

// MARK: - ELF-загрузчик

struct LoadedSegmentInfo {
    let guestStart: UInt64
    let guestEnd: UInt64
    let fileSize: Int
    let flags: UInt32
}

struct LoadedProgram {
    let memory: GuestMemory
    let entry: UInt64
    let interpreter: String?
    let isStatic: Bool
    let segments: [LoadedSegmentInfo]
    let svcSites: [UInt64]
    let svcPatched: Int
    let loadBias: UInt64
    let imageSpan: Int
    let scratchAddress: UInt64
    let scratchSize: Int
}

enum GuestLoadError: Error {
    case message(String)

    var messageText: String {
        switch self {
        case .message(let text): return text
        }
    }
}

enum ELFLoader {
    static let defaultBase: UInt64 = 0x1_0000_0000

    /// Кодировка svc #imm: 0xD4000001 | imm << 5. Патчим в brk #0 (0xD4200000) —
    ///64-битный аналог точки перехвата: позже brk ловит обработчик сигналов/JIT-диспетчер.
    private static let svcMask: UInt32 = 0xFFE0_001F
    private static let svcOpcode: UInt32 = 0xD400_0001
    private static let brkOpcode: UInt32 = 0xD420_0000

    static func load(fileURL: URL) throws -> LoadedProgram {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw GuestLoadError.message("Не удалось прочитать файл: \(error.localizedDescription)")
        }
        let info = try ELFParser.parse(data: data)
        let loads = info.segments
        guard !loads.isEmpty else {
            throw GuestLoadError.message("В ELF нет сегментов PT_LOAD")
        }
        let pageMask: UInt64 = ~UInt64(0xFFF)
        let minVaddr = (loads.map { $0.vaddr }.min() ?? 0) & pageMask
        let maxEndRaw = loads.map { $0.vaddr + $0.memsz }.max() ?? 0
        let maxVaddr = (maxEndRaw + 0xFFF) & pageMask
        let span64 = maxVaddr &- minVaddr
        guard span64 > 0 && span64 < 512 * 1024 * 1024 else {
            throw GuestLoadError.message("Нереалистичный размер образа: \(span64) байт")
        }
        let span = Int(span64)
        // ET_EXEC (2) грузим по его vaddr, ET_DYN (3) — со смещением load bias.
        let loadBias: UInt64 = info.elfTypeCode == 2 ? 0 : (defaultBase &- minVaddr)
        let base = minVaddr + loadBias
        let scratchSize = 65536
        let memory = GuestMemory(baseAddress: base, size: span + scratchSize)
        let bytes = [UInt8](data)

        var segmentInfos: [LoadedSegmentInfo] = []
        for segment in loads {
            let guestStart = segment.vaddr + loadBias
            if segment.filesz > 0 {
                let start = Int(segment.offset)
                let end = start + Int(segment.filesz)
                guard end <= bytes.count else {
                    throw GuestLoadError.message("Сегмент выходит за пределы файла")
                }
                guard memory.writeBytes(atGuestAddress: guestStart, bytes: Array(bytes[start..<end])) else {
                    throw GuestLoadError.message("Сегмент не помещается в гостевую память")
                }
            }
            segmentInfos.append(LoadedSegmentInfo(
                guestStart: guestStart,
                guestEnd: guestStart + segment.memsz,
                fileSize: Int(segment.filesz),
                flags: segment.flags
            ))
        }

        // Поиск и патчинг svc в исполняемых сегментах.
        var sites: [UInt64] = []
        var patched = 0
        for segment in loads where (segment.flags & 1) == 1 && segment.filesz >= 4 {
            let guestStart = segment.vaddr + loadBias
            let lastAddress = guestStart + segment.filesz - 4
            var address = guestStart
            while address <= lastAddress {
                if let word = memory.readUInt32(atGuestAddress: address),
                   word & svcMask == svcOpcode {
                    sites.append(address)
                    if memory.writeUInt32(atGuestAddress: address, value: brkOpcode) {
                        patched += 1
                    }
                }
                address += 4
            }
        }

        let entryGuest = info.entry != 0 ? info.entry + loadBias : base
        return LoadedProgram(
            memory: memory,
            entry: entryGuest,
            interpreter: info.interpreter,
            isStatic: info.interpreter == nil,
            segments: segmentInfos,
            svcSites: sites,
            svcPatched: patched,
            loadBias: loadBias,
            imageSpan: span,
            scratchAddress: base + UInt64(span),
            scratchSize: scratchSize
        )
    }
}

// MARK: - Перевод аргументов (флаги Linux -> Darwin)

enum ArgumentTranslator {
    /// Linux openat-флаги -> Darwin open-флаги. Аккумуляторный режим (O_ACCMODE=3) одинаков.
    static func translateOpenFlags(_ linux: Int32) -> Int32 {
        var flags = linux & 0x3
        if linux & 0o100 != 0 { flags |= 0x200 }      // O_CREAT
        if linux & 0o200 != 0 { flags |= 0x800 }      // O_EXCL
        if linux & 0o400 != 0 { flags |= 0x20000 }    // O_NOCTTY
        if linux & 0o1000 != 0 { flags |= 0x400 }     // O_TRUNC
        if linux & 0o2000 != 0 { flags |= 0x8 }       // O_APPEND
        if linux & 0o4000 != 0 { flags |= 0x4 }       // O_NONBLOCK
        if linux & 0o4010000 != 0 { flags |= 0x80 }   // O_SYNC / O_DSYNC -> O_SYNC
        if linux & 0o200000 != 0 { flags |= 0x100000 } // O_DIRECTORY
        if linux & 0o400000 != 0 { flags |= 0x100 }   // O_NOFOLLOW
        if linux & 0o2000000 != 0 { flags |= 0x1000000 } // O_CLOEXEC
        return flags
    }

    /// Linux mmap-флаги -> Darwin mmap-флаги (главное отличие: MAP_ANONYMOUS 0x20 -> MAP_ANON 0x1000).
    static func translateMmapFlags(_ linux: UInt64) -> Int32 {
        var flags: Int32 = 0
        if linux & 0x01 != 0 { flags |= 0x0001 }  // MAP_SHARED
        if linux & 0x02 != 0 { flags |= 0x0002 }  // MAP_PRIVATE
        if linux & 0x10 != 0 { flags |= 0x0010 }  // MAP_FIXED
        if linux & 0x20 != 0 { flags |= 0x1000 }  // MAP_ANONYMOUS -> MAP_ANON
        return flags
    }

    /// Linux clockid -> Darwin clockid (REALTIME 0->0, MONOTONIC 1->6, остальные монотонные -> 6).
    static func translateClockId(_ linux: Int64) -> UInt32 {
        switch linux {
        case 0: return 0 // CLOCK_REALTIME
        default: return 6 // CLOCK_MONOTONIC на Darwin
        }
    }
}

// MARK: - Диспетчер syscall'ов

struct ExecRequest {
    let path: String
    let argv: [String]
    let envp: [String]
}

enum SyscallOutcome {
    case value(Int64)
    case exit(Int32)
    case exec(ExecRequest)
}

final class SyscallDispatcher {
    let memory: GuestMemory
    let vfs: VirtualFS
    var cwd: String

    private struct FDEntry {
        var hostFd: Int32
        var linuxPath: String?
        var hostPath: String?
    }

    private var fds: [Int: FDEntry] = [
        0: FDEntry(hostFd: 0, linuxPath: nil, hostPath: nil),
        1: FDEntry(hostFd: 1, linuxPath: nil, hostPath: nil),
        2: FDEntry(hostFd: 2, linuxPath: nil, hostPath: nil),
    ]
    private var dirCursors: [Int: Int] = [:]
    private var regions: [(start: UInt64, length: Int)] = []

    private var arenaPtr: UnsafeMutableRawPointer?
    private var arenaStart: UInt64 = 0
    private var arenaCurrent: UInt64 = 0
    private var arenaEnd: UInt64 = 0

    var signalMask: UInt64 = 0

    /// Прямой запуск: гостевой код исполняется в этом процессе, гостевые указатели —
    /// настоящие хостовые (validated по регионам ниже). Включает sink'и stdio.
    var directMode: Bool = false
    var stdoutSink: (([UInt8]) -> Void)? = nil
    var stderrSink: (([UInt8]) -> Void)? = nil
    var stdinEOF: Bool = false
    private var umaskValue: Int32 = 0o022

    // --- Многопоточность и execve: параметры спавна (ставит раннер), реестр детей fork'а ---
    var spawnCtx: UnsafeMutableRawPointer? = nil
    var spawnFn: guest_syscall_fn_t? = nil
    var spawnExecResolve: guest_exec_resolve_fn_t? = nil
    private let registryLock = NSLock()
    private var children: [Int64: UnsafeMutableRawPointer] = [:]
    private var nextGuestTid: Int64 = 1000

    init(memory: GuestMemory, vfs: VirtualFS, cwd: String = "/root") {
        self.memory = memory
        self.vfs = vfs
        self.cwd = cwd
    }

    /// Регистрирует mmap-область (образ/interp/стек) как валидную для гостевых указателей.
    func registerRegion(start: UInt64, length: Int) {
        regions.append((start: start, length: length))
    }

    func unregisterRegion(start: UInt64, length: Int) {
        regions.removeAll { $0.start == start && $0.length == length }
    }

    /// Снимает все гостевые mmap-регионы после завершения процесса.
    func teardown() {
        for region in regions {
            if let ptr = UnsafeMutableRawPointer(bitPattern: UInt(region.start)) {
                _ = Darwin.munmap(ptr, region.length)
            }
        }
        regions.removeAll()
        arenaPtr = nil
    }

    // MARK: Helpers

    private func ok(_ value: Int64) -> SyscallOutcome { .value(value) }
    private func fail(_ err: Int64) -> SyscallOutcome { .value(-err) }
    private func failErrno() -> SyscallOutcome { .value(-Int64(errno)) }

    private func hostFd(forGuest fd: Int) -> Int32? { fds[fd]?.hostFd }

    private func allocFD(hostFd: Int32, linuxPath: String?, hostPath: String?) -> Int {
        var candidate = 3
        while fds[candidate] != nil { candidate += 1 }
        fds[candidate] = FDEntry(hostFd: hostFd, linuxPath: linuxPath, hostPath: hostPath)
        return candidate
    }

    private func regionPointer(forGuest addr: UInt64, length: Int) -> UnsafeMutableRawPointer? {
        for region in regions {
            if addr >= region.start && addr + UInt64(length) <= region.start + UInt64(region.length) {
                return UnsafeMutableRawPointer(bitPattern: UInt(addr))
            }
        }
        return nil
    }

    private func hostPointer(forGuest addr: UInt64, length: Int) -> UnsafeMutableRawPointer? {
        if let off = memory.offset(of: addr), off + length <= memory.storage.count {
            return memory.hostPointer(atOffset: off)
        }
        return regionPointer(forGuest: addr, length: length)
    }

    private func readGuestBytes(_ addr: UInt64, _ count: Int) -> [UInt8]? {
        if let off = memory.offset(of: addr), off + count <= memory.storage.count {
            return memory.readBytes(atGuestAddress: addr, count: count)
        }
        guard let ptr = regionPointer(forGuest: addr, length: count) else { return nil }
        let buffer = UnsafeRawBufferPointer(start: ptr, count: count)
        return Array(buffer)
    }

    private func readGuestCString(_ addr: UInt64) -> String? {
        if let text = memory.readCString(atGuestAddress: addr) { return text }
        guard let ptr = regionPointer(forGuest: addr, length: 1) else { return nil }
        var bytes: [UInt8] = []
        var current = addr
        while bytes.count < 8192 {
            guard let byte = readGuestBytes(current, 1)?.first else { return nil }
            if byte == 0 { break }
            bytes.append(byte)
            current += 1
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    @discardableResult
    private func writeGuestBytes(_ addr: UInt64, _ bytes: [UInt8]) -> Bool {
        if memory.offset(of: addr) != nil {
            return memory.writeBytes(atGuestAddress: addr, bytes: bytes)
        }
        if bytes.isEmpty { return true }
        guard let dest = regionPointer(forGuest: addr, length: bytes.count) else { return false }
        bytes.withUnsafeBufferPointer { src in
            dest.copyMemory(from: UnsafeRawPointer(src.baseAddress!), byteCount: bytes.count)
        }
        return true
    }

    private func resolveLinuxPath(dirfd: Int64, path: String) -> String? {
        if path.hasPrefix("/") {
            return vfs.normalize(path, cwd: cwd)
        }
        let base: String
        if dirfd == -100 {
            base = cwd
        } else if let entry = fds[Int(dirfd)], let linuxPath = entry.linuxPath {
            base = linuxPath
        } else {
            base = cwd
        }
        return vfs.normalize(path, cwd: base)
    }

    // MARK: Entry point

    func handle(number: Int, args: [UInt64], afterPC: UInt64 = 0) -> SyscallOutcome {
        func a(_ i: Int) -> UInt64 { i < args.count ? args[i] : 0 }
        func s(_ i: Int) -> Int64 { Int64(bitPattern: a(i)) }

        switch number {
        case 63: return sysRead(fd: Int(s(0)), addr: a(1), count: Int(s(2)))
        case 64: return sysWrite(fd: Int(s(0)), addr: a(1), count: Int(s(2)))
        case 57: return sysClose(fd: Int(s(0)))
        case 62: return sysLseek(fd: Int(s(0)), offset: s(1), whence: Int32(s(2)))
        case 56: return sysOpenAt(dirfd: s(0), pathPtr: a(1), flags: Int32(s(2)), mode: a(3))
        case 49: return sysChdir(pathPtr: a(0))
        case 50: return sysFchdir(fd: Int(s(0)))
        case 80: return sysFstat(fd: Int(s(0)), bufPtr: a(1))
        case 79: return sysNewfstatat(dirfd: s(0), pathPtr: a(1), bufPtr: a(2), flags: Int(s(3)))
        case 61: return sysGetdents(fd: Int(s(0)), bufPtr: a(1), count: Int(s(2)))
        case 222: return sysMmap(addr: a(0), length: Int(s(1)), prot: Int32(s(2)), flags: a(3), guestFd: s(4), offset: s(5))
        case 215: return sysMunmap(addr: a(0), length: Int(s(1)))
        case 226: return sysMprotect(addr: a(0), length: Int(s(1)), prot: Int32(s(2)))
        case 214: return sysBrk(newBreak: a(0))
        case 59: return sysPipe2(bufPtr: a(0), flags: Int32(s(1)))
        case 23: return sysDup(fd: Int(s(0)))
        case 24: return sysDup3(oldFd: Int(s(0)), newFd: Int(s(1)), flags: Int32(s(2)))
        case 25: return sysFcntl(fd: Int(s(0)), cmd: Int32(s(1)), arg: Int32(s(2)))
        case 48: return sysFaccessat(dirfd: s(0), pathPtr: a(1), mode: Int32(s(2)))
        case 160: return sysUname(bufPtr: a(0))
        case 113: return sysClockGettime(clockId: s(0), bufPtr: a(1))
        case 101: return sysNanosleep(reqPtr: a(0), remPtr: a(1))
        case 172: return ok(Int64(Darwin.getpid()))
        case 124: _ = Darwin.sched_yield(); return ok(0)
        case 129:
            if Int32(s(0)) == Darwin.getpid() { return ok(0) } // гость и хост — один процесс
            let rc = Darwin.kill(Int32(s(0)), Int32(s(1)))
            return rc < 0 ? failErrno() : ok(0)
        case 93: return .exit(Int32(s(0)))
        case 94:
            guest_request_abort() // exit_group: останавливаем все потоки гостя
            return .exit(Int32(s(0)))
        case 198: return sysSocket(domain: Int32(s(0)), typeRaw: Int32(s(1)), proto: Int32(s(2)))
        case 200: return sysBindLike(fd: Int(s(0)), addrPtr: a(1), addrLen: Int(s(2)), isConnect: false)
        case 203: return sysBindLike(fd: Int(s(0)), addrPtr: a(1), addrLen: Int(s(2)), isConnect: true)
        case 201:
            guard let host = hostFd(forGuest: Int(s(0))) else { return fail(9) }
            let rc = Darwin.listen(host, Int32(s(1)))
            return rc < 0 ? failErrno() : ok(0)
        case 242: return sysAccept4(fd: Int(s(0)), addrPtr: a(1), addrLenPtr: a(2), flags: Int32(s(3)))
        case 206: return sysSendto(fd: Int(s(0)), bufPtr: a(1), len: Int(s(2)), flags: Int32(s(3)), destPtr: a(4), addrLen: Int(s(5)))
        case 207: return sysRecvfrom(fd: Int(s(0)), bufPtr: a(1), len: Int(s(2)), flags: Int32(s(3)), addrPtr: a(4), addrLenPtr: a(5))
        case 208: return sysSetsockopt(fd: Int(s(0)), level: Int32(s(1)), optname: Int32(s(2)), valPtr: a(3), valLen: Int(s(4)))
        case 209: return sysGetsockopt(fd: Int(s(0)), level: Int32(s(1)), optname: Int32(s(2)), valPtr: a(3), valLenPtr: a(4))
        case 260: return sysWait4(pid: Int32(s(0)), statusPtr: a(1), options: Int32(s(2)))
        case 135:
            signalMask = a(1)
            return ok(0)
        case 29: return fail(25) // ioctl: ENOTTY, команды добавим по мере надобности
        case 17: return sysGetcwd(bufPtr: a(0), size: Int(s(1)))
        case 72: return sysPoll(ufdsPtr: a(0), nfds: Int(s(1)), timeoutMsRaw: Int32(s(2)))
        case 73: return sysPoll(ufdsPtr: a(0), nfds: Int(s(1)), timeoutMsRaw: 0) // ppoll: таймаут/sigmask упрощаем
        case 78: return sysReadlinkat(dirfd: s(0), pathPtr: a(1), bufPtr: a(2), bufsiz: Int(s(3)))
        case 96:
            guest_set_tid_address(a(0))
            return ok(guest_current_tid())
        case 98: return sysFutex(uaddr: a(0), op: Int32(s(1)), val: Int32(s(2)), timeoutPtr: a(3))
        case 115: return sysClockNanosleep(clockId: s(0), flags: Int32(s(1)), reqPtr: a(2), remPtr: a(3))
        case 123: return sysSchedGetaffinity(pid: Int32(s(0)), size: Int(s(1)), maskPtr: a(2))
        case 130, 131: return ok(0) // tkill/tgkill в однопроцессном мире — no-op
        case 134: return ok(0) // rt_sigaction: свои обработчики гость пока не ставит
        case 139: return fail(38) // rt_sigreturn
        case 158: return sysGetgroups(size: Int(s(0)), listPtr: a(1))
        case 166:
            let oldMask = umaskValue
            umaskValue = Int32(s(0))
            return ok(Int64(oldMask))
        case 169: return sysGettimeofday(bufPtr: a(0))
        case 174: return ok(Int64(Darwin.getuid()))
        case 175: return ok(Int64(Darwin.geteuid()))
        case 176: return ok(Int64(Darwin.getgid()))
        case 177: return ok(Int64(Darwin.getegid()))
        case 178: return ok(guest_current_tid())
        case 220: return sysCloneCommon(flags: a(0), newsp: a(1), parentTidPtr: a(2), tls: a(3), childTidPtr: a(4), afterPC: afterPC)
        case 435: return sysClone3(ptr: a(0), size: Int(s(1)), afterPC: afterPC)
        case 221: return sysExecve(pathPtr: a(0), argvPtr: a(1), envpPtr: a(2))
        case 281: return sysExecve(pathPtr: a(1), argvPtr: a(2), envpPtr: a(3)) // execveat (dfd игнорируем)
        case 233: return ok(0) // madvise
        case 261: return sysPrlimit64(pid: Int32(s(0)), resource: Int32(s(1)), newPtr: a(2), oldPtr: a(3))
        case 278: return sysGetrandom(bufPtr: a(0), buflen: Int(s(1)))
        default:
            return fail(38) // ENOSYS
        }
    }

    // MARK: - IO

    private func sysRead(fd: Int, addr: UInt64, count: Int) -> SyscallOutcome {
        guard let host = hostFd(forGuest: fd) else { return fail(9) }
        if directMode && fd == 0 && stdinEOF { return ok(0) }
        guard count >= 0 && count <= 16 * 1024 * 1024 else { return fail(22) }
        guard count == 0 || hostPointer(forGuest: addr, length: count) != nil else { return fail(14) }
        if count == 0 { return ok(0) }
        let ptr = hostPointer(forGuest: addr, length: count)!
        let n = Darwin.read(host, ptr, count)
        return n < 0 ? failErrno() : ok(Int64(n))
    }

    private func sysWrite(fd: Int, addr: UInt64, count: Int) -> SyscallOutcome {
        guard let host = hostFd(forGuest: fd) else { return fail(9) }
        if directMode && (fd == 1 || fd == 2),
           let sink = (fd == 1 ? stdoutSink : (stderrSink ?? stdoutSink)) {
            guard count >= 0 && count <= 16 * 1024 * 1024 else { return fail(22) }
            if count == 0 { return ok(0) }
            guard let bytes = readGuestBytes(addr, count) else { return fail(14) }
            sink(bytes)
            return ok(Int64(count))
        }
        guard count >= 0 && count <= 16 * 1024 * 1024 else { return fail(22) }
        guard count == 0 || hostPointer(forGuest: addr, length: count) != nil else { return fail(14) }
        if count == 0 { return ok(0) }
        let ptr = hostPointer(forGuest: addr, length: count)!
        let n = Darwin.write(host, ptr, count)
        return n < 0 ? failErrno() : ok(Int64(n))
    }

    private func sysClose(fd: Int) -> SyscallOutcome {
        if directMode && fd <= 2 { return ok(0) } // настоящие stdio приложения не трогаем
        guard let entry = fds[fd] else { return fail(9) }
        fds.removeValue(forKey: fd)
        dirCursors.removeValue(forKey: fd)
        let rc = Darwin.close(entry.hostFd)
        return rc < 0 ? failErrno() : ok(0)
    }

    private func sysLseek(fd: Int, offset: Int64, whence: Int32) -> SyscallOutcome {
        guard let host = hostFd(forGuest: fd) else { return fail(9) }
        let result = Darwin.lseek(host, offset, whence)
        return result < 0 ? failErrno() : ok(Int64(result))
    }

    private func sysOpenAt(dirfd: Int64, pathPtr: UInt64, flags: Int32, mode: UInt64) -> SyscallOutcome {
        guard let path = readGuestCString(pathPtr), !path.isEmpty else { return fail(14) }
        guard let normalized = resolveLinuxPath(dirfd: dirfd, path: path) else { return fail(2) }
        var hostURL = vfs.url(forNormalized: normalized)
        let darwinFlags = ArgumentTranslator.translateOpenFlags(flags)
        // В минимальном rootfs /dev пуст — char-устройства отдаём хостовые.
        if normalized == "/dev/null" || normalized == "/dev/zero" || normalized == "/dev/urandom" {
            hostURL = URL(fileURLWithPath: normalized)
        }
        let hostFd = hostURL.path.withCString { Darwin.open($0, darwinFlags, 0o644) }
        if hostFd < 0 { return failErrno() }
        let guest = allocFD(hostFd: hostFd, linuxPath: normalized, hostPath: hostURL.path)
        return ok(Int64(guest))
    }

    private func sysPipe2(bufPtr: UInt64, flags: Int32) -> SyscallOutcome {
        var hostFds: [Int32] = [0, 0]
        let rc = hostFds.withUnsafeMutableBufferPointer { Darwin.pipe($0.baseAddress!) }
        if rc < 0 { return failErrno() }
        let guestRead = allocFD(hostFd: hostFds[0], linuxPath: nil, hostPath: nil)
        let guestWrite = allocFD(hostFd: hostFds[1], linuxPath: nil, hostPath: nil)
        if flags & 0o2000000 != 0 {
            _ = Darwin.fcntl(hostFds[0], 2, 1)
            _ = Darwin.fcntl(hostFds[1], 2, 1)
        }
        var bytes: [UInt8] = []
        for value in [Int32(guestRead), Int32(guestWrite)] {
            let u = UInt32(bitPattern: value)
            bytes.append(contentsOf: [UInt8(u & 0xFF), UInt8((u >> 8) & 0xFF), UInt8((u >> 16) & 0xFF), UInt8((u >> 24) & 0xFF)])
        }
        guard writeGuestBytes(bufPtr, bytes) else { return fail(14) }
        return ok(0)
    }

    private func sysDup(fd: Int) -> SyscallOutcome {
        guard let entry = fds[fd] else { return fail(9) }
        let host = Darwin.dup(entry.hostFd)
        if host < 0 { return failErrno() }
        let guest = allocFD(hostFd: host, linuxPath: entry.linuxPath, hostPath: entry.hostPath)
        return ok(Int64(guest))
    }

    private func sysDup3(oldFd: Int, newFd: Int, flags: Int32) -> SyscallOutcome {
        guard let entry = fds[oldFd] else { return fail(9) }
        if oldFd == newFd { return ok(Int64(newFd)) }
        if let existing = fds[newFd] {
            _ = Darwin.close(existing.hostFd)
            fds.removeValue(forKey: newFd)
        }
        let host = Darwin.dup(entry.hostFd)
        if host < 0 { return failErrno() }
        if flags & 0o2000000 != 0 { _ = Darwin.fcntl(host, 2, 1) }
        fds[newFd] = FDEntry(hostFd: host, linuxPath: entry.linuxPath, hostPath: entry.hostPath)
        return ok(Int64(newFd))
    }

    private func sysFcntl(fd: Int, cmd: Int32, arg: Int32) -> SyscallOutcome {
        guard let entry = fds[fd] else { return fail(9) }
        switch cmd {
        case 0, 1030: // F_DUPFD / F_DUPFD_CLOEXEC
            let host = Darwin.fcntl(entry.hostFd, cmd, arg)
            if host < 0 { return failErrno() }
            if cmd == 1030 { _ = Darwin.fcntl(host, 2, 1) }
            let guest = allocFD(hostFd: host, linuxPath: entry.linuxPath, hostPath: entry.hostPath)
            return ok(Int64(guest))
        case 1, 2: // F_GETFD / F_SETFD — номера совпадают с Darwin
            let result = Darwin.fcntl(entry.hostFd, cmd, arg)
            return result < 0 ? failErrno() : ok(Int64(result))
        default:
            return fail(22)
        }
    }

    private func sysFaccessat(dirfd: Int64, pathPtr: UInt64, mode: Int32) -> SyscallOutcome {
        _ = mode // пока поддерживаем только проверку существования (F_OK и др.)
        guard let path = readGuestCString(pathPtr) else { return fail(14) }
        guard let normalized = resolveLinuxPath(dirfd: dirfd, path: path) else { return fail(2) }
        return vfs.exists(normalizedPath: normalized) ? ok(0) : fail(2)
    }

    // MARK: - Stat

    private func inode(forURL url: URL) -> UInt64 {
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let number = attrs[.systemNumber] as? NSNumber {
            return number.uint64Value
        }
        return UInt64(bitPattern: Int64(url.path.hashValue))
    }

    private func uid(forOwner name: String?) -> UInt32 {
        if let name = name {
            let pwOpt: UnsafeMutablePointer<passwd>? = Darwin.getpwnam(name)
            if let pw = pwOpt { return pw.pointee.pw_uid }
        }
        return Darwin.getuid()
    }

    private func gid(forGroup name: String?) -> UInt32 {
        if let name = name {
            let grOpt: UnsafeMutablePointer<group>? = Darwin.getgrnam(name)
            if let gr = grOpt { return gr.pointee.gr_gid }
        }
        return Darwin.getgid()
    }

    private func timePair(_ date: Date?) -> (sec: Int64, nsec: UInt64) {
        guard let date = date else { return (0, 0) }
        let t = date.timeIntervalSince1970
        let sec = Int64(t)
        let nsec = UInt64(max(0, (t - Double(sec)) * 1_000_000_000))
        return (sec, nsec)
    }

    private func writeLinuxStat(addr: UInt64, size: Int64, mode: UInt32, inode: UInt64,
                                uid: UInt32, gid: UInt32,
                                atime: (sec: Int64, nsec: UInt64), mtime: (sec: Int64, nsec: UInt64), ctime: (sec: Int64, nsec: UInt64)) -> Bool {
        var bytes = [UInt8](repeating: 0, count: 128)
        func put(_ offset: Int, _ value: UInt64, _ width: Int) {
            for i in 0..<width {
                bytes[offset + i] = UInt8((value >> UInt64(i * 8)) & 0xFF)
            }
        }
        put(0, 1, 8)                    // st_dev
        put(8, inode, 8)                // st_ino
        put(16, UInt64(mode), 4)        // st_mode
        put(20, 1, 4)                   // st_nlink
        put(24, UInt64(uid), 4)         // st_uid
        put(28, UInt64(gid), 4)         // st_gid
        put(32, 0, 8)                   // st_rdev
        put(48, UInt64(bitPattern: size), 8) // st_size
        put(56, 4096, 4)                // st_blksize
        put(64, UInt64((size + 511) / 512), 8) // st_blocks
        put(72, UInt64(bitPattern: atime.sec), 8)
        put(80, atime.nsec, 8)
        put(88, UInt64(bitPattern: mtime.sec), 8)
        put(96, mtime.nsec, 8)
        put(104, UInt64(bitPattern: ctime.sec), 8)
        put(112, ctime.nsec, 8)
        return writeGuestBytes(addr, bytes)
    }

    private func writeStatFromAttrs(addr: UInt64, attrs: [FileAttributeKey: Any], fallbackInode: UInt64) -> Bool {
        let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
        var typeBits: UInt32 = 0o100000
        if let type = attrs[.type] as? FileAttributeType {
            switch type {
            case .typeDirectory: typeBits = 0o040000
            case .typeSymbolicLink: typeBits = 0o120000
            case .typeCharacterSpecial: typeBits = 0o020000
            case .typeBlockSpecial: typeBits = 0o060000
            case .typeSocket: typeBits = 0o140000
            default: typeBits = 0o100000
            }
        }
        let modeBits = typeBits | UInt32(perms & 0o7777)
        let inodeValue = (attrs[.systemNumber] as? NSNumber)?.uint64Value ?? fallbackInode
        let owner = attrs[.ownerAccountName] as? String
        let group = attrs[.groupOwnerAccountName] as? String
        let modDate = attrs[.modificationDate] as? Date
        let createDate = attrs[.creationDate] as? Date
        return writeLinuxStat(
            addr: addr,
            size: size,
            mode: modeBits,
            inode: inodeValue,
            uid: uid(forOwner: owner),
            gid: gid(forGroup: group),
            atime: timePair(modDate),
            mtime: timePair(modDate),
            ctime: timePair(createDate ?? modDate)
        )
    }

    private func sysFstat(fd: Int, bufPtr: UInt64) -> SyscallOutcome {
        guard let entry = fds[fd] else { return fail(9) }
        if directMode && fd <= 2 {
            let wrote = writeLinuxStat(
                addr: bufPtr, size: 0, mode: 0o020000 | 0o666, inode: UInt64(fd + 1),
                uid: Darwin.getuid(), gid: Darwin.getgid(),
                atime: timePair(nil), mtime: timePair(nil), ctime: timePair(nil))
            return wrote ? ok(0) : fail(14)
        }
        let path = entry.hostPath ?? "/dev/fd/\(entry.hostFd)"
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return fail(9) }
        let inodeValue = (attrs[.systemNumber] as? NSNumber)?.uint64Value ?? 1
        return writeStatFromAttrs(addr: bufPtr, attrs: attrs, fallbackInode: inodeValue) ? ok(0) : fail(14)
    }

    private func sysNewfstatat(dirfd: Int64, pathPtr: UInt64, bufPtr: UInt64, flags: Int) -> SyscallOutcome {
        guard let path = readGuestCString(pathPtr) else { return fail(14) }
        guard let normalized = resolveLinuxPath(dirfd: dirfd, path: path) else { return fail(2) }
        let hostURL = vfs.url(forNormalized: normalized)
        let fm = FileManager.default
        let noFollow = (flags & 0x100) != 0 // AT_SYMLINK_NOFOLLOW
        if noFollow, let target = try? fm.destinationOfSymbolicLink(atPath: hostURL.path) {
            let wrote = writeLinuxStat(
                addr: bufPtr,
                size: Int64(target.utf8.count),
                mode: 0o120000 | 0o777,
                inode: inode(forURL: hostURL),
                uid: Darwin.getuid(),
                gid: Darwin.getgid(),
                atime: timePair(nil),
                mtime: timePair(nil),
                ctime: timePair(nil)
            )
            return wrote ? ok(0) : fail(14)
        }
        guard fm.fileExists(atPath: hostURL.path) else { return fail(2) }
        guard let attrs = try? fm.attributesOfItem(atPath: hostURL.path) else { return fail(2) }
        return writeStatFromAttrs(addr: bufPtr, attrs: attrs, fallbackInode: inode(forURL: hostURL)) ? ok(0) : fail(14)
    }

    // MARK: - Каталоги

    private func sysGetdents(fd: Int, bufPtr: UInt64, count: Int) -> SyscallOutcome {
        guard let entry = fds[fd], let linuxPath = entry.linuxPath else { return fail(9) }
        guard count > 0 else { return fail(22) }
        let dirURL = vfs.url(forNormalized: linuxPath)
        var items: [(name: String, type: UInt8, ino: UInt64)] = []
        items.append((".", 4, inode(forURL: dirURL)))
        items.append(("..", 4, 0))
        for child in vfs.list(normalizedPath: linuxPath) {
            let childURL = vfs.url(forNormalized: child.normalizedPath)
            let type: UInt8 = child.isSymlink ? 10 : (child.isDirectory ? 4 : 8)
            items.append((child.name, type, inode(forURL: childURL)))
        }
        var cursor = dirCursors[fd] ?? 0
        if cursor >= items.count { return ok(0) }
        var output: [UInt8] = []
        while cursor < items.count {
            let item = items[cursor]
            let nameBytes = [UInt8](item.name.utf8)
            var reclen = 19 + nameBytes.count + 1
            reclen = (reclen + 7) / 8 * 8
            if output.count + reclen > count {
                if output.isEmpty { return fail(22) }
                break
            }
            var record = [UInt8](repeating: 0, count: reclen)
            func put(_ offset: Int, _ value: UInt64, _ width: Int) {
                for i in 0..<width {
                    record[offset + i] = UInt8((value >> UInt64(i * 8)) & 0xFF)
                }
            }
            put(0, item.ino, 8)
            put(8, UInt64(cursor + 1), 8)
            put(16, UInt64(reclen), 2)
            record[18] = item.type
            for (i, byte) in nameBytes.enumerated() { record[19 + i] = byte }
            record[19 + nameBytes.count] = 0
            output.append(contentsOf: record)
            cursor += 1
        }
        dirCursors[fd] = cursor
        guard writeGuestBytes(bufPtr, output) else { return fail(14) }
        return ok(Int64(output.count))
    }

    // MARK: - Память

    private func ensureArena() -> Bool {
        if arenaPtr != nil { return true }
        let length = 16 * 1024 * 1024
        let resultPtr: UnsafeMutableRawPointer? = Darwin.mmap(nil, length, 3, 0x1002, -1, 0) // PROT_READ|WRITE, MAP_PRIVATE|ANON
        guard let ptr = resultPtr, UInt(bitPattern: ptr) != UInt.max else { return false }
        arenaPtr = ptr
        arenaStart = UInt64(UInt(bitPattern: ptr))
        arenaCurrent = arenaStart
        arenaEnd = arenaStart + UInt64(length)
        regions.append((start: arenaStart, length: length))
        return true
    }

    private func sysBrk(newBreak: UInt64) -> SyscallOutcome {
        guard ensureArena() else { return fail(12) }
        if newBreak == 0 { return ok(Int64(bitPattern: arenaCurrent)) }
        if newBreak >= arenaStart && newBreak <= arenaEnd {
            arenaCurrent = newBreak
        }
        return ok(Int64(bitPattern: arenaCurrent))
    }

    private func sysMmap(addr: UInt64, length: Int, prot: Int32, flags: UInt64, guestFd: Int64, offset: Int64) -> SyscallOutcome {
        guard length > 0 && length <= 512 * 1024 * 1024 else { return fail(22) }
        let darwinFlags = ArgumentTranslator.translateMmapFlags(flags)
        var darwinFd: Int32 = -1
        if (flags & 0x20) == 0 {
            if guestFd == -1 {
                darwinFd = -1
            } else if let host = hostFd(forGuest: Int(guestFd)) {
                darwinFd = host
            } else {
                return fail(9)
            }
        }
        _ = addr // hint игнорируем: адрес выбирает хост, регион регистрируем явно
        let resultPtr: UnsafeMutableRawPointer? = Darwin.mmap(nil, length, prot, darwinFlags, darwinFd, offset)
        guard let ptr = resultPtr, UInt(bitPattern: ptr) != UInt.max else { return failErrno() }
        let guestAddr = UInt64(UInt(bitPattern: ptr))
        regions.append((start: guestAddr, length: length))
        // Библиотеки, которые ld.so маппит сам, тоже содержат svc: приватный
        // исполняемый файловый маппинг патчим в brk сразу при загрузке.
        if (prot & 0x4) != 0 && darwinFd != -1 && (flags & 0x01) == 0 {
            patchExecutableSVC(ptr: ptr, length: length)
        }
        return ok(Int64(bitPattern: guestAddr))
    }

    /// Прямой AOT для библиотек, которые ld.so маппит сам: патчер моста переводит
    /// svc в прямые вызовы стабов (при недоступности — fallback в brk внутри моста).
    private func patchExecutableSVC(ptr: UnsafeMutableRawPointer, length: Int) {
        _ = guest_patch_direct(ptr, length, 0)
    }

    private func sysMunmap(addr: UInt64, length: Int) -> SyscallOutcome {
        guard length > 0 else { return fail(22) }
        guard let index = regions.firstIndex(where: { addr >= $0.start && addr < $0.start + UInt64($0.length) }) else {
            return fail(22)
        }
        let region = regions[index]
        let regionEnd = region.start + UInt64(region.length)
        let unmapEnd = addr + UInt64(length)
        guard unmapEnd <= regionEnd else { return fail(22) }
        guard let ptr = UnsafeMutableRawPointer(bitPattern: UInt(addr)) else { return fail(14) }
        let rc = Darwin.munmap(ptr, length)
        if rc < 0 { return failErrno() }
        if addr == region.start && unmapEnd == regionEnd {
            regions.remove(at: index)
        } else if addr == region.start {
            regions[index] = (start: unmapEnd, length: Int(regionEnd - unmapEnd))
        } else if unmapEnd == regionEnd {
            regions[index] = (start: region.start, length: Int(addr - region.start))
        } else {
            regions[index] = (start: region.start, length: Int(addr - region.start))
            regions.insert((start: unmapEnd, length: Int(regionEnd - unmapEnd)), at: index + 1)
        }
        return ok(0)
    }

    private func sysMprotect(addr: UInt64, length: Int, prot: Int32) -> SyscallOutcome {
        guard regionPointer(forGuest: addr, length: length) != nil ||
              hostPointer(forGuest: addr, length: length) != nil else { return fail(12) }
        guard let ptr = UnsafeMutableRawPointer(bitPattern: UInt(addr)) else { return fail(14) }
        let rc = Darwin.mprotect(ptr, length, prot)
        return rc < 0 ? failErrno() : ok(0)
    }

    // MARK: - Время и прочее

    private func sysUname(bufPtr: UInt64) -> SyscallOutcome {
        let fields = ["Linux", "localhost", "6.1.0-linuxarm", "#1 SMP aarch64", "aarch64", ""]
        var bytes = [UInt8](repeating: 0, count: 65 * 6)
        for (index, field) in fields.enumerated() {
            for (i, byte) in [UInt8](field.utf8).enumerated() where i < 64 {
                bytes[index * 65 + i] = byte
            }
        }
        return writeGuestBytes(bufPtr, bytes) ? ok(0) : fail(14)
    }

    private func sysClockGettime(clockId: Int64, bufPtr: UInt64) -> SyscallOutcome {
        // Без Darwin.clock_gettime (clockid_t в Swift — отдельный непрозрачный тип):
        // REALTIME берём из Date, MONOTONIC — из systemUptime.
        let seconds: Double = clockId == 0 ? Date().timeIntervalSince1970 : ProcessInfo.processInfo.systemUptime
        let sec = Int64(seconds)
        let nsec = UInt64(max(0, (seconds - Double(sec)) * 1_000_000_000))
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            bytes[i] = UInt8((UInt64(bitPattern: sec) >> UInt64(i * 8)) & 0xFF)
            bytes[8 + i] = UInt8((nsec >> UInt64(i * 8)) & 0xFF)
        }
        return writeGuestBytes(bufPtr, bytes) ? ok(0) : fail(14)
    }

    private func sysNanosleep(reqPtr: UInt64, remPtr: UInt64) -> SyscallOutcome {
        guard let reqBytes = readGuestBytes(reqPtr, 16) else { return fail(14) }
        var req = reqBytes
        var rem = [UInt8](repeating: 0, count: 16)
        let rc = req.withUnsafeMutableBufferPointer { reqPtr_ in
            rem.withUnsafeMutableBufferPointer { remPtr_ in
                Darwin.nanosleep(UnsafeMutableRawPointer(reqPtr_.baseAddress!).assumingMemoryBound(to: timespec.self),
                                 UnsafeMutableRawPointer(remPtr_.baseAddress!).assumingMemoryBound(to: timespec.self))
            }
        }
        if rc != 0 { return failErrno() }
        if remPtr != 0 { _ = writeGuestBytes(remPtr, rem) }
        return ok(0)
    }

    // MARK: - Прочее (добавлено для настоящего запуска)

    private func sysGetcwd(bufPtr: UInt64, size: Int) -> SyscallOutcome {
        var bytes = [UInt8](cwd.utf8)
        bytes.append(0)
        guard size >= bytes.count else { return fail(34) } // ERANGE
        return writeGuestBytes(bufPtr, bytes) ? ok(Int64(bytes.count)) : fail(14)
    }

    private func sysReadlinkat(dirfd: Int64, pathPtr: UInt64, bufPtr: UInt64, bufsiz: Int) -> SyscallOutcome {
        guard let path = readGuestCString(pathPtr), !path.isEmpty else { return fail(14) }
        guard let normalized = resolveLinuxPath(dirfd: dirfd, path: path) else { return fail(2) }
        let hostURL = vfs.url(forNormalized: normalized)
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: hostURL.path) else {
            return FileManager.default.fileExists(atPath: hostURL.path) ? fail(22) : fail(2)
        }
        let targetBytes = [UInt8](target.utf8)
        let written = min(max(bufsiz, 0), targetBytes.count)
        guard written == 0 || writeGuestBytes(bufPtr, Array(targetBytes[0..<written])) else { return fail(14) }
        return ok(Int64(written))
    }

    private func sysClockNanosleep(clockId: Int64, flags: Int32, reqPtr: UInt64, remPtr: UInt64) -> SyscallOutcome {
        _ = clockId
        _ = flags // TIMER_ABSTIME пока не поддерживаем: спим относительное время
        return sysNanosleep(reqPtr: reqPtr, remPtr: remPtr)
    }

    private func sysSchedGetaffinity(pid: Int32, size: Int, maskPtr: UInt64) -> SyscallOutcome {
        _ = pid
        guard size >= 1 else { return fail(22) }
        let count = min(size, 8)
        let bytes = [UInt8](repeating: 0xFF, count: count)
        return writeGuestBytes(maskPtr, bytes) ? ok(Int64(count)) : fail(14)
    }

    private func sysGetgroups(size: Int, listPtr: UInt64) -> SyscallOutcome {
        if size == 0 { return ok(1) }
        guard size >= 1 else { return fail(22) }
        let gidValue: UInt32 = Darwin.getgid()
        var bytes: [UInt8] = []
        for i in 0..<4 {
            bytes.append(UInt8((gidValue >> UInt32(i * 8)) & 0xFF))
        }
        return writeGuestBytes(listPtr, bytes) ? ok(1) : fail(14)
    }

    private func sysGettimeofday(bufPtr: UInt64) -> SyscallOutcome {
        let t = Date().timeIntervalSince1970
        let sec = Int64(t)
        let usec = Int64((t - Double(sec)) * 1_000_000)
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<8 {
            bytes[i] = UInt8((UInt64(bitPattern: sec) >> UInt64(i * 8)) & 0xFF)
            bytes[8 + i] = UInt8((UInt64(bitPattern: usec) >> UInt64(i * 8)) & 0xFF)
        }
        return writeGuestBytes(bufPtr, bytes) ? ok(0) : fail(14)
    }

    private func sysPrlimit64(pid: Int32, resource: Int32, newPtr: UInt64, oldPtr: UInt64) -> SyscallOutcome {
        _ = pid
        _ = newPtr // установку лимитов игнорируем, только отчёт
        if oldPtr != 0 {
            // RLIMIT_STACK (3) ≈ нашему гостевому стеку, остальные — «без лимита».
            let cur: UInt64 = resource == 3 ? 8 * 1024 * 1024 : UInt64.max
            var bytes = [UInt8](repeating: 0, count: 16)
            for i in 0..<8 {
                bytes[i] = UInt8((cur >> UInt64(i * 8)) & 0xFF)
                bytes[8 + i] = bytes[i]
            }
            guard writeGuestBytes(oldPtr, bytes) else { return fail(14) }
        }
        return ok(0)
    }

    private func sysGetrandom(bufPtr: UInt64, buflen: Int) -> SyscallOutcome {
        guard buflen >= 0 && buflen <= 16 * 1024 * 1024 else { return fail(22) }
        if buflen == 0 { return ok(0) }
        var bytes = [UInt8](repeating: 0, count: buflen)
        bytes.withUnsafeMutableBufferPointer { Darwin.arc4random_buf($0.baseAddress, buflen) }
        return writeGuestBytes(bufPtr, bytes) ? ok(Int64(buflen)) : fail(14)
    }

    private func sysPoll(ufdsPtr: UInt64, nfds: Int, timeoutMsRaw: Int32) -> SyscallOutcome {
        guard nfds >= 0 && nfds <= 1024 else { return fail(22) }
        if nfds == 0 {
            let ms = timeoutMsRaw > 0 ? min(timeoutMsRaw, 1000) : 0
            if ms > 0 { Darwin.usleep(UInt32(ms) * 1000) }
            return ok(0)
        }
        guard let basePtr = hostPointer(forGuest: ufdsPtr, length: nfds * 8) else { return fail(14) }
        var hostFds: [pollfd] = []
        hostFds.reserveCapacity(nfds)
        for i in 0..<nfds {
            let guestFd = basePtr.loadUnaligned(fromByteOffset: i * 8, as: Int32.self)
            let events = basePtr.loadUnaligned(fromByteOffset: i * 8 + 4, as: Int16.self)
            var pfd = pollfd()
            pfd.events = events
            if guestFd >= 0, let host = hostFd(forGuest: Int(guestFd)) {
                pfd.fd = host
            } else {
                pfd.fd = -1
            }
            hostFds.append(pfd)
        }
        // Гость не должен весить приложение бесконечным ожиданием: режем таймаут до 1 c за вызов.
        let timeoutMs: Int32 = timeoutMsRaw < 0 ? 1000 : min(timeoutMsRaw, 1000)
        let rc = hostFds.withUnsafeMutableBufferPointer { Darwin.poll($0.baseAddress, nfds_t(nfds), timeoutMs) }
        if rc < 0 { return failErrno() }
        var ready = 0
        for i in 0..<nfds {
            let revents = hostFds[i].revents
            if revents != 0 { ready += 1 }
            basePtr.storeBytes(of: revents, toByteOffset: i * 8 + 6, as: Int16.self)
        }
        return ok(Int64(ready))
    }

    // MARK: - Сокеты

    private func translateLinuxSockaddr(_ bytes: [UInt8]) -> [UInt8]? {
        guard bytes.count >= 8 else { return nil }
        let family = UInt16(bytes[0]) | UInt16(bytes[1]) << 8
        guard family == 2 else { return nil } // только AF_INET на этом этапе
        var out = [UInt8](repeating: 0, count: 16)
        out[0] = 16
        out[1] = 2
        out[2] = bytes[2]
        out[3] = bytes[3]
        out[4] = bytes[4]
        out[5] = bytes[5]
        out[6] = bytes[6]
        out[7] = bytes[7]
        return out
    }

    private func darwinToLinuxSockaddr(_ darwin: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 16)
        guard darwin.count >= 8 else { return out }
        out[0] = 2
        out[1] = 0
        out[2] = darwin[2]
        out[3] = darwin[3]
        out[4] = darwin[4]
        out[5] = darwin[5]
        out[6] = darwin[6]
        out[7] = darwin[7]
        return out
    }

    private func sysSocket(domain: Int32, typeRaw: Int32, proto: Int32) -> SyscallOutcome {
        let type = typeRaw & 0xF // отрезаем SOCK_NONBLOCK/SOCK_CLOEXEC из type
        let host = Darwin.socket(domain, type, proto)
        if host < 0 { return failErrno() }
        if typeRaw & 0o2000000 != 0 { _ = Darwin.fcntl(host, 2, 1) }
        let guest = allocFD(hostFd: host, linuxPath: nil, hostPath: nil)
        return ok(Int64(guest))
    }

    private func sysBindLike(fd: Int, addrPtr: UInt64, addrLen: Int, isConnect: Bool) -> SyscallOutcome {
        guard let host = hostFd(forGuest: fd) else { return fail(9) }
        guard let linuxBytes = readGuestBytes(addrPtr, max(0, addrLen)) else { return fail(14) }
        guard var darwinAddr = translateLinuxSockaddr(linuxBytes) else { return fail(97) }
        let darwinAddrLen = socklen_t(darwinAddr.count)
        let rc = darwinAddr.withUnsafeMutableBufferPointer { buffer in
            let sockaddrPtr = UnsafeMutableRawPointer(buffer.baseAddress!).assumingMemoryBound(to: sockaddr.self)
            return isConnect
                ? Darwin.connect(host, sockaddrPtr, darwinAddrLen)
                : Darwin.bind(host, sockaddrPtr, darwinAddrLen)
        }
        return rc < 0 ? failErrno() : ok(0)
    }

    private func sysAccept4(fd: Int, addrPtr: UInt64, addrLenPtr: UInt64, flags: Int32) -> SyscallOutcome {
        guard let host = hostFd(forGuest: fd) else { return fail(9) }
        var darwinAddr = [UInt8](repeating: 0, count: 16)
        var outLen = socklen_t(16)
        let accepted = darwinAddr.withUnsafeMutableBufferPointer { buffer in
            Darwin.accept(host, UnsafeMutableRawPointer(buffer.baseAddress!).assumingMemoryBound(to: sockaddr.self), &outLen)
        }
        if accepted < 0 { return failErrno() }
        if flags & 0o2000000 != 0 { _ = Darwin.fcntl(accepted, 2, 1) }
        if flags & 0o4000 != 0 {
            let current = Darwin.fcntl(accepted, 3, 0)
            if current >= 0 { _ = Darwin.fcntl(accepted, 4, current | 0x4) }
        }
        let guest = allocFD(hostFd: accepted, linuxPath: nil, hostPath: nil)
        if addrPtr != 0 {
            _ = writeGuestBytes(addrPtr, darwinToLinuxSockaddr(darwinAddr))
            if addrLenPtr != 0 {
                _ = writeGuestBytes(addrLenPtr, [16, 0, 0, 0])
            }
        }
        return ok(Int64(guest))
    }

    private func sysSendto(fd: Int, bufPtr: UInt64, len: Int, flags: Int32, destPtr: UInt64, addrLen: Int) -> SyscallOutcome {
        guard let host = hostFd(forGuest: fd) else { return fail(9) }
        guard len >= 0, let ptr = hostPointer(forGuest: bufPtr, length: max(len, 0)) ?? (len == 0 ? UnsafeMutableRawPointer(bitPattern: 1) : nil) else {
            return fail(14)
        }
        let darwinFlags = flags & ~0x2000 // MSG_NOSIGNAL у Linux — на Darwin просто убираем бит
        if destPtr == 0 {
            let n = Darwin.sendto(host, ptr, len, darwinFlags, nil, 0)
            return n < 0 ? failErrno() : ok(Int64(n))
        }
        guard let linuxBytes = readGuestBytes(destPtr, max(0, addrLen)),
              var darwinAddr = translateLinuxSockaddr(linuxBytes) else { return fail(97) }
        let darwinAddrLen = socklen_t(darwinAddr.count)
        let n = darwinAddr.withUnsafeMutableBufferPointer { buffer in
            Darwin.sendto(host, ptr, len, darwinFlags,
                          UnsafeMutableRawPointer(buffer.baseAddress!).assumingMemoryBound(to: sockaddr.self),
                          darwinAddrLen)
        }
        return n < 0 ? failErrno() : ok(Int64(n))
    }

    private func sysRecvfrom(fd: Int, bufPtr: UInt64, len: Int, flags: Int32, addrPtr: UInt64, addrLenPtr: UInt64) -> SyscallOutcome {
        guard let host = hostFd(forGuest: fd) else { return fail(9) }
        guard len >= 0, let ptr = hostPointer(forGuest: bufPtr, length: max(len, 0)) ?? (len == 0 ? UnsafeMutableRawPointer(bitPattern: 1) : nil) else {
            return fail(14)
        }
        var darwinAddr = [UInt8](repeating: 0, count: 16)
        var outLen = socklen_t(16)
        let n = darwinAddr.withUnsafeMutableBufferPointer { buffer in
            Darwin.recvfrom(host, ptr, len, flags,
                            UnsafeMutableRawPointer(buffer.baseAddress!).assumingMemoryBound(to: sockaddr.self), &outLen)
        }
        if n < 0 { return failErrno() }
        if addrPtr != 0 {
            _ = writeGuestBytes(addrPtr, darwinToLinuxSockaddr(darwinAddr))
            if addrLenPtr != 0 { _ = writeGuestBytes(addrLenPtr, [16, 0, 0, 0]) }
        }
        return ok(Int64(n))
    }

    private func sysSetsockopt(fd: Int, level: Int32, optname: Int32, valPtr: UInt64, valLen: Int) -> SyscallOutcome {
        guard let host = hostFd(forGuest: fd) else { return fail(9) }
        guard valLen >= 0, valLen == 0 || hostPointer(forGuest: valPtr, length: valLen) != nil else { return fail(14) }
        if valLen == 0 {
            let rc = Darwin.setsockopt(host, level, optname, nil, 0)
            return rc < 0 ? failErrno() : ok(0)
        }
        let ptr = hostPointer(forGuest: valPtr, length: valLen)!
        let rc = Darwin.setsockopt(host, level, optname, ptr, socklen_t(valLen))
        return rc < 0 ? failErrno() : ok(0)
    }

    private func sysGetsockopt(fd: Int, level: Int32, optname: Int32, valPtr: UInt64, valLenPtr: UInt64) -> SyscallOutcome {
        guard let host = hostFd(forGuest: fd) else { return fail(9) }
        var buffer = [UInt8](repeating: 0, count: 4096)
        var outLen = socklen_t(buffer.count)
        let rc = buffer.withUnsafeMutableBufferPointer { Darwin.getsockopt(host, level, optname, $0.baseAddress, &outLen) }
        if rc < 0 { return failErrno() }
        let fits = Int(outLen)
        _ = writeGuestBytes(valPtr, Array(buffer[0..<min(fits, buffer.count)]))
        if valLenPtr != 0 { _ = writeGuestBytes(valLenPtr, [UInt8(outLen & 0xFF), UInt8((outLen >> 8) & 0xFF), 0, 0]) }
        return ok(0)
    }

    // MARK: - Потоки, процессы, execve

    @discardableResult
    private func writeU32(_ addr: UInt64, _ value: UInt32) -> Bool {
        writeGuestBytes(addr, [
            UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF),
            UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF),
        ])
    }

    private func sysFutex(uaddr: UInt64, op: Int32, val: Int32, timeoutPtr: UInt64) -> SyscallOutcome {
        let opBase = op & 0x7F
        switch opBase {
        case 0: // FUTEX_WAIT: опросная модель (WAKE ничего не меняет — ждём смены значения)
            guard let ptr = hostPointer(forGuest: uaddr, length: 4) else { return fail(14) }
            let expected = UInt32(bitPattern: val)
            var deadline: Date? = nil
            if timeoutPtr != 0, let tb = readGuestBytes(timeoutPtr, 16), tb.count == 16 {
                var sec: Int64 = 0
                var nsec: Int64 = 0
                for i in 0..<8 {
                    sec |= Int64(tb[i]) << UInt64(i * 8)
                    nsec |= Int64(tb[8 + i]) << UInt64(i * 8)
                }
                if sec > 0 || nsec > 0 {
                    deadline = Date().addingTimeInterval(Double(sec) + Double(nsec) / 1e9)
                }
            }
            while true {
                let current = ptr.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
                if current != expected { return fail(11) } // EAGAIN: значение изменилось, musl перечитает лок
                if let deadline = deadline, Date() >= deadline { return fail(110) } // ETIMEDOUT
                if guest_aborted() != 0 { return fail(4) } // EINTR
                guest_heartbeat_bump()
                Darwin.usleep(100)
            }
        default:
            return ok(0) // FUTEX_WAKE / FUTEX_REQUEUE и прочие
        }
    }

    private func copyGuestStack(from parentSp: UInt64, to top: UInt64) -> Int {
        let maxCopy = 256 * 1024
        var copied = 0
        while copied < maxCopy {
            let chunkAddr = parentSp + UInt64(copied)
            guard let src = hostPointer(forGuest: chunkAddr, length: 4096) else { break }
            let destAddr = top - UInt64(copied + 4096)
            guard let dest = UnsafeMutableRawPointer(bitPattern: UInt(destAddr)) else { break }
            dest.copyMemory(from: src, byteCount: 4096)
            copied += 4096
        }
        return copied
    }

    private func sysCloneCommon(flags: UInt64, newsp: UInt64, parentTidPtr: UInt64,
                                tls: UInt64, childTidPtr: UInt64, afterPC: UInt64) -> SyscallOutcome {
        guard let fn = spawnFn, let ex = spawnExecResolve, let ctx = spawnCtx else { return fail(38) }
        guard afterPC != 0 else { return fail(22) }
        var regs = [UInt64](repeating: 0, count: 21)
        var parentSp: UInt64 = 0
        regs.withUnsafeMutableBufferPointer { buf in
            guest_clone_snapshot(buf.baseAddress, &parentSp)
        }
        let isThread = (flags & 0x100) != 0 || (flags & 0x10000) != 0 // CLONE_VM | CLONE_THREAD
        registryLock.lock()
        let tid = nextGuestTid
        nextGuestTid += 1
        registryLock.unlock()

        var childSp = newsp
        if newsp == 0 {
            // Fork-стиль: общая память, но собственный стек с копией живых кадров родителя.
            guard let mapped = guest_mmap_any(1024 * 1024 + 4096) else { return fail(12) }
            _ = guest_mprotect(mapped, 4096, 0)
            let newBase = mapped.advanced(by: 4096)
            let newBaseAddr = UInt64(UInt(bitPattern: newBase))
            registerRegion(start: newBaseAddr, length: 1024 * 1024)
            let top = newBaseAddr + UInt64(1024 * 1024)
            let copied = copyGuestStack(from: parentSp, to: top)
            childSp = top &- UInt64(copied)
            if copied > 0 && regs[19] >= parentSp && regs[19] < parentSp + UInt64(copied) {
                regs[19] &+= (childSp &- parentSp)
            }
        }
        let hasTls: Int32 = (flags & 0x80000) != 0 ? 1 : 0     // CLONE_SETTLS
        let ctidPtr: UInt64 = (flags & 0x1000000) != 0 ? childTidPtr : 0  // CLONE_CHILD_SETTID
        let clearPtr: UInt64 = (flags & 0x200000) != 0 ? childTidPtr : 0  // CLONE_CHILD_CLEARTID
        let handle: UnsafeMutableRawPointer? = regs.withUnsafeBufferPointer { buf in
            guest_spawn_thread(afterPC, childSp, tls, hasTls, ctidPtr, clearPtr,
                               buf.baseAddress, tid, fn, ex, ctx)
        }
        guard let handle = handle else { return fail(11) } // EAGAIN
        if (flags & 0x100000) != 0 && parentTidPtr != 0 { // CLONE_PARENT_SETTID
            _ = writeU32(parentTidPtr, UInt32(bitPattern: Int32(tid)))
        }
        if !isThread {
            registryLock.lock()
            children[tid] = handle
            registryLock.unlock()
        }
        return ok(tid)
    }

    private func sysClone3(ptr: UInt64, size: Int, afterPC: UInt64) -> SyscallOutcome {
        guard size >= 80, let bytes = readGuestBytes(ptr, 88), bytes.count == 88 else { return fail(22) }
        func u64(_ off: Int) -> UInt64 {
            var v: UInt64 = 0
            for i in 0..<8 { v |= UInt64(bytes[off + i]) << UInt64(i * 8) }
            return v
        }
        let flags = u64(0)
        let childTidPtr = u64(16)
        let parentTidPtr = u64(24)
        let stack = u64(40)
        let stackSize = u64(48)
        let tls = u64(56)
        let newsp = stack == 0 ? 0 : stack &+ stackSize
        return sysCloneCommon(flags: flags, newsp: newsp, parentTidPtr: parentTidPtr,
                              tls: tls, childTidPtr: childTidPtr, afterPC: afterPC)
    }

    private func sysWait4(pid: Int32, statusPtr: UInt64, options: Int32) -> SyscallOutcome {
        let wnohang = (options & 1) != 0
        while true {
            registryLock.lock()
            var candidates: [(tid: Int64, handle: UnsafeMutableRawPointer)] = []
            if pid > 0 {
                if let h = children[Int64(pid)] { candidates.append((Int64(pid), h)) }
            } else {
                candidates = children.map { ($0.key, $0.value) }
            }
            registryLock.unlock()
            if candidates.isEmpty { return fail(10) } // ECHILD
            for (tid, handle) in candidates {
                if guest_thread_finished(handle) != 0 {
                    let code = guest_thread_exit_code(handle)
                    guest_thread_join(handle)
                    registryLock.lock()
                    children.removeValue(forKey: tid)
                    registryLock.unlock()
                    if statusPtr != 0 {
                        _ = writeU32(statusPtr, UInt32(bitPattern: code) << 8)
                    }
                    return ok(tid)
                }
            }
            if wnohang { return ok(0) }
            if guest_aborted() != 0 { return fail(4) } // EINTR
            guest_heartbeat_bump()
            Darwin.usleep(1000)
        }
    }

    private func readStringPtrArray(_ ptr: UInt64) -> [String]? {
        if ptr == 0 { return [] }
        var result: [String] = []
        for i in 0..<256 {
            guard let b = readGuestBytes(ptr + UInt64(i * 8), 8), b.count == 8 else { return nil }
            var v: UInt64 = 0
            for k in 0..<8 { v |= UInt64(b[k]) << UInt64(k * 8) }
            if v == 0 { break }
            guard let s = readGuestCString(v) else { return nil }
            result.append(s)
        }
        return result
    }

    private func fileHasELFMagic(_ url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        guard let data = try? fh.read(upToCount: 4), data.count == 4 else { return false }
        let bytes = [UInt8](data)
        return bytes[0] == 0x7F && bytes[1] == 0x45 && bytes[2] == 0x4C && bytes[3] == 0x46
    }

    private func sysExecve(pathPtr: UInt64, argvPtr: UInt64, envpPtr: UInt64) -> SyscallOutcome {
        guard let path = readGuestCString(pathPtr), !path.isEmpty else { return fail(14) }
        guard let normalized = resolveLinuxPath(dirfd: -100, path: path) else { return fail(2) }
        let url = vfs.url(forNormalized: normalized)
        guard FileManager.default.fileExists(atPath: url.path) else { return fail(2) }
        guard fileHasELFMagic(url) else { return fail(8) } // ENOEXEC
        guard let argv = readStringPtrArray(argvPtr), let envp = readStringPtrArray(envpPtr) else { return fail(14) }
        let finalArgv = argv.isEmpty ? [path] : argv
        return .exec(ExecRequest(path: normalized, argv: finalArgv, envp: envp))
    }

    private func sysChdir(pathPtr: UInt64) -> SyscallOutcome {
        guard let path = readGuestCString(pathPtr), !path.isEmpty else { return fail(14) }
        guard let normalized = resolveLinuxPath(dirfd: -100, path: path) else { return fail(2) }
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: vfs.url(forNormalized: normalized).path, isDirectory: &isDir)
        if !exists { return fail(2) }
        if !isDir.boolValue { return fail(20) } // ENOTDIR
        cwd = normalized
        return ok(0)
    }

    private func sysFchdir(fd: Int) -> SyscallOutcome {
        guard let entry = fds[fd], let linuxPath = entry.linuxPath else { return fail(9) }
        guard FileManager.default.fileExists(atPath: vfs.url(forNormalized: linuxPath).path) else { return fail(2) }
        cwd = linuxPath
        return ok(0)
    }
}
