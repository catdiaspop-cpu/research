import SwiftUI

private enum SettingsSection: String, CaseIterable {
    case general
    case appearance
    case alpine
    case input
    case performance
    case about

    var title: String {
        switch self {
        case .general: return "Основные"
        case .appearance: return "Внешний вид"
        case .alpine: return "Alpine Linux"
        case .input: return "Ввод и оверлей"
        case .performance: return "Производительность"
        case .about: return "О программе"
        }
    }

    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .appearance: return "paintbrush"
        case .alpine: return "cpu.fill"
        case .input: return "cursorarrow"
        case .performance: return "bolt.fill"
        case .about: return "info.circle"
        }
    }
}

struct SettingsWindowView: View {
    @EnvironmentObject var manager: AlpineDownloadManager
    @EnvironmentObject var windowManager: WindowManager

    @State private var section: SettingsSection = .general

    // Основные
    @AppStorage("openTerminalOnLaunch") private var openTerminalOnLaunch: Bool = false
    @AppStorage("showDock") private var showDock: Bool = true

    // Внешний вид
    @AppStorage("wallpaper") private var wallpaper: String = "depth"
    @AppStorage("useTransparency") private var useTransparency: Bool = true
    @AppStorage("batterySaver") private var batterySaver: Bool = false
    @AppStorage("dockIconSize") private var dockIconSize: Double = 48
    @AppStorage("windowSizePreset") private var windowSizePreset: String = "normal"

    // Ввод
    @AppStorage("cursorMode") private var cursorMode: String = "trackpad"
    @AppStorage("floatingButtons") private var floatingButtons: Bool = false
    @AppStorage("keyboardMode") private var keyboardMode: String = "Обычная"
    @AppStorage("cursorSensitivity") private var cursorSensitivity: Double = 1.0
    @AppStorage("showLeftClick") private var showLeftClick: Bool = true
    @AppStorage("showRightClick") private var showRightClick: Bool = true
    @AppStorage("clickBtnSize") private var clickBtnSize: Double = 56
    @AppStorage("clickBtnOpacity") private var clickBtnOpacity: Double = 0.85
    @AppStorage("leftBtnX") private var leftBtnX: Double = -1
    @AppStorage("leftBtnY") private var leftBtnY: Double = -1
    @AppStorage("rightBtnX") private var rightBtnX: Double = -1
    @AppStorage("rightBtnY") private var rightBtnY: Double = -1

    // Производительность
    @AppStorage("jitEnabled") private var jitEnabled: Bool = true
    @AppStorage("aotCacheEnabled") private var aotCacheEnabled: Bool = true
    @AppStorage("targetFPS") private var targetFPS: String = "60"

