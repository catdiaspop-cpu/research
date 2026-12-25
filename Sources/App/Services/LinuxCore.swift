import Foundation

// MARK: - VirtualFS: Linux-пути внутри песочницы RootFS

struct VFSEntry: Identifiable {
    let id = UUID()
    let name: String
    /// Нормализованный Linux-путь, напр. "/usr/bin/busybox"
    let normalizedPath: String
    let isDirectory: Bool
    let isSymlink: Bool
    let symlinkTarget: String?
    let size: Int64
}

struct VirtualFS {
    let root: URL

    init(root: URL) {
        self.root = root
    }

    /// Нормализует Linux-путь относительно cwd.
    /// Возвращает nil, если путь пытается выйти выше корня RootFS.
    func normalize(_ path: String, cwd: String = "/root") -> String? {
        var raw = path.trimmingCharacters(in: .whitespaces)
        if raw.isEmpty { raw = cwd }
        if raw == "~" {
            raw = "/root"
        } else if raw.hasPrefix("~/") {
            raw = "/root" + String(raw.dropFirst(1))
        }
        if !raw.hasPrefix("/") {
            raw = cwd + "/" + raw
        }
        var parts: [String] = []
        for component in raw.split(separator: "/", omittingEmptySubsequences: true) {
            let part = String(component)
            if part == "." { continue }
            if part == ".." {
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
                continue
            }
            parts.append(part)
        }
        return "/" + parts.joined(separator: "/")
    }

    func url(forNormalized normalizedPath: String) -> URL {
        if normalizedPath == "/" { return root }
        var url = root
        for part in normalizedPath.split(separator: "/", omittingEmptySubsequences: true) {
            url.appendPathComponent(String(part))
        }
        return url
    }

    func resolve(_ path: String, cwd: String = "/root") -> URL? {
        guard let normalized = normalize(path, cwd: cwd) else { return nil }
        return url(forNormalized: normalized)
    }

    func exists(normalizedPath: String) -> Bool {
        FileManager.default.fileExists(atPath: url(forNormalized: normalizedPath).path)
    }

    func isDirectory(normalizedPath: String) -> Bool {
        var isDir: ObjCBool = false
        let path = url(forNormalized: normalizedPath).path
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }

