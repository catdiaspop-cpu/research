import SwiftUI

struct TerminalWindowView: View {
    @EnvironmentObject var manager: AlpineDownloadManager
    @EnvironmentObject var windowManager: WindowManager

    @State private var lines: [String] = []
    @State private var input: String = ""
    @State private var cwd: String = "/root"
    @State private var didBoot: Bool = false
    @State private var loadedProgram: LoadedProgram?
    @State private var dispatcher: SyscallDispatcher?
    @State private var isRunningGuest: Bool = false
    @State private var outputTail: String = ""

    private var vfs: VirtualFS { VirtualFS(root: manager.rootfsDirectory) }

    private var prompt: String {
        let shown = cwd == "/root" ? "~" : cwd
        return "localhost:\(shown)$"
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(lines.enumerated()), id: \.0) { index, line in
                            Text(line)
                                .id(index)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        HStack(spacing: 6) {
                            Text(prompt)
                                .foregroundColor(.green)
                            Text(isRunningGuest ? "выполняется… (красная кнопка Stop — остановить)" : (input.isEmpty ? "█" : input + "█"))
                                .foregroundColor(.white)
                        }
                    }
                    .font(.system(size: 13, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .textSelection(.enabled)
                }
                .onChange(of: lines.count) { _, newCount in
                    if newCount > 0 {
                        withAnimation(.easeOut(duration: 0.15)) {
                            proxy.scrollTo(newCount - 1, anchor: .bottom)
                        }
                    }
                }
            }

            Divider().background(Color.white.opacity(0.10))