    private var totalUsedBytes: Int64 { manager.cacheSizeBytes + manager.rootfsSizeBytes }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            sidebar
            Divider().background(Color.white.opacity(0.10))
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { manager.updateSizes() }
    }

    // MARK: - Сайдбар

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsSection.allCases, id: \.self) { item in
                Button(action: { section = item }) {
                    HStack(spacing: 9) {
                        Image(systemName: item.icon)
                            .font(.system(size: 13))
                            .frame(width: 20)
                            .foregroundColor(section == item ? .orange : .secondary)
                        Text(item.title)
                            .font(.system(size: 13, weight: section == item ? .semibold : .regular))
                            .foregroundColor(section == item ? .primary : .secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(section == item ? Color.white.opacity(0.10) : Color.clear)
                    .cornerRadius(8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            Spacer()

            storageMini
        }
        .padding(10)
        .frame(width: 176)
        .background(Color.white.opacity(0.04))
    }

    private var storageMini: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Хранилище")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
            Text(AlpineDownloadManager.formatBytes(totalUsedBytes))
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
            Text("кэш + RootFS")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
            Button("Открыть Alpine") { windowManager.openWindow(type: .alpine) }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.bordered)
                .tint(.orange)
                .controlSize(.small)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(0.06))
        .cornerRadius(10)
    }

    // MARK: - Детали по разделам

    private var detail: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 16) {
                Text(section.title)
                    .font(.system(size: 19, weight: .bold))

                switch section {
                case .general: generalSection
                case .appearance: appearanceSection
                case .alpine: alpineSection
                case .input: inputSection
                case .performance: performanceSection
                case .about: aboutSection
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var generalSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            card {
                toggleRow(icon: "dock.rectangle", title: "Показывать Dock", subtitle: "Плавающая панель приложений внизу экрана", binding: $showDock)
                divider
                toggleRow(icon: "terminal", title: "Открывать терминал при запуске", subtitle: "Срабатывает при следующем старте приложения", binding: $openTerminalOnLaunch)
            }

            card {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Ориентация", systemImage: "rectangle.rotate.90")
                        .font(.system(size: 13, weight: .medium))
                    Text("Интерфейс рассчитан на горизонтальный экран: окна всегда остаются в его пределах, а разворот кнопкой в заголовке занимает весь рабочий стол между строкой меню и Dock.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
            }

            card {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Быстрые переходы")
                        .font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 8) {
                        quickButton("Alpine Linux", "cpu.fill") { windowManager.openWindow(type: .alpine) }
                        quickButton("Terminal", "terminal") { windowManager.openWindow(type: .terminal) }
                        quickButton("Files", "folder") { windowManager.openWindow(type: .files) }
                        Spacer()
                    }
                }
                .padding(.vertical, 6)
            }
        }
    }

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            card {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Обои рабочего стола")
                        .font(.system(size: 13, weight: .medium))
                    HStack(spacing: 12) {
                        wallpaperPreview(key: "depth", label: "Глубина",
                                         colors: [Color(red: 0.05, green: 0.12, blue: 0.35), Color(red: 0.02, green: 0.03, blue: 0.10)])
                        wallpaperPreview(key: "sunset", label: "Закат",
                                         colors: [Color(red: 0.98, green: 0.45, blue: 0.28), Color(red: 0.10, green: 0.08, blue: 0.30)])
                        wallpaperPreview(key: "ocean", label: "Океан",
                                         colors: [Color(red: 0.02, green: 0.35, blue: 0.55), Color(red: 0.05, green: 0.15, blue: 0.40)])
                        wallpaperPreview(key: "graphite", label: "Графит",
                                         colors: [Color(red: 0.16, green: 0.16, blue: 0.18), Color(red: 0.07, green: 0.07, blue: 0.09)])
                        Spacer()
                    }
                }
                .padding(.vertical, 6)
            }

            card {
                toggleRow(icon: "sparkles", title: "Полупрозрачные панели", subtitle: "Меню, панель задач и окна становятся «стеклянными»", binding: $useTransparency)
                divider
                toggleRow(icon: "battery.25", title: "Экономия батареи", subtitle: "Выключает прозрачность и лишние анимации панелей", binding: $batterySaver)
                divider
                sliderRow(title: "Размер значков в Dock/на рабочем столе", valueText: "\(Int(dockIconSize)) pt",
                          value: $dockIconSize, range: 36...60, step: 4)
                divider
                pickerRow(title: "Размер новых окон", selection: $windowSizePreset, options: [
                    ("compact", "Компактный"), ("normal", "Обычный"), ("large", "Крупный"),
                ])
            }
        }
    }

    private var alpineSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            card {
                HStack(spacing: 10) {
                    Image(systemName: "cpu.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.orange)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Alpine Linux \(manager.selectedVersion)")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Статус: \(manager.statusText) • aarch64 minirootfs")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Picker("Версия", selection: Binding(
                        get: { manager.selectedVersion },
                        set: { manager.selectVersion($0) }
                    )) {
                        ForEach(manager.availableVersions, id: \.self) { version in
                            Text(version).tag(version)
                        }
                    }
                    .pickerStyle(.menu)
                    .disabled(manager.state == .downloading || manager.state == .extracting)
                }
                .padding(.vertical, 6)
                divider
                storageRow(label: "Кэш загрузки (tar.gz)", value: manager.formattedCacheSize, fraction: cacheFraction)
                storageRow(label: "RootFS (распакованный)", value: manager.formattedRootfsSize, fraction: rootfsFraction)
                HStack(spacing: 8) {
                    Button { windowManager.openWindow(type: .alpine) } label: {
                        Label("Менеджер Alpine", systemImage: "cpu.fill")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)

                    if manager.state == .idle || manager.isFailed {
                        Button { manager.startDownload() } label: {
                            Label(manager.bytesDownloaded > 0 ? "Продолжить загрузку" : "Скачать Alpine", systemImage: "arrow.down.circle.fill")
                                .font(.system(size: 12, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                    }

                    Button(role: .destructive) { manager.clearCache() } label: {
                        Label("Очистить кэш", systemImage: "trash")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .disabled(manager.state == .downloading || manager.state == .extracting || totalUsedBytes == 0)

                    Spacer()

                    Button { manager.updateSizes() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.bordered)
                    .help("Обновить размеры")
                }
                .padding(.top, 10)
            }

            if let probe = manager.probeResult, manager.isReady {
                card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Проверка RootFS")
                            .font(.system(size: 13, weight: .semibold))
                        probeLine("Система", probe.osName.map { "\( $0 ) \(probe.osVersion ?? "")" } ?? "—")
                        probeLine("BusyBox", probe.busyboxLinuxPath ?? "—")
                        if let elf = probe.busyboxELF {
                            probeLine("ELF", elf.summary)
                            probeLine("Архитектура", elf.isAArch64 ? "AArch64 ✓" : elf.machine)
                            probeLine("Интерпретатор", (probe.interpreter ?? "—") + (probe.interpreterPresent ? " ✓" : " (нет файла)"))
                        }
                        probeLine("musl libc", probe.libcPresent ? "найдена ✓" : "не найдена")
                    }
                    .padding(.vertical, 6)
                }
            }

            Text("Файлы хранятся в Documents/Alpine/: cache — скачанный tar.gz, rootfs — распакованная система. Повторный запуск ничего не качает заново.")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var cacheFraction: Double {
        let total = Double(totalUsedBytes)
        guard total > 0 else { return 0 }
        return Double(manager.cacheSizeBytes) / total
    }

    private var rootfsFraction: Double {
        let total = Double(totalUsedBytes)
        guard total > 0 else { return 0 }
        return Double(manager.rootfsSizeBytes) / total
    }

    private var inputSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            card {
                pickerRow(title: "Режим курсора", selection: $cursorMode, options: [
                    ("off", "Выключен"),
                    ("trackpad", "Трэкпад (по столу)"),
                    ("trackpadFull", "Трэкпад (весь экран)"),
                    ("direct", "Прямой палец"),
                ])
                divider
                sliderRow(title: "Чувствительность трэкпада", valueText: String(format: "%.2f×", cursorSensitivity),
                          value: $cursorSensitivity, range: 0.3...3.0, step: 0.25)
                divider
                toggleRow(icon: "hand.tap", title: "Плавающие быстрые кнопки", subtitle: "Terminal, Files и Alpine справа", binding: $floatingButtons)
                divider
                pickerRow(title: "Режим экранной клавиатуры", selection: $keyboardMode, options: [
                    ("Обычная", "Обычная"), ("Игровая", "Игровая"), ("Полная", "Полная"),
                ])
            }
            card {
                Text("Кнопки ЛКМ / ПКМ поверх экрана")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.bottom, 2)
                toggleRow(icon: "cursorarrow.click", title: "Кнопка ЛКМ", subtitle: "Клик в точке курсора; кнопка тянется пальцем в любое место", binding: $showLeftClick)
                divider
                toggleRow(icon: "cursorarrow.click.2", title: "Кнопка ПКМ", subtitle: "Правый клик в точке курсора (на окне — фокус)", binding: $showRightClick)
                divider
                sliderRow(title: "Размер кнопок", valueText: "\(Int(clickBtnSize)) pt",
                          value: $clickBtnSize, range: 44...80, step: 4)
                divider
                sliderRow(title: "Прозрачность кнопок", valueText: "\(Int(clickBtnOpacity * 100))%",
                          value: $clickBtnOpacity, range: 0.3...1.0, step: 0.05)
                divider
                Button("Сбросить позиции кнопок") {
                    leftBtnX = -1
                    leftBtnY = -1
                    rightBtnX = -1
                    rightBtnY = -1
                }
                .font(.system(size: 12, weight: .medium))
                .buttonStyle(.bordered)
                .padding(.vertical, 6)
            }
            card {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Как работает мышь", systemImage: "cursorarrow")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Трэкпад: свайп пальцем по рабочему столу двигает курсор — захватывать саму стрелку не нужно; тап по пустому столу — клик туда, где палец. «Весь экран» перехватывает касания поверх окон: дальше клики только курсором и кнопками ЛКМ/ПКМ, как в Pojav/Winlator. «Прямой палец»: курсор точно под пальцем, отпускание без движения — клик в этой точке.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
            }
            card {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Экранная клавиатура — следующий этап оверлея", systemImage: "keyboard")
                        .font(.system(size: 13, weight: .semibold))
                    Text("Настройка режима уже сохраняется. Сама клавиатура появится вместе с полноценным оверлеем ввода для Linux-приложений (как в Pojav/Winlator): виртуальный курсор, кнопки действий и доставка нажатий гостевой системе.")
                        .font(.system(size: 12))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 6)
            }
        }
    }

    private var performanceSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            card {
                toggleRow(icon: "bolt.fill", title: "JIT", subtitle: "Ускорение трансляции, если сайдлоадер выдаст JIT", binding: $jitEnabled)
                divider
                toggleRow(icon: "gearshape.2", title: "AOT-кэш трансляции", subtitle: "Переведённые бинарники не переводятся заново при каждом запуске", binding: $aotCacheEnabled)
                divider
                pickerRow(title: "Лимит кадров (FPS)", selection: $targetFPS, options: [
                    ("30", "30 FPS"), ("60", "60 FPS"), ("120", "120 FPS"),
                ])
            }
            Text("Настройки производительности начнут действовать, когда подключим ядро: трансляцию svc-вызовов и собственный Metal-рендер. Экономия батареи в разделе «Внешний вид» работает уже сейчас.")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var aboutSection: some View {
        card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.orange.gradient)
                            .frame(width: 38, height: 38)
                        Image(systemName: "cpu.fill")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("LinuxARM")
                            .font(.system(size: 15, weight: .bold))
                        Text("Near-native ARM64 Linux на iOS")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                }
                Text("Идея: CPU один и тот же (ARM64), поэтому эмулировать процессор не нужно — переводим только системные вызовы Linux в Darwin и рисуем через собственный Metal-враппер. Распространение — sideload.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Сейчас: рабочий стол в стиле Windows, загрузка Alpine с докачкой и кэшем, настоящая распаковка tar.gz, проверка ELF и VirtualFS. Дальше: ELF-загрузчик с патчингом svc, сеть, графика.")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 6)
        }
    }

    // MARK: - Элементы

    private var divider: some View {
        Divider().background(Color.white.opacity(0.08)).padding(.leading, 32)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.white.opacity(0.06))
            .cornerRadius(12)
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.10), lineWidth: 1))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func toggleRow(icon: String, title: String, subtitle: String, binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .medium))
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(.orange)
        .padding(.vertical, 7)
    }

    private func sliderRow(title: String, valueText: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 13))
                Spacer()
                Text(valueText)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .monospacedDigit()
            }
            Slider(value: value, in: range, step: step)
                .tint(.orange)
        }
        .padding(.vertical, 7)
    }

    private func pickerRow(title: String, selection: Binding<String>, options: [(String, String)]) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 13))
            Spacer()
            Picker(title, selection: selection) {
                ForEach(options, id: \.0) { value, label in
                    Text(label).tag(value)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
        }
        .padding(.vertical, 5)
    }

    private func wallpaperPreview(key: String, label: String, colors: [Color]) -> some View {
        Button(action: { wallpaper = key }) {
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 8)
                    .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 76, height: 48)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(wallpaper == key ? Color.orange : Color.white.opacity(0.18), lineWidth: wallpaper == key ? 2.5 : 1)
                    )
                Text(label)
                    .font(.system(size: 11, weight: wallpaper == key ? .semibold : .regular))
                    .foregroundColor(wallpaper == key ? .primary : .secondary)
            }
        }
        .buttonStyle(.plain)
    }

    private func storageRow(label: String, value: String, fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label)
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Spacer()
                Text(value)
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.white.opacity(0.10))
                        .frame(height: 6)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Color.orange.gradient)
                        .frame(width: max(6, geo.size.width * CGFloat(min(max(fraction, 0), 1))), height: 6)
                }
            }
            .frame(height: 6)
        }
        .padding(.vertical, 6)
    }

    private func probeLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.secondary)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .font(.system(size: 12, design: .monospaced))
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
        }
    }

    private func quickButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12, weight: .medium))
        }
        .buttonStyle(.bordered)
        .controlSize(.regular)
    }
}