    func fileSize(at url: URL) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }

    func list(normalizedPath: String) -> [VFSEntry] {
        let directory = url(forNormalized: normalizedPath)
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        var entries: [VFSEntry] = []
        for name in names {
            let childPath = normalizedPath == "/" ? "/" + name : normalizedPath + "/" + name
            let childURL = url(forNormalized: childPath)
            var isDir: ObjCBool = false
            let exists = fm.fileExists(atPath: childURL.path, isDirectory: &isDir)
            let target = try? fm.destinationOfSymbolicLink(atPath: childURL.path)
            entries.append(VFSEntry(
                name: name,
                normalizedPath: childPath,
                isDirectory: exists && isDir.boolValue,
                isSymlink: target != nil,
                symlinkTarget: target,
                size: target != nil ? 0 : fileSize(at: childURL)
            ))
        }
        return entries.sorted { left, right in
            if left.isDirectory != right.isDirectory { return left.isDirectory }
            return left.name.localizedCaseInsensitiveCompare(right.name) == .orderedAscending
        }
    }

    func readText(normalizedPath: String, maxBytes: Int = 262144) -> String? {
        let url = url(forNormalized: normalizedPath)
        guard fileSize(at: url) <= Int64(maxBytes),
              let data = try? Data(contentsOf: url) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - ELF64 (aarch64)

struct ELFSegment {
    let offset: UInt64
    let vaddr: UInt64
    let filesz: UInt64
    let memsz: UInt64
    let flags: UInt32
}

struct ELFInfo {
    let bits: Int
    let endian: String
    let elfType: String
    let elfTypeCode: Int
    let segments: [ELFSegment]
    let machine: String
    let machineCode: Int
    let isAArch64: Bool
    let entry: UInt64
    let interpreter: String?
    let loadSegmentCount: Int

    var summary: String {
        "ELF\(bits) \(endian), \(elfType), \(machine), точка входа 0x\(String(entry, radix: 16))"
    }
}

enum ELFError: Error {
    case message(String)

    var messageText: String {
        switch self {
        case .message(let text): return text
        }
    }
}

enum ELFParser {
    static func parse(data: Data) throws -> ELFInfo {
        let bytes = [UInt8](data)
        guard bytes.count >= 64 else {
            throw ELFError.message("Файл слишком мал для ELF")
        }
        guard bytes[0] == 0x7F && bytes[1] == 0x45 && bytes[2] == 0x4C && bytes[3] == 0x46 else {
            throw ELFError.message("Это не ELF-файл")
        }
        guard bytes[4] == 2 else {
            throw ELFError.message("Поддерживаются только 64-битные ELF")
        }
        let littleEndian = bytes[5] != 2

        func readU16(_ offset: Int) throws -> Int {
            guard offset >= 0 && offset + 2 <= bytes.count else { throw ELFError.message("ELF обрезан") }
            if littleEndian {
                return Int(bytes[offset]) | Int(bytes[offset + 1]) << 8
            }
            return Int(bytes[offset + 1]) | Int(bytes[offset]) << 8
        }
        func readU32(_ offset: Int) throws -> Int {
            guard offset >= 0 && offset + 4 <= bytes.count else { throw ELFError.message("ELF обрезан") }
            var value = 0
            if littleEndian {
                for i in 0..<4 { value |= Int(bytes[offset + i]) << UInt8(i * 8) }
            } else {
                for i in 0..<4 { value = (value << 8) | Int(bytes[offset + i]) }
            }
            return value
        }
        func readU64(_ offset: Int) throws -> UInt64 {
            guard offset >= 0 && offset + 8 <= bytes.count else { throw ELFError.message("ELF обрезан") }
            var value: UInt64 = 0
            if littleEndian {
                for i in 0..<8 { value |= UInt64(bytes[offset + i]) << UInt64(i * 8) }
            } else {
                for i in 0..<8 { value = (value << 8) | UInt64(bytes[offset + i]) }
            }
            return value
        }

        let elfTypeCode = try readU16(16)
        let machineCode = try readU16(18)
        let entry = try readU64(24)
        let phoff = Int(clamping: try readU64(32))
        let phEntrySize = try readU16(54)
        let phCount = try readU16(56)

        var interpreter: String?
        var loadSegments = 0
        var segments: [ELFSegment] = []
        if phCount > 0 && phEntrySize >= 56 && phoff > 0 {
            for index in 0..<phCount {
                let offset = phoff + index * phEntrySize
                guard offset + 56 <= bytes.count else { break }
                let programType = try readU32(offset)
                if programType == 1 {
                    loadSegments += 1
                    segments.append(ELFSegment(
                        offset: try readU64(offset + 8),
                        vaddr: try readU64(offset + 16),
                        filesz: try readU64(offset + 32),
                        memsz: try readU64(offset + 40),
                        flags: UInt32(try readU32(offset + 4))
                    ))
                } else if programType == 3 { // PT_INTERP
                    let interpOffset = Int(clamping: try readU64(offset + 8))
                    let interpSize = Int(clamping: try readU64(offset + 32))
                    if interpOffset < bytes.count && interpSize > 0 {
                        let end = min(bytes.count, interpOffset + interpSize)
                        var stop = interpOffset
                        while stop < end && bytes[stop] != 0 { stop += 1 }
                        interpreter = String(decoding: bytes[interpOffset..<stop], as: UTF8.self)
                    }
                }
            }
        }

        let typeName: String
        switch elfTypeCode {
        case 1: typeName = "REL"
        case 2: typeName = "EXEC"
        case 3: typeName = "DYN (PIE)"
        case 4: typeName = "CORE"
        default: typeName = "type \(elfTypeCode)"
        }
        let machineName: String
        switch machineCode {
        case 183: machineName = "AArch64"
        case 62: machineName = "x86-64"
        case 40: machineName = "ARM"
        case 243: machineName = "RISC-V"
        default: machineName = "machine \(machineCode)"
        }

        return ELFInfo(
            bits: 64,
            endian: littleEndian ? "little-endian" : "big-endian",
            elfType: typeName,
            elfTypeCode: elfTypeCode,
            segments: segments,
            machine: machineName,
            machineCode: machineCode,
            isAArch64: machineCode == 183,
            entry: entry,
            interpreter: interpreter,
            loadSegmentCount: loadSegments
        )
    }

    /// Читает только начало файла (заголовок + program headers + interp).
    static func parseFile(at url: URL) -> ELFInfo? {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            let data = try handle.read(upToCount: 262144) ?? Data()
            return try? parse(data: data)
        } catch {
            return nil
        }
    }
}

// MARK: - Проба установленного RootFS

struct RootFSProbeResult {
    let osName: String?
    let osVersion: String?
    let osID: String?
    let busyboxLinuxPath: String?
    let busyboxELF: ELFInfo?
    let interpreter: String?
    let interpreterPresent: Bool
    let libcPresent: Bool
    let shTarget: String?
    let ready: Bool
}

