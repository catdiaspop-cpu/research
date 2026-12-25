import SwiftUI

struct FileEntry: Identifiable {
    let id = UUID()
    let name: String
    let isDir: Bool
    let size: Int64
}

struct FilesWindowView: View {
    @EnvironmentObject var manager: AlpineDownloadManager
    @State private var tab: String = "RootFS"
    @State private var entries: [FileEntry] = []

    var body: some View {
        VStack(spacing: 0) {
            Picker("Раздел", selection: $tab) {
                Text("RootFS").tag("RootFS")
                Text("Кэш").tag("Кэш")
            }
            .pickerStyle(.segmented)
            .padding(12)
            .onChange(of: tab) { _, _ in reload() }

            Divider().background(Color.white.opacity(0.10))

            if entries.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "folder.badge.questionmark")
                        .font(.system(size: 34))
                        .foregroundColor(.secondary)
                    Text(tab == "RootFS" ? "RootFS пока пуст" : "Кэш пуст")
                        .font(.system(size: 14, weight: .semibold))
                    Text(tab == "RootFS"
                         ? "Загрузите Alpine в окне «Alpine Linux» — здесь появятся папки bin, etc, usr…"
                         : "Сюда сохраняется скачанный tar.gz, чтобы не качать повторно.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(entries) { entry in
                    HStack(spacing: 10) {
                        Image(systemName: entry.isDir ? "folder.fill" : "doc.fill")
                            .foregroundColor(entry.isDir ? .blue : .secondary)
                            .frame(width: 22)
                        Text(entry.name)
                            .font(.system(size: 13, design: .monospaced))
                            .lineLimit(1)
                        Spacer()
                        Text(entry.isDir ? "—" : AlpineDownloadManager.formatBytes(entry.size))
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .monospacedDigit()
                    }
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }

            Divider().background(Color.white.opacity(0.10))

            HStack {
                Text(tab == "RootFS" ? manager.rootfsDirectory.path : manager.cacheDirectory.path)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    manager.updateSizes()
                    reload()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
        .onAppear { reload() }
    }

    private func reload() {
        let dir = tab == "RootFS" ? manager.rootfsDirectory : manager.cacheDirectory
        let fm = FileManager.default
        var result: [FileEntry] = []
        if let names = try? fm.contentsOfDirectory(atPath: dir.path) {
            for name in names.sorted() {
                let url = dir.appendingPathComponent(name)
                var isDir: ObjCBool = false
                let exists = fm.fileExists(atPath: url.path, isDirectory: &isDir)
                result.append(FileEntry(name: name,
                                         isDir: exists && isDir.boolValue,
                                         size: manager.fileSize(at: url)))
            }
        }
        entries = result
    }
}