            HStack(spacing: 8) {
                Text(prompt)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(.green)
                TextField("команда…", text: $input)
                    .font(.system(size: 13, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .tint(.green)
                    .disabled(isRunningGuest)
                    .onSubmit(runCommand)
                if isRunningGuest {
                    Button(action: stopGuest) {
                        Image(systemName: "octagon.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.red)
                    }
                }
                Button(action: runCommand) {
                    Image(systemName: "return")
                        .font(.system(size: 12, weight: .semibold))
                }
                .disabled(isRunningGuest || input.trimmingCharacters(in: .whitespaces).isEmpty)
                .foregroundColor(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .background(Color(red: 0.04, green: 0.04, blue: 0.05))
        .onAppear {
            if !didBoot {
                didBoot = true
                bootLines()
            }
        }
        .onChange(of: manager.state) { _, _ in
            manager.updateSizes()
        }
    }

    private func bootLines() {
        if let crashURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent("crash.log"),
           let crashText = try? String(contentsOf: crashURL, encoding: .utf8),
           !crashText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("— предыдущий запуск приложения завершился КРАШЕМ приложения:")
            for crashLine in crashText.components(separatedBy: "\n") where !crashLine.isEmpty {
                lines.append(crashLine)
            }
            lines.append("— (запись из crash.log; пришли мне этот скриншот) —")
            try? FileManager.default.removeItem(at: crashURL)
        }
        lines.append("LinuxARM Terminal — Alpine \(manager.selectedVersion) (aarch64)")
        if manager.isReady {
            lines.append("RootFS готов: Documents/Alpine/rootfs")
            if let probe = manager.probeResult, let elf = probe.busyboxELF {
                lines.append("BusyBox: \(elf.summary)")
            }
        } else if manager.state == .cached || manager.state == .completed {
            lines.append("Alpine в кэше — распакуйте RootFS в окне Alpine Linux.")
        } else {
            lines.append("Alpine ещё не загружен — откройте «Alpine Linux» на рабочем столе.")
        }
        if vfs.exists(normalizedPath: "/bin/busybox-static") {
            lines.append("Статичный busybox на месте. Настоящий запуск: run /bin/busybox-static ls /")
        }
        lines.append("Введите help для списка команд.")
    }

    private func print(_ text: String) {
        for part in text.components(separatedBy: "\n") {
            lines.append(part)
        }
    }

    private func runCommand() {
        let command = input.trimmingCharacters(in: .whitespaces)
        guard !command.isEmpty else { return }
        input = ""
        lines.append("\(prompt) \(command)")

        let parts = command.split(separator: " ", maxSplits: 1).map(String.init)
        let cmd = parts.first ?? ""
        let arg = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""

        switch cmd {
        case "clear":
            lines.removeAll()
        case "help":
            print("""
            Команды: help, alpine, ls [путь], cd <путь>, pwd, cat <файл>,
                     file <файл>, syscalls [номер], uname, whoami, echo <текст>,
                     load [бинарник], demo, run <бинарник> [аргументы], date, clear, exit
            alpine — статус загрузки и проверка RootFS/ELF
            load   — загрузить ELF в гостевую память и запатчить svc->brk (только осмотр)
            run    — НАСТОЯЩИЙ ЗАПУСК: код выполняется, syscall'и ловит мост.
                     Пример: run /bin/busybox-static ls /
                     Статичный busybox качается кнопкой в окне Alpine Linux.
                     Ограничения v1: stdin — EOF, execve/clone пока нет, таймаут 60 c, Stop
            demo   — прогнать openat/read/fstat/getdents через транслятор
            ls/cd/cat/file работают по настоящей файловой системе внутри RootFS
            """)
        case "alpine":
            showAlpineStatus()
        case "ls":
            doList(path: arg.isEmpty ? cwd : arg)
        case "cd":
            doCd(path: arg)
        case "pwd":
            lines.append(cwd)
        case "cat":
            doCat(path: arg)
        case "file":
            doFile(path: arg)
        case "syscalls":
            doSyscalls(arg: arg)
        case "echo":
            lines.append(arg)
        case "uname":
            if let probe = manager.probeResult, let name = probe.osName {
                lines.append("Linux localhost \(name) \(probe.osVersion ?? "") aarch64 GNU/Linux")
            } else {
                lines.append("Linux localhost aarch64 (Alpine не загружен)")
            }
        case "whoami":
            lines.append(manager.isReady ? "root" : "guest (Alpine не загружен)")
        case "date":
            let formatter = DateFormatter()
            formatter.dateFormat = "EEE MMM d HH:mm:ss zzz yyyy"
            lines.append(formatter.string(from: Date()))
        case "run", "exec":
            runGuestCommand(command)
        case "load":
            _ = ensureLoaded(pathArg: arg)
        case "demo":
            runDemo()
        case "exit":
            if let window = windowManager.windows.first(where: { $0.type == .terminal }) {
                windowManager.closeWindow(id: window.id)
            }
        default:
            unknownCommand(cmd)
        }
    }

    private func showAlpineStatus() {
        lines.append("Статус: \(manager.statusText) • v\(manager.selectedVersion)")
        lines.append("Кэш: \(manager.formattedCacheSize) • RootFS: \(manager.formattedRootfsSize)")
        lines.append("Файл: \(manager.fileName)")
        if manager.isReady {
            if manager.probeResult == nil { manager.runProbe() }
            if let probe = manager.probeResult {
                lines.append("ОС: \(probe.osName ?? "—") \(probe.osVersion ?? "")")
                lines.append("BusyBox: \(probe.busyboxLinuxPath ?? "не найден")")
                if let elf = probe.busyboxELF {
                    lines.append("ELF: \(elf.summary)")
                    lines.append("Интерпретатор: \(elf.interpreter ?? "не нужен (static)")")
                }
                lines.append("musl: \(probe.libcPresent ? "найдена" : "не найдена") • готовность: \(probe.ready ? "AArch64 ✓" : "нет")")
            }
        }
    }

    private func doList(path: String) {
        guard let normalized = vfs.normalize(path, cwd: cwd) else {
            lines.append("ls: \(path): путь выходит за пределы RootFS")
            return
        }
        let url = vfs.url(forNormalized: normalized)
        if vfs.isDirectory(normalizedPath: normalized) {
            let entries = vfs.list(normalizedPath: normalized)
            if entries.isEmpty {
                lines.append("(пусто)")
            } else {
                for entry in entries {
                    var name = entry.name
                    if entry.isDirectory { name += "/" }
                    if entry.isSymlink, let target = entry.symlinkTarget {
                        name += " -> \(target)"
                    }
                    lines.append(name)
                }
            }
        } else if FileManager.default.fileExists(atPath: url.path) {
            lines.append((normalized as NSString).lastPathComponent)
        } else {
            lines.append("ls: \(path): No such file or directory")
        }
    }

    private func doCd(path: String) {
        let target = path.isEmpty ? "/root" : path
        guard let normalized = vfs.normalize(target, cwd: cwd) else {
            lines.append("cd: \(target): путь выходит за пределы RootFS")
            return
        }
        if vfs.isDirectory(normalizedPath: normalized) {
            cwd = normalized
        } else {
            lines.append("cd: \(target): No such file or directory")
        }
    }

    private func doCat(path: String) {
        guard !path.isEmpty else {
            lines.append("cat: нужен путь к файлу, например: cat /etc/os-release")
            return
        }
        guard let normalized = vfs.normalize(path, cwd: cwd) else {
            lines.append("cat: \(path): путь выходит за пределы RootFS")
            return
        }
        if vfs.isDirectory(normalizedPath: normalized) {
            lines.append("cat: \(path): Is a directory")
            return
        }
        let url = vfs.url(forNormalized: normalized)
        let size = vfs.fileSize(at: url)
        guard FileManager.default.fileExists(atPath: url.path) else {
            lines.append("cat: \(path): No such file or directory")
            return
        }
        guard size <= 262144 else {
            lines.append("cat: \(path): файл слишком большой (\(AlpineDownloadManager.formatBytes(size)))")
            return
        }
        if let text = vfs.readText(normalizedPath: normalized) {
            print(text)
        } else {
            lines.append("cat: \(path): не удалось прочитать как текст")
        }
    }

    private func doFile(path: String) {
        guard !path.isEmpty else {
            lines.append("file: нужен путь, например: file /bin/busybox")
            return
        }
        guard let normalized = vfs.normalize(path, cwd: cwd) else {
            lines.append("file: \(path): путь выходит за пределы RootFS")
            return
        }
        let url = vfs.url(forNormalized: normalized)
        if vfs.isDirectory(normalizedPath: normalized) {
            lines.append("\(normalized): directory")
            return
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            lines.append("file: \(path): No such file or directory")
            return
        }
        if let elf = ELFParser.parseFile(at: url) {
            lines.append("\(normalized): \(elf.summary)")
            if let interp = elf.interpreter {
                lines.append("  интерпретатор: \(interp)")
            }
            lines.append("  сегментов LOAD: \(elf.loadSegmentCount)")
        } else {
            lines.append("\(normalized): данные (не ELF), размер \(AlpineDownloadManager.formatBytes(vfs.fileSize(at: url)))")
        }
    }

    private func doSyscalls(arg: String) {
        if let number = Int(arg) {
            if let info = SyscallTable.lookup(number) {
                lines.append("#\(info.number) \(info.name) -> \(info.darwinEquivalent): \(info.note)")
            } else {
                lines.append("syscall #\(number): в таблице перевода пока нет")
            }
            return
        }
        lines.append("Таблица перевода Linux aarch64 -> Darwin (первые записи):")
        for info in SyscallTable.all.sorted(by: { $0.number < $1.number }).prefix(18) {
            lines.append("#\(info.number) \(info.name) -> \(info.darwinEquivalent)")
        }
        lines.append("Всего в таблице: \(SyscallTable.all.count). Использование: syscalls <номер>")
    }

    private func unknownCommand(_ cmd: String) {
        // Если бинарник реально есть в RootFS — честно говорим, что запуск ещё впереди.
        for dir in ["/bin", "/usr/bin", "/sbin", "/usr/sbin"] {
            let candidate = dir + "/" + cmd
            if vfs.exists(normalizedPath: candidate) {
                if let elf = ELFParser.parseFile(at: vfs.url(forNormalized: candidate)) {
                    lines.append("\(cmd): найден \(candidate) — \(elf.summary)")
                } else {
                    lines.append("\(cmd): найден \(candidate)")
                }
                lines.append("Настоящий запуск — командой: run \(candidate)")
                return
            }
        }
        lines.append("sh: \(cmd): not found")
    }

    // MARK: - Загрузка ELF и демо транслятора

    private func outcomeValue(_ outcome: SyscallOutcome) -> Int64 {
        switch outcome {
        case .value(let value): return value
        case .exit(let code): return Int64(code)
        case .exec: return 0
        }
    }

    private func ensureLoaded(pathArg: String) -> Bool {
        if dispatcher != nil && pathArg.isEmpty {
            if let prog = loadedProgram {
                lines.append("Образ уже загружен: точка входа 0x\(String(prog.entry, radix: 16)), svc запатчено: \(prog.svcPatched)")
            }
            return true
        }
        let probePath = RootFSProbe.inspect(rootfs: manager.rootfsDirectory).busyboxLinuxPath
        let rawPath = pathArg.isEmpty ? (probePath ?? "/bin/busybox") : pathArg
        guard let normalized = vfs.normalize(rawPath, cwd: cwd) else {
            lines.append("load: путь выходит за пределы RootFS")
            return false
        }
        let url = vfs.url(forNormalized: normalized)
        guard FileManager.default.fileExists(atPath: url.path) else {
            let binNames = vfs.list(normalizedPath: "/bin").map { $0.name }
            lines.append("load: \(normalized) не найден в RootFS (статус Alpine: \(manager.statusText))")
            lines.append("В /bin сейчас: \(binNames.isEmpty ? "(пусто)" : binNames.prefix(20).joined(separator: ", "))")
            lines.append("Сначала скачайте и распакуйте Alpine в окне Alpine Linux.")
            return false
        }
        do {
            let prog = try ELFLoader.load(fileURL: url)
            loadedProgram = prog
            let disp = SyscallDispatcher(memory: prog.memory, vfs: vfs, cwd: cwd)
            dispatcher = disp
            lines.append("Загружен \(normalized):")
            lines.append("  точка входа: 0x\(String(prog.entry, radix: 16)) • bias: 0x\(String(prog.loadBias, radix: 16))")
            lines.append(prog.isStatic ? "  тип: статический ELF (интерпретатор не нужен)" : "  интерпретатор: \(prog.interpreter ?? "—")")
            lines.append("  сегментов: \(prog.segments.count) • образ: \(AlpineDownloadManager.formatBytes(Int64(prog.imageSpan)))")
            lines.append("  svc найдено: \(prog.svcSites.count) • запатчено в brk: \(prog.svcPatched)")
            lines.append("  scratch-область: 0x\(String(prog.scratchAddress, radix: 16)) (\(prog.scratchSize / 1024) KB)")
            return true
        } catch let error as GuestLoadError {
            lines.append("load: \(error.messageText)")
            return false
        } catch {
            lines.append("load: \(error.localizedDescription)")
            return false
        }
    }

    private func le16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        guard offset + 1 < bytes.count else { return 0 }
        return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private func le32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        guard offset + 3 < bytes.count else { return 0 }
        return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
    }

    private func le64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        guard offset + 7 < bytes.count else { return 0 }
        var value: UInt64 = 0
        for i in 0..<8 { value |= UInt64(bytes[offset + i]) << UInt64(i * 8) }
        return value
    }

    private func runDemo() {
        guard ensureLoaded(pathArg: "") else { return }
        guard let prog = loadedProgram, let disp = dispatcher else { return }
        disp.cwd = cwd
        lines.append("— demo: выполняю syscall-вызовы через транслятор —")
        let scratch = prog.scratchAddress
        let pathAddr = scratch
        let bufAddr = scratch + 1024
        let statAddr = scratch + 8192
        let dentsAddr = scratch + 16384
        let mem = prog.memory
        let atFdcwd: UInt64 = UInt64(bitPattern: -100)

        // openat("/etc/os-release")
        guard mem.writeCString(atGuestAddress: pathAddr, "/etc/os-release") else { return }
        let fdRaw = outcomeValue(disp.handle(number: 56, args: [atFdcwd, pathAddr, 0, 0]))
        guard fdRaw >= 0 else {
            lines.append("openat -> ошибка \(-fdRaw)")
            return
        }
        lines.append("openat(AT_FDCWD, \"/etc/os-release\", O_RDONLY) -> fd \(fdRaw)")
        let nRead = outcomeValue(disp.handle(number: 63, args: [UInt64(fdRaw), bufAddr, 4096]))
        if nRead > 0, let bytes = mem.readBytes(atGuestAddress: bufAddr, count: Int(nRead)) {
            lines.append("read(fd, buf, 4096) -> \(nRead) байт:")
            print(String(decoding: bytes, as: UTF8.self))
        } else {
            lines.append("read -> \(nRead)")
        }
        let stRc = outcomeValue(disp.handle(number: 80, args: [UInt64(fdRaw), statAddr]))
        if stRc == 0, let statBytes = mem.readBytes(atGuestAddress: statAddr, count: 128) {
            let mode = le32(statBytes, 16)
            let size = Int64(bitPattern: le64(statBytes, 48))
            lines.append("fstat(fd, buf) -> mode 0o\(String(mode, radix: 8)), size \(size) (Linux struct stat собран транслятором)")
        }
        _ = outcomeValue(disp.handle(number: 62, args: [UInt64(fdRaw), 0, 0]))
        _ = outcomeValue(disp.handle(number: 57, args: [UInt64(fdRaw)]))

        // getdents64 по /etc
        guard mem.writeCString(atGuestAddress: pathAddr, "/etc") else { return }
        let dirFdRaw = outcomeValue(disp.handle(number: 56, args: [atFdcwd, pathAddr, UInt64(0o200000), 0]))
        guard dirFdRaw >= 0 else {
            lines.append("openat(/etc, O_DIRECTORY) -> ошибка \(-dirFdRaw)")
            return
        }
        let nDents = outcomeValue(disp.handle(number: 61, args: [UInt64(dirFdRaw), dentsAddr, 4096]))
        if nDents > 0, let dents = mem.readBytes(atGuestAddress: dentsAddr, count: Int(nDents)) {
            var names: [String] = []
            var offset = 0
            while offset + 19 <= dents.count {
                let reclen = Int(le16(dents, offset + 16))
                if reclen < 19 || offset + reclen > dents.count { break }
                let nameBytes = Array(dents[(offset + 19)..<(offset + reclen)])
                let nameEnd = nameBytes.firstIndex(of: 0) ?? nameBytes.count
                names.append(String(decoding: nameBytes[0..<nameEnd], as: UTF8.self))
                offset += reclen
            }
            lines.append("getdents64(/etc) -> \(nDents) байт, первые записи: \(names.prefix(10).joined(separator: ", "))")
        } else {
            lines.append("getdents64 -> \(nDents)")
        }
        _ = outcomeValue(disp.handle(number: 57, args: [UInt64(dirFdRaw)]))
        lines.append("— demo завершён: вызовы выполнял транслятор поверх Darwin —")
    }

    // MARK: - Настоящий запуск (run)

    private func stopGuest() {
        guest_request_abort()
        lines.append("— запрошена остановка процесса —")
    }

    private func runGuestCommand(_ command: String) {
        guard !isRunningGuest else {
            lines.append("run: процесс уже выполняется. Остановите его красной кнопкой Stop.")
            return
        }
        let tokens = command.split(separator: " ").map(String.init)
        let rawPath: String
        let args: [String]
        if tokens.count >= 2 {
            rawPath = tokens[1]
            args = Array(tokens.dropFirst(2))
        } else {
            rawPath = RootFSProbe.inspect(rootfs: manager.rootfsDirectory).busyboxLinuxPath ?? "/bin/busybox"
            args = []
        }
        guard let normalized = vfs.normalize(rawPath, cwd: cwd) else {
            lines.append("run: путь выходит за пределы RootFS")
            return
        }
        let url = vfs.url(forNormalized: normalized)
        guard FileManager.default.fileExists(atPath: url.path) else {
            let binNames = vfs.list(normalizedPath: "/bin").map { $0.name }
            lines.append("run: \(normalized) не найден (статус Alpine: \(manager.statusText))")
            lines.append("В /bin сейчас: \(binNames.isEmpty ? "(пусто)" : binNames.prefix(20).joined(separator: ", "))")
            lines.append("Подсказка: статичный busybox — кнопка в окне Alpine Linux; запуск: run /bin/busybox-static ls /")
            return
        }
        if let elf = ELFParser.parseFile(at: url) {
            lines.append("— run \(normalized) \(args.joined(separator: " ")) —")
            lines.append("  \(elf.summary)\(elf.interpreter.map { " • интерпретатор: \($0)" } ?? " • статический")")
        } else {
            lines.append("— run \(normalized) — (не ELF: запуск вряд ли получится, но пробуем)")
        }
        isRunningGuest = true
        outputTail = ""
        let rootfs = manager.rootfsDirectory
        let guestCwd = cwd
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = GuestProcessRunner.run(rootfs: rootfs, guestPath: normalized, args: args, cwd: guestCwd) { chunk in
                DispatchQueue.main.async { appendOutput(chunk) }
            }
            DispatchQueue.main.async { finishGuestRun(outcome) }
        }
    }