enum RootFSProbe {
    static func inspect(rootfs: URL) -> RootFSProbeResult {
        let vfs = VirtualFS(root: rootfs)
        let fm = FileManager.default

        var osName: String?
        var osVersion: String?
        var osID: String?
        if let text = vfs.readText(normalizedPath: "/etc/os-release") {
            for line in text.components(separatedBy: "\n") {
                let parts = line.split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2 else { continue }
                let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                switch parts[0] {
                case "NAME": osName = value
                case "VERSION": osVersion = value
                case "ID": osID = value
                default: break
                }
            }
        }

        func resolvedPath(_ normalized: String) -> String {
            var current = normalized
            for _ in 0..<8 {
                let linkURL = vfs.url(forNormalized: current)
                guard let target = try? fm.destinationOfSymbolicLink(atPath: linkURL.path) else { break }
                let dir = (current as NSString).deletingLastPathComponent
                let base = dir.isEmpty ? "/" : dir
                guard let next = vfs.normalize(target, cwd: base) else { break }
                current = next
            }
            return current
        }
        var busyboxPath: String?
        for candidate in ["/bin/busybox", "/usr/bin/busybox", "/bin/sh", "/usr/bin/sh", "/sbin/busybox", "/usr/sbin/busybox"] {
            if vfs.exists(normalizedPath: candidate) {
                busyboxPath = resolvedPath(candidate)
                break
            }
        }
        if busyboxPath == nil {
            for dir in ["/bin", "/usr/bin", "/sbin", "/usr/sbin"] {
                if let hit = vfs.list(normalizedPath: dir).first(where: { $0.name == "busybox" }) {
                    busyboxPath = resolvedPath(hit.normalizedPath)
                    break
                }
            }
        }
        var busyboxELF: ELFInfo?
        if let path = busyboxPath {
            busyboxELF = ELFParser.parseFile(at: vfs.url(forNormalized: path))
        }

        let interpreter = busyboxELF?.interpreter
        var interpreterPresent = false
        if let interpreter = interpreter {
            interpreterPresent = vfs.resolve(interpreter).map { fm.fileExists(atPath: $0.path) } ?? false
        }
        let libcPresent = ["/lib/libc.musl-aarch64.so.1", "/usr/lib/libc.musl-aarch64.so.1", "/lib/ld-musl-aarch64.so.1"]
            .contains { vfs.exists(normalizedPath: $0) }

        let shURL = vfs.url(forNormalized: "/bin/sh")
        let shTarget = try? fm.destinationOfSymbolicLink(atPath: shURL.path)

        return RootFSProbeResult(
            osName: osName,
            osVersion: osVersion,
            osID: osID,
            busyboxLinuxPath: busyboxPath,
            busyboxELF: busyboxELF,
            interpreter: interpreter,
            interpreterPresent: interpreterPresent,
            libcPresent: libcPresent,
            shTarget: shTarget,
            ready: busyboxPath != nil && busyboxELF?.isAArch64 == true
        )
    }
}

// MARK: - Таблица трансляции syscall'ов Linux aarch64 -> Darwin

struct SyscallInfo: Identifiable {
    let number: Int
    let name: String
    let darwinEquivalent: String
    let note: String

    var id: Int { number }
}

enum SyscallTable {
    private static func entry(_ number: Int, _ name: String, _ darwin: String, _ note: String) -> SyscallInfo {
        SyscallInfo(number: number, name: name, darwinEquivalent: darwin, note: note)
    }

