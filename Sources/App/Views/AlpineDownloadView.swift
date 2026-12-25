import SwiftUI

struct AlpineDownloadView: View {
    @EnvironmentObject var manager: AlpineDownloadManager
    @EnvironmentObject var windowManager: WindowManager
    @State private var kernelLines: [String] = []

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 14) {
                header
                statusCard
                statsGrid
                if manager.isReady {
                    probeCard
                    kernelCard
                }
                cacheCard
                actions
                if showError {
                    errorCard(manager.lastError ?? "Неизвестная ошибка")
                }
                note
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            manager.updateSizes()
            if manager.isReady && manager.probeResult == nil {
                manager.runProbe()
            }
        }
    }

    // MARK: - Ядро: подготовка образа

    private var kernelCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ядро: образ программы")
                .font(.system(size: 14, weight: .semibold))
            Text("Осмотр образа: загрузка в гостевую память и патчинг svc→brk (кнопка ниже). Настоящий запуск с исполнением кода — статичный busybox и команда run в терминале.")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: loadKernelImage) {
                Label("Подгрузить busybox в гостевую память", systemImage: "cpu.fill")
                    .font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            Button(action: { manager.downloadStaticBusybox() }) {
                Label(manager.staticBusyboxInstalled ? "Статичный BusyBox уже установлен" : "Скачать статичный BusyBox (~640 КБ, для run)",
                      systemImage: "arrow.down.circle.fill")
                    .font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.bordered)
            .tint(.green)
            .disabled(manager.staticBusyboxDownloading || manager.staticBusyboxInstalled)
            if let text = manager.staticBusyboxText {
                Text(text)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("AOT-кэш переведённых образов: \(AlpineDownloadManager.formatBytes(manager.directorySize(at: manager.aotCacheDirectory)))")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Spacer()
                Button("Очистить") { manager.clearAOTCache() }
                    .font(.system(size: 12))
            }
            Text("Проверка в терминале: run /bin/busybox-static ls / — а динамический /bin/busybox запуск пробует через его musl-интерпретатор.")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(Array(kernelLines.enumerated()), id: \.0) { _, line in
                Text(line)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06))
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.10), lineWidth: 1))
    }

    private func loadKernelImage() {
        if manager.probeResult == nil { manager.runProbe() }
        guard let probe = manager.probeResult, let busyboxPath = probe.busyboxLinuxPath else {
            let diagVfs = VirtualFS(root: manager.rootfsDirectory)
            let names = diagVfs.list(normalizedPath: "/bin").map { $0.name }
            kernelLines = [
                "BusyBox не найден в RootFS (статус: \(manager.statusText)).",
                "В /bin: \(names.isEmpty ? "(пусто — RootFS не распакован?)" : names.prefix(20).joined(separator: ", "))",
                "Попробуйте скачать Alpine заново кнопкой выше.",
            ]
            return
        }
        let vfs = VirtualFS(root: manager.rootfsDirectory)
        let url = vfs.url(forNormalized: busyboxPath)
        do {
            let prog = try ELFLoader.load(fileURL: url)
            var lines: [String] = []
            lines.append("Загружен: \(busyboxPath)")
            lines.append("Точка входа: 0x\(String(prog.entry, radix: 16))")
            lines.append(prog.isStatic ? "Тип: статический (интерпретатор не нужен)" : "Интерпретатор: \(prog.interpreter ?? "—")")
            lines.append("Сегментов: \(prog.segments.count) • образ: \(AlpineDownloadManager.formatBytes(Int64(prog.imageSpan)))")
            lines.append("svc найдено: \(prog.svcSites.count) • запатчено в brk: \(prog.svcPatched)")
            kernelLines = lines
        } catch let error as GuestLoadError {
            kernelLines = ["Ошибка загрузки: \(error.messageText)"]
        } catch {
            kernelLines = ["Ошибка загрузки: \(error.localizedDescription)"]
        }
    }

    private var showError: Bool {
        if case .failed = manager.state { return manager.lastError != nil }
        return false
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(LinearGradient(colors: [Color.orange, Color(red: 0.75, green: 0.35, blue: 0.05)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 48, height: 48)
                    .shadow(color: Color.orange.opacity(0.35), radius: 8, x: 0, y: 3)
                Image(systemName: "cpu.fill")
                    .font(.system(size: 21, weight: .semibold))
                    .foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Alpine Linux")
                    .font(.system(size: 16, weight: .bold))
                Text("minirootfs • aarch64 • v\(manager.selectedVersion)")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Text("dl-cdn.alpinelinux.org")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            statusPill
        }
    }

    private var statusPill: some View {
        Text(manager.statusText)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(pillForeground)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(pillBackground)
            .cornerRadius(20)
    }

    private var pillForeground: Color {
        switch manager.state {
        case .ready: return .green
        case .failed: return .red
        case .downloading, .extracting: return .orange
        default: return .secondary
        }
    }

    private var pillBackground: Color {
        switch manager.state {
        case .ready: return Color.green.opacity(0.18)
        case .failed: return Color.red.opacity(0.18)
        case .downloading, .extracting: return Color.orange.opacity(0.18)
        default: return Color.white.opacity(0.10)
        }
    }

    // MARK: - Status / progress

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(manager.statusText, systemImage: statusIcon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(statusColor)
                Spacer()
                Text(percentText)
                    .font(.system(size: 14, weight: .bold))
                    .monospacedDigit()
            }

            if manager.state == .extracting {
                thickProgress(value: manager.extractionProgress, tint: .green)
                Text(extractionDetail)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            } else {
                thickProgress(value: manager.progress, tint: progressTint)
                Text(progressDetail)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.06))
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.10), lineWidth: 1))
    }

    private var statusIcon: String {
        switch manager.state {
        case .ready: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .downloading: return "arrow.down.circle.fill"
        case .extracting: return "shippingbox.fill"
        case .paused: return "pause.circle.fill"
        case .cached, .completed: return "internaldrive.fill"
        case .idle: return "circle"
        }
    }

    private var statusColor: Color {
        switch manager.state {
        case .ready: return .green
        case .failed: return .red
        case .downloading, .extracting: return .orange
        default: return .primary
        }
    }

    private var progressTint: Color {
        switch manager.state {
        case .ready: return .green
        case .failed: return .red
        default: return .orange
        }
    }

    private var percentText: String {
        if manager.state == .extracting { return "\(Int(manager.extractionProgress * 100))%" }
        if manager.totalBytes == 0 && manager.state != .ready { return "—" }
        return "\(Int(manager.progress * 100))%"
    }

    private var extractionDetail: String {
        let mb = Double(manager.extractionBytes) / (1024 * 1024)
        if manager.extractionEntries > 0 || manager.extractionBytes > 0 {
            return "Распаковка в Documents/Alpine/rootfs… \(String(format: "%.1f", mb)) MB • записей: \(manager.extractionEntries)"
        }
        return "Распаковка в Documents/Alpine/rootfs…"
    }

    private var progressDetail: String {
        switch manager.state {
        case .ready:
            return "Alpine \(manager.alpineVersion) готов: RootFS распакована и проверена."
        case .cached, .completed:
            return "\(manager.formattedSize) уже на диске — скачивать заново не нужно."
        case .paused:
            return "Пауза на \(manager.formattedSize). Продолжить можно докачкой."
        case .downloading:
            if manager.totalBytes > 0 {
                return "\(manager.formattedSize) из \(manager.formattedTotal) • \(manager.formattedSpeed)"
            }
            return "Соединяюсь с сервером…"
        case .idle:
            return manager.bytesDownloaded > 0
                ? "Частичный файл в кэше: \(manager.formattedSize). Докачаю с места разрыва."
                : "Нажмите «Скачать», чтобы получить базовую систему."
        case .failed:
            return "Проверьте сеть и попробуйте ещё раз."
        case .extracting:
            return extractionDetail
        }
    }

    private func thickProgress(value: Double, tint: Color) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.white.opacity(0.10))
                    .frame(height: 12)
                RoundedRectangle(cornerRadius: 6)
                    .fill(tint.gradient)
                    .frame(width: max(10, geo.size.width * CGFloat(min(max(value, 0), 1))), height: 12)
                    .animation(.easeOut(duration: 0.2), value: value)
            }
        }
        .frame(height: 12)
    }

    // MARK: - Stats

    private var statsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            StatCell(title: "Скачано", value: manager.formattedSize, icon: "arrow.down")
            StatCell(title: "Всего", value: manager.formattedTotal, icon: "doc")
            StatCell(title: "Скорость", value: manager.state == .downloading ? manager.formattedSpeed : "—", icon: "gauge.with.dots.needle.33percent")
            StatCell(title: "Осталось", value: manager.state == .downloading ? manager.formattedETA : "—", icon: "clock")
        }
    }

    // MARK: - Проверка RootFS

    @ViewBuilder
    private var probeCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Проверка RootFS")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Проверить ещё раз") { manager.runProbe() }
                    .font(.system(size: 12))
            }
            if let probe = manager.probeResult {
                probeRow("Система", probe.osName.map { name in probe.osVersion.map { "\(name) \($0)" } ?? name } ?? "—")
                probeRow("BusyBox", probe.busyboxLinuxPath ?? "не найден")
                if let elf = probe.busyboxELF {
                    probeRow("ELF", elf.summary)
                    probeRow("Линкер", elf.interpreter ?? "статический / не нужен")
                    probeRow("Файл линкера", probe.interpreterPresent ? "на месте ✓" : "нет в RootFS")
                    probeRow("Сегментов LOAD", "\(elf.loadSegmentCount)")
                } else {
                    probeRow("ELF", "не удалось разобрать")
                }
                probeRow("musl libc", probe.libcPresent ? "найдена ✓" : "не найдена")
                probeRow("/bin/sh", probe.shTarget.map { "→ \($0)" } ?? "обычный файл")
                probeRow("Готовность ядра", probe.ready ? "AArch64 ✓ можно грузить следующим этапом" : "нужна проверка")
            } else {
                Text("Нажмите «Проверить ещё раз» выше.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.06))
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.10), lineWidth: 1))
    }

    private func probeRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 118, alignment: .leading)
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
    }

    // MARK: - Cache

    private var cacheCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Кэш и файлы")
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Обновить") { manager.updateSizes() }
                    .font(.system(size: 12))
            }

            cacheRow(label: "Кэш загрузки", value: manager.formattedCacheSize, systemImage: "internaldrive")
            Divider().background(Color.white.opacity(0.08))
            cacheRow(label: "RootFS", value: manager.formattedRootfsSize, systemImage: "folder")
            Divider().background(Color.white.opacity(0.08))
            cacheRow(label: "Всего занимает", value: manager.formattedUsed, systemImage: "cylinder.split.1by2")

            VStack(alignment: .leading, spacing: 4) {
                Text("Documents/Alpine/cache/")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                Text(manager.fileName)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
            }
            .padding(.top, 2)

            if manager.cacheSizeBytes > 0 || manager.rootfsSizeBytes > 0 {
                Button(role: .destructive) { manager.clearCache() } label: {
                    Label("Очистить кэш загрузки", systemImage: "trash")
                        .font(.system(size: 13, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.bordered)
                .disabled(manager.state == .downloading || manager.state == .extracting)
            }
        }
        .padding(14)
        .background(Color.white.opacity(0.06))
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.10), lineWidth: 1))
    }

    private func cacheRow(label: String, value: String, systemImage: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 13))
                .foregroundColor(.secondary)
                .frame(width: 20)
            Text(label)
                .font(.system(size: 13))
            Spacer()
            Text(value)
                .font(.system(size: 13, weight: .medium))
                .monospacedDigit()
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Actions

    private var actions: some View {
        VStack(spacing: 10) {
            switch manager.state {
            case .idle, .failed:
                primaryButton(title: manager.bytesDownloaded > 0 ? "Продолжить загрузку" : "Скачать Alpine",
                              icon: "arrow.down.circle.fill") { manager.startDownload() }
                if manager.bytesDownloaded > 0 {
                    secondaryButton(title: "Удалить частичный файл", icon: "trash") { manager.clearCache() }
                }
            case .downloading:
                HStack(spacing: 10) {
                    primaryButton(title: "Пауза", icon: "pause.fill") { manager.pauseDownload() }
                    secondaryButton(title: "Отмена", icon: "xmark") { manager.cancelDownload() }
                }
            case .paused:
                HStack(spacing: 10) {
                    primaryButton(title: "Продолжить", icon: "play.fill") { manager.resumeDownload() }
                    secondaryButton(title: "Отмена", icon: "xmark") { manager.cancelDownload() }
                }
            case .cached, .completed:
                primaryButton(title: "Распаковать RootFS", icon: "shippingbox.fill") { manager.extractIfNeeded() }
                secondaryButton(title: "Скачать заново", icon: "arrow.clockwise") {
                    manager.clearCache()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { manager.startDownload() }
                }
            case .extracting:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Идёт настоящая распаковка tar.gz…")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            case .ready:
                primaryButton(title: "Открыть терминал", icon: "terminal.fill") {
                    windowManager.openWindow(type: .terminal)
                }
                HStack(spacing: 10) {
                    secondaryButton(title: "Файлы RootFS", icon: "folder") { windowManager.openWindow(type: .files) }
                    secondaryButton(title: "Скачать заново", icon: "arrow.clockwise") {
                        manager.clearAll()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { manager.startDownload() }
                    }
                }
            }
        }
    }

    private func primaryButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
        }
        .buttonStyle(.borderedProminent)
        .tint(.orange)
        .controlSize(.large)
    }

    private func secondaryButton(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 13, weight: .medium))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private func errorCard(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.red)
            Text(message)
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(Color.red.opacity(0.12))
        .cornerRadius(10)
    }

    private var note: some View {
        Text("Скачанный tar.gz кэшируется и проверяется по CRC32 при распаковке. Пауза докачивает по HTTP Range без повторной траты трафика.")
            .font(.system(size: 11))
            .foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct StatCell: View {
    let title: String
    let value: String
    let icon: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                Text(title.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            Text(value)
                .font(.system(size: 15, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06))
        .cornerRadius(10)
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
}
