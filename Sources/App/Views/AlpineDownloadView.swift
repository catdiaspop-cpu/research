import SwiftUI

struct AlpineDownloadView: View {
    @EnvironmentObject var manager: AlpineDownloadManager
    @EnvironmentObject var windowManager: WindowManager

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                header
                statusCard
                progressSection
                statsGrid
                cacheCard
                actions
                if showError {
                    errorCard(manager.lastError ?? "Неизвестная ошибка")
                }
                note
            }
            .padding(16)
        }
        .onAppear { manager.updateSizes() }
    }

    private var showError: Bool {
        if case .failed = manager.state { return manager.lastError != nil }
        return false
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13)
                    .fill(LinearGradient(colors: [Color.orange, Color(red: 0.75, green: 0.35, blue: 0.05)],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 50, height: 50)
                    .shadow(color: Color.orange.opacity(0.35), radius: 8, x: 0, y: 3)
                Image(systemName: "cpu.fill")
                    .font(.system(size: 22, weight: .semibold))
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
                Text("Распаковываю rootfs в Documents/Alpine/rootfs… \(Int(manager.extractionProgress * 100))%")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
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
        .cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.10), lineWidth: 0.5))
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

    private var progressDetail: String {
        switch manager.state {
        case .ready:
            return "Alpine \(manager.alpineVersion) готов. Можно открывать терминал."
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
            return "Идёт распаковка…"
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
                    .animation(.easeOut(duration: 0.25), value: value)
            }
        }
        .frame(height: 12)
    }

    // MARK: - Stats

    private var progressSection: some View {
        EmptyView()
    }

    private var statsGrid: some View {
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
            StatCell(title: "Скачано", value: manager.formattedSize, icon: "arrow.down")
            StatCell(title: "Всего", value: manager.formattedTotal, icon: "doc")
            StatCell(title: "Скорость", value: manager.state == .downloading ? manager.formattedSpeed : "—", icon: "gauge.with.dots.needle.33percent")
            StatCell(title: "Осталось", value: manager.state == .downloading ? manager.formattedETA : "—", icon: "clock")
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

            cacheRow(label: "Кэш загрузки", value: manager.formattedCacheSize,
                     systemImage: "internaldrive")
            Divider().background(Color.white.opacity(0.08))
            cacheRow(label: "RootFS", value: manager.formattedRootfsSize,
                     systemImage: "folder")
            Divider().background(Color.white.opacity(0.08))
            cacheRow(label: "Всего занимает", value: manager.formattedUsed,
                     systemImage: "cylinder.split.1by2")

            VStack(alignment: .leading, spacing: 4) {
                Text("Путь: Documents/Alpine/cache/")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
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
        .cornerRadius(14)
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.10), lineWidth: 0.5))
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
                primaryButton(title: "Подготовить RootFS", icon: "shippingbox.fill") { manager.extractIfNeeded() }
                secondaryButton(title: "Скачать заново", icon: "arrow.clockwise") {
                    manager.clearCache()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { manager.startDownload() }
                }
            case .extracting:
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Подождите, идёт распаковка…")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            case .ready:
                primaryButton(title: "Открыть терминал", icon: "terminal.fill") {
                    windowManager.openWindow(type: .terminal)
                }
                secondaryButton(title: "Скачать заново", icon: "arrow.clockwise") {
                    manager.clearAll()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { manager.startDownload() }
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
        .cornerRadius(12)
    }

    private var note: some View {
        Text("Файл кэшируется на устройстве: при повторном запуске скачивание не начинается заново. Пауза докачивает по HTTP Range, поэтому сеть не тратится дважды.")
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
        .cornerRadius(12)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.08), lineWidth: 0.5))
    }
}