    static let all: [SyscallInfo] = [
        entry(48, "faccessat", "faccessat", "режимы проверки те же"),
        entry(56, "openat", "openat", "флаги O_* в основном совпадают"),
        entry(57, "close", "close", "1-в-1"),
        entry(59, "pipe2", "pipe", "флаг O_CLOEXEC обрабатывается вручную"),
        entry(61, "getdents64", "getdents", "формат dirent другой — пересобирать"),
        entry(62, "lseek", "lseek", "1-в-1"),
        entry(63, "read", "read", "1-в-1"),
        entry(64, "write", "write", "1-в-1"),
        entry(23, "dup", "dup", "1-в-1"),
        entry(24, "dup3", "dup2", "O_CLOEXEC — через FD_CLOEXEC"),
        entry(25, "fcntl", "fcntl", "команды частично другие"),
        entry(29, "ioctl", "ioctl", "команды ioctl совпадают частично"),
        entry(79, "newfstatat", "fstatat", "структура stat другая — перевод полей"),
        entry(80, "fstat", "fstat", "структура stat другая — перевод полей"),
        entry(93, "exit", "exit", "1-в-1"),
        entry(94, "exit_group", "exit", "все потоки процесса завершаются"),
        entry(98, "futex", "__ulock_wait", "Darwin: скрытый ulock, семантика своя"),
        entry(101, "nanosleep", "nanosleep", "1-в-1"),
        entry(113, "clock_gettime", "clock_gettime", "1-в-1"),
        entry(124, "sched_yield", "sched_yield", "1-в-1"),
        entry(129, "kill", "kill", "сигналы почти те же"),
        entry(134, "rt_sigaction", "sigaction", "маски сигналов другие"),
        entry(135, "rt_sigprocmask", "pthread_sigmask", "1-в-1 по смыслу"),
        entry(139, "rt_sigreturn", "sigreturn", "нужен для обработки сигналов"),
        entry(160, "uname", "uname", "поля utsname другие"),
        entry(172, "getpid", "getpid", "1-в-1"),
        entry(198, "socket", "socket", "1-в-1"),
        entry(200, "bind", "bind", "1-в-1"),
        entry(201, "listen", "listen", "1-в-1"),
        entry(202, "accept", "accept", "1-в-1"),
        entry(203, "connect", "connect", "1-в-1"),
        entry(206, "sendto", "sendto", "1-в-1"),
        entry(207, "recvfrom", "recvfrom", "1-в-1"),
        entry(208, "setsockopt", "setsockopt", "1-в-1"),
        entry(209, "getsockopt", "getsockopt", "1-в-1"),
        entry(214, "brk", "brk", "куча растёт через mmap"),
        entry(215, "munmap", "munmap", "1-в-1"),
        entry(220, "clone", "pthread_create", "потоки; затем перевод на pthread+futex"),
        entry(221, "execve", "execve", "нужен загрузчик и патчинг svc"),
        entry(222, "mmap", "mmap", "флаги MAP_* в основном те же"),
        entry(226, "mprotect", "mprotect", "1-в-1"),
        entry(242, "accept4", "accept", "флаг O_NONBLOCK обрабатывается вручную"),
        entry(260, "wait4", "wait4", "1-в-1"),
        entry(0, "io_setup", "—", "io_uring/АО — пока ENOSYS"),
        entry(5, "fcntl64", "—", "на arm64 нет: номер относится к fcntl"),
        entry(17, "getcwd", "__getcwd", "в диспетчере реализован"),
        entry(19, "eventfd2", "—", "пока ENOSYS"),
        entry(20, "epoll_create1", "kqueue", "эпилог epoll → kqueue позже"),
        entry(22, "epoll_pwait", "—", "пока ENOSYS"),
        entry(72, "pselect6", "pselect", "частично реализован в диспетчере"),
        entry(73, "ppoll", "poll", "частично реализован в диспетчере"),
        entry(75, "vmsplice", "—", "пока ENOSYS"),
        entry(76, "splice", "—", "пока ENOSYS"),
        entry(78, "readlinkat", "readlinkat", "реализован в диспетчере"),
        entry(88, "utimensat", "utimes", "пока заглушка"),
        entry(96, "set_tid_address", "—", "реализован (возвращает tid)"),
        entry(115, "clock_nanosleep", "nanosleep", "реализован"),
        entry(123, "sched_getaffinity", "—", "реализован (1 CPU)"),
        entry(130, "tkill", "pthread_kill", "заглушки → 0"),
        entry(131, "tgkill", "pthread_kill", "заглушки → 0"),
        entry(158, "getgroups", "getgroups", "реализован"),
        entry(166, "umask", "umask", "реализован"),
        entry(167, "prctl", "—", "пока заглушка (0)"),
        entry(169, "gettimeofday", "gettimeofday", "реализован"),
        entry(174, "getuid", "getuid", "реализован"),
        entry(175, "geteuid", "geteuid", "реализован"),
        entry(176, "getgid", "getgid", "реализован"),
        entry(177, "getegid", "getegid", "реализован"),
        entry(178, "gettid", "—", "реализован (возвращает tid)"),
        entry(191, "semctl", "—", "пока ENOSYS"),
        entry(233, "madvise", "madvise", "заглушка → 0"),
        entry(261, "prlimit64", "getrlimit", "реализован (стек 8 МБ)"),
        entry(278, "getrandom", "getrandom", "реализован"),
        entry(291, "statx", "stat", "пока ENOSYS"),
        entry(435, "clone3", "—", "реализован в диспетчере (потоки)"),
        entry(281, "execveat", "—", "реализован как execve"),
        entry(49, "chdir", "chdir", "реализован в диспетчере"),
        entry(50, "fchdir", "fchdir", "реализован в диспетчере"),
        entry(437, "openat2", "—", "пока ENOSYS"),
    ]

    static let byNumber: [Int: SyscallInfo] = {
        var dict: [Int: SyscallInfo] = [:]
        for info in all { dict[info.number] = info }
        return dict
    }()

    static func lookup(_ number: Int) -> SyscallInfo? {
        byNumber[number]
    }
}
