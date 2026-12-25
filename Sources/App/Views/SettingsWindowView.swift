import SwiftUI

struct SettingsWindowView: View {
    @EnvironmentObject var manager: AlpineDownloadManager
    @EnvironmentObject var windowManager: WindowManager

    // Основные / интерфейс
    @AppStorage("wallpaper") private var wallpaper: String = "depth"
    @AppStorage("showDock") private var showDock: Bool = true
    @AppStorage("dockIconSize") private var dockIconSize: Double = 48
    @AppStorage("uiScale") private var uiScale: Double = 1.0
    @AppStorage("useTransparency") private var useTransparency: Bool = true
    @AppStorage("openTerminalOnLaunch") private var openTerminalOnLaunch: Bool = false

    // Ввод (заготовка под оверлей в стиле Pojav/Winlator)
    @AppStorage("virtualCursor") private var virtualCursor: Bool = true
    @AppStorage("floatingButtons") private var floatingButtons: Bool = true
    @AppStorage("keyboardMode") private var keyboardMode: String = "Обычная"
    @AppStorage("cursorSensitivity") private var cursorSensitivity: Double = 1.0

    // Производительность
    @AppStorage("jitEnabled") private var jitEnabled: Bool = true
    @AppStorage("aotCacheEnabled") private var aotCacheEnabled: Bool = true
    @AppStorage("targetFPS") private var targetFPS: String = "60"
    @AppStorage("batterySaver") private var batterySaver: Bool = false

    var totalUsedBytes: Int64 { manager.cacheSizeBytes + manager.rootfsSizeBytes }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
                sectionHeader("Основные")
                card {
                    toggleRow(icon: "terminal", title: "Открывать терминал при запуске", binding: $openTerminalOnLaunch)
                    divider
                    toggleRow(icon: "dock.rectangle", title: "Показывать Dock", binding: $showDock)
                    divider
                    toggleRow(icon: "sparkles", title: "Прозрачные панели", binding: $useTransparency)
                }

                sectionHeader("Внешний вид")
                card {
                    pickerRow(title: "Обои рабочего стола", selection: $wallpaper, options: [
                        ("depth", "Глубина"), ("sunset", "Закат"),
                        ("ocean", "Океан"), ("graphite", "Графит"),
                    ])
                    divider
                    sliderRow(title: "Размер иконок Dock", valueText: "\(Int(dockIconSize)) pt",
                              value: $dockIconSize, range: 36...60, step: 4)
                    divider
                    sliderRow(title: "Масштаб окон", valueText: String(format: "%.0f%%", uiScale * 100),
                              value: $uiScale, range: 0.9...1.1, step: 0.05)
                }

                sectionHeader("Alpine Linux")
                card {
                    HStack(spacing: 10) {
                        Image(systemName: "cpu.fill")
                            .foregroundColor(.orange)
                            .frame(width: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Версия")
                                .font(.system(size: 13, weight: .medium))
                            Text("Статус: \(manager.statusText)")
                                .font(.system(size: 11))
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
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .disabled(manager.state == .downloading)
                    }
                    .padding(.vertical, 6)

                    divider

                    HStack(spacing: 10) {
                        Image(systemName: "internaldrive")
                            .foregroundColor(.secondary)
                            .frame(width: 22)
                        Text("Занято на устройстве")
                            .font(.system(size: 13))
                        Spacer()
                        Text(AlpineDownloadManager.formatBytes(totalUsedBytes))
                            .font(.system(size: 13, weight: .medium))
                            .monospacedDigit()
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 6)

                    HStack(spacing: 10) {
                        Button { windowManager.openWindow(type: .alpine) } label: {
                            Label("Менеджер Alpine", systemImage: "cpu.fill")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .tint(.orange)

                        Button(role: .destructive) { manager.clearCache() } label: {
                            Label("Очистить кэш", systemImage: "trash")
                                .font(.system(size: 13, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .disabled(manager.state == .downloading || totalUsedBytes == 0)

                        Spacer()

                        Button { manager.updateSizes() } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(.top, 8)
                }

                sectionHeader("Управление и клавиатура")
                card {
                    toggleRow(icon: "cursorarrow", title: "Виртуальный курсор", binding: $virtualCursor)
                    divider
                    toggleRow(icon: "hand.tap", title: "Плавающие кнопки", binding: $floatingButtons)
                    divider
                    pickerRow(title: "Режим клавиатуры", selection: $keyboardMode, options: [
                        ("Обычная", "Обычная"), ("Игровая", "Игровая"), ("Полная", "Полная"),
                    ])
                    divider
                    sliderRow(title: "Чувствительность курсора", valueText: String(format: "%.1f×", cursorSensitivity),
                              value: $cursorSensitivity, range: 0.5...2.0, step: 0.25)
                }

                sectionHeader("Производительность")
                card {
                    toggleRow(icon: "bolt.fill", title: "JIT (если доступна)", binding: $jitEnabled)
                    divider
                    toggleRow(icon: "gearshape.2", title: "AOT-кэш трансляции", binding: $aotCacheEnabled)
                    divider
                    toggleRow(icon: "battery.25", title: "Экономия батареи", binding: $batterySaver)
                    divider
                    pickerRow(title: "Лимит FPS", selection: $targetFPS, options: [
                        ("30", "30 FPS"), ("60", "60 FPS"), ("120", "120 FPS"),
                    ])
                }

                sectionHeader("О программе")
                card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("LinuxARM")
                            .font(.system(size: 14, weight: .semibold))
                        Text("Near-native ARM64 Linux на iOS: трансляция только системных вызовов, без эмуляции CPU. Графика — собственный Metal-враппер (OpenGL ES), позже Wayland/X11.")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Этап 1: интерфейс рабочего стола, загрузка и кэш Alpine.")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
            .padding(16)
        }
        .onAppear { manager.updateSizes() }
    }

    // MARK: - Helpers

    private var divider: some View {
        Divider().background(Color.white.opacity(0.08)).padding(.leading, 32)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.secondary)
            .padding(.leading, 4)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.06))
            .cornerRadius(14)
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.10), lineWidth: 0.5))
    }

    private func toggleRow(icon: String, title: String, binding: Binding<Bool>) -> some View {
        Toggle(isOn: binding) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .frame(width: 22)
                Text(title)
                    .font(.system(size: 13))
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
}
