import SwiftUI

struct TerminalWindowView: View {
    @EnvironmentObject var manager: AlpineDownloadManager
    @EnvironmentObject var windowManager: WindowManager

    @State private var lines: [String] = []
    @State private var input: String = ""
    @State private var cwd: String = "/root"
    @State private var didBoot: Bool = false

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
                            Text(input.isEmpty ? "█" : input + "█")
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
                    .onSubmit(runCommand)
                Button(action: runCommand) {
                    Image(systemName: "return")
                        .font(.system(size: 12, weight: .semibold))
                }
                .disabled(input.trimmingCharacters(in: .whitespaces).isEmpty)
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
                     date, clear, exit
            alpine — статус загрузки и проверка RootFS/ELF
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
                lines.append("Запуск Linux-бинарников — следующий этап ядра (ELF-загрузчик + патчинг svc).")
                return
            }
        }
        lines.append("sh: \(cmd): not found")
    }
}