    private func appendOutput(_ chunk: String) {
        let text = outputTail + chunk
        let parts = text.components(separatedBy: "\n")
        outputTail = parts.last ?? ""
        for line in parts.dropLast() {
            lines.append(line)
        }
        if lines.count > 4000 {
            lines.removeFirst(lines.count - 4000)
        }
    }

    private func flushOutputTail() {
        if !outputTail.isEmpty {
            lines.append(outputTail)
            outputTail = ""
        }
    }

    private func finishGuestRun(_ outcome: GuestRunOutcome) {
        flushOutputTail()
        isRunningGuest = false
        if let errorText = outcome.errorText {
            lines.append("run: \(errorText)")
        }
        for note in outcome.notes {
            lines.append("  \(note)")
        }
        switch outcome.faultKind {
        case 0:
            lines.append("— процесс завершился, код \(outcome.exitCode ?? -1) —")
        case 1:
            lines.append("— SIGSEGV: обращение по адресу 0x\(String(outcome.faultAddress, radix: 16)) (pc 0x\(String(outcome.faultPC, radix: 16))) —")
        case 2:
            lines.append("— SIGILL: запрещённая инструкция на pc 0x\(String(outcome.faultPC, radix: 16)) —")
        case 3:
            lines.append(outcome.abortedByTimeout ? "— остановлен по таймауту 60 c —" : "— остановлен пользователем —")
        case 4:
            lines.append("— SIGABRT: гость вызвал abort() — обычно ld.so так умирает, не найдя библиотеку или отказав в загрузке —")
        case 5:
            lines.append("— другой сигнал от гостя (SIGBUS/SIGFPE) на pc 0x\(String(outcome.faultPC, radix: 16)) —")
        case 6:
            lines.append("— watchdog: гость завис (10 c без syscall'ов или больше 10 млн вызовов подряд) —")
        case 7:
            lines.append("— execve не удался: \(outcome.errorText ?? "неизвестная ошибка") —")
        default:
            lines.append("— процесс завершён (состояние \(outcome.faultKind)) —")
        }
        if outcome.faultKind != 0 {
            if outcome.faultInsn != 0 {
                lines.append("Инструкция по pc 0x\(String(outcome.faultPC, radix: 16)): 0x\(String(outcome.faultInsn, radix: 16))")
            }
            lines.append("Последние syscall'и гостя (#номер имя a0 a1 a2 → результат):")
            for entry in outcome.traceTail {
                lines.append("  \(entry)")
            }
            lines.append("Если падение повторится — пришлите этот трейс: по нему видно, на чём именно споткнулась программа.")
        }
    }

}
