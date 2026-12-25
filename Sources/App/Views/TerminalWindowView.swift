import SwiftUI

struct TerminalWindowView: View {
    @EnvironmentObject var manager: AlpineDownloadManager
    @State private var lines: [String] = []
    @State private var input: String = ""

    private let prompt = "localhost:~$"

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("LinuxARM Terminal — Alpine \(manager.selectedVersion) (aarch64)")
                        .foregroundColor(.white.opacity(0.55))
                    if manager.isReady {
                        Text("RootFS готов: Documents/Alpine/rootfs")
                            .foregroundColor(.green.opacity(0.8))
                    } else if manager.state == .cached || manager.state == .completed {
                        Text("Alpine в кэше, идёт подготовка RootFS…")
                            .foregroundColor(.orange.opacity(0.9))
                    } else {
                        Text("Alpine ещё не загружен — откройте «Alpine Linux» в Dock.")
                            .foregroundColor(.orange.opacity(0.9))
                    }
                    Text("Введите help для списка команд.")
                        .foregroundColor(.white.opacity(0.55))

                    ForEach(Array(lines.enumerated()), id: \.0) { _, line in
                        Text(line)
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
    }

    private func runCommand() {
        let command = input.trimmingCharacters(in: .whitespaces)
        guard !command.isEmpty else { return }
        input = ""
        lines.append("\(prompt) \(command)")

        let parts = command.split(separator: " ", maxSplits: 1).map(String.init)
        let cmd = parts.first ?? ""
        let arg = parts.count > 1 ? parts[1] : ""

        switch cmd {
        case "clear":
            lines.removeAll()
        case "help":
            lines.append(contentsOf: [
                "Команды: help, alpine, ls, echo <текст>, uname, clear",
                "  alpine — статус загрузки Alpine",
                "  ls     — содержимое RootFS (когда готов)",
            ])
        case "alpine":
            lines.append("Статус: \(manager.statusText) • v\(manager.selectedVersion)")
            lines.append("Кэш: \(manager.formattedCacheSize) • RootFS: \(manager.formattedRootfsSize)")
            lines.append("Файл: \(manager.fileName)")
        case "ls":
            lines.append(contentsOf: listRootfs())
        case "echo":
            lines.append(arg)
        case "uname":
            lines.append("Linux localhost 6.x-aarch64 Alpine \(manager.alpineVersion) aarch64")
        default:
            lines.append("sh: \(cmd): not found (этап трансляции ещё не подключён)")
        }
    }

    private func listRootfs() -> [String] {
        let root = manager.rootfsDirectory
        let fm = FileManager.default
        guard fm.fileExists(atPath: root.path),
              let items = try? fm.contentsOfDirectory(atPath: root.path),
              !items.isEmpty else {
            return ["(RootFS пуст — сначала загрузите Alpine)"]
        }
        return items.sorted().map { dir -> String in
            var isDir: ObjCBool = false
            let path = root.appendingPathComponent(dir).path
            let exists = fm.fileExists(atPath: path, isDirectory: &isDir)
            return exists && isDir.boolValue ? "\(dir)/" : dir
        }
    }
}
