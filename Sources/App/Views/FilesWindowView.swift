import SwiftUI

struct FilesWindowView: View {
    @EnvironmentObject var manager: AlpineDownloadManager
    @EnvironmentObject var windowManager: WindowManager

    @State private var path: String = "/"
    @State private var entries: [VFSEntry] = []
    @State private var selected: VFSEntry?

    private var vfs: VirtualFS { VirtualFS(root: manager.rootfsDirectory) }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider().background(Color.white.opacity(0.10))

            if entries.isEmpty {
                emptyState
            } else {
                List(entries) { entry in
                    Button(action: { open(entry) }) {
                        HStack(spacing: 10) {
                            Image(systemName: entry.isSymlink ? "link" : (entry.isDirectory ? "folder.fill" : "doc.fill"))
                                .foregroundColor(entry.isDirectory ? .blue : .secondary)
                                .frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(entry.name)
                                    .font(.system(size: 13, design: .monospaced))
                                    .lineLimit(1)
                                    .foregroundColor(.primary)
                                if let target = entry.symlinkTarget {
                                    Text("→ \(target)")
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            if entry.isDirectory {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundColor(.secondary)
                            } else {
                                Text(AlpineDownloadManager.formatBytes(entry.size))
                                    .font(.system(size: 12))
                                    .foregroundColor(.secondary)
                                    .monospacedDigit()
                            }
                        }
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(selected?.id == entry.id ? Color.white.opacity(0.10) : Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }

            if let selected = selected, !selected.isDirectory {
                Divider().background(Color.white.opacity(0.10))
                detailFooter(for: selected)
            }
        }
        .onAppear { reload() }
        .onChange(of: manager.state) { _, _ in reload() }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            Button(action: goBack) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .disabled(path == "/")
            .opacity(path == "/" ? 0.35 : 1)

            VStack(alignment: .leading, spacing: 1) {
                Text("RootFS")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(.secondary)
                Text(path)
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(1)
            }
            Spacer()
            Text("\(entries.count) объект(ов)")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Button(action: reload) {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 34))
                .foregroundColor(.secondary)
            Text("RootFS пока пуст")
                .font(.system(size: 14, weight: .semibold))
            Text("Загрузите и распакуйте Alpine в окне «Alpine Linux» — здесь появятся папки bin, etc, usr… с настоящей навигацией.")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button(action: { windowManager.openWindow(type: .alpine) }) {
                Label("Открыть Alpine Linux", systemImage: "cpu.fill")
                    .font(.system(size: 13, weight: .medium))
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func detailFooter(for entry: VFSEntry) -> some View {
        let url = vfs.url(forNormalized: entry.normalizedPath)
        let elf = entry.isSymlink ? nil : ELFParser.parseFile(at: url)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "doc.text.magnifyingglass")
                .foregroundColor(.orange)
                .font(.system(size: 14))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.normalizedPath)
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(1)
                if let elf = elf {
                    Text(elf.summary)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let target = entry.symlinkTarget {
                    Text("симлинк → \(target)")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                } else {
                    Text("\(AlpineDownloadManager.formatBytes(entry.size)) • не ELF")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func open(_ entry: VFSEntry) {
        if entry.isDirectory {
            path = entry.normalizedPath
            selected = nil
            reload()
        } else {
            selected = entry
        }
    }

    private func goBack() {
        guard path != "/" else { return }
        let parent = (path as NSString).deletingLastPathComponent
        path = parent.isEmpty ? "/" : parent
        selected = nil
        reload()
    }

    private func reload() {
        entries = vfs.list(normalizedPath: path)
        if let selected = selected, !entries.contains(where: { $0.id == selected.id }) {
            self.selected = nil
        }
    }
}
