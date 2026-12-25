import SwiftUI

/// Панель задач в стиле Windows: кнопка «Пуск», приложения, трей справа.
struct TaskbarView: View {
    @EnvironmentObject var windowManager: WindowManager
    @AppStorage("useTransparency") private var useTransparency: Bool = true
    @AppStorage("batterySaver") private var batterySaver: Bool = false

    @State private var showStartMenu: Bool = false

    private var solidPanels: Bool { !useTransparency || batterySaver }

    var body: some View {
        HStack(spacing: 6) {
            startButton

            Divider()
                .frame(height: 26)
                .background(Color.white.opacity(0.15))

            HStack(spacing: 4) {
                ForEach(WindowType.allCases, id: \.self) { type in
                    taskButton(for: type)
                }
            }

            Spacer()

            tray
        }
        .padding(.horizontal, 8)
        .frame(height: DesktopLayout.taskBarHeight)
        .background(panelBackground)
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color.white.opacity(0.14)),
            alignment: .top
        )
    }

    @ViewBuilder
    private var panelBackground: some View {
        if solidPanels {
            Color(red: 0.10, green: 0.10, blue: 0.12)
        } else {
            Rectangle().fill(.ultraThinMaterial)
        }
    }

    // MARK: - Пуск

    private var startButton: some View {
        Button(action: { withAnimation(.easeOut(duration: 0.15)) { showStartMenu.toggle() } }) {
            ZStack {
                RoundedRectangle(cornerRadius: 7)
                    .fill(showStartMenu ? Color.white.opacity(0.20) : Color.white.opacity(0.08))
                    .frame(width: 38, height: 38)
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(Color(red: 0.25, green: 0.65, blue: 1.0))
            }
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomLeading) {
            if showStartMenu {
                startMenu
                    .offset(x: 0, y: -(DesktopLayout.taskBarHeight + 8))
            }
        }
    }

    private var startMenu: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Пуск")
                .font(.system(size: 13, weight: .bold))
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)
            ForEach(WindowType.allCases, id: \.self) { type in
                Button(action: {
                    windowManager.openWindow(type: type)
                    showStartMenu = false
                }) {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 6)
                                .fill(type.tint.gradient)
                                .frame(width: 28, height: 28)
                            Image(systemName: type.icon)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(.white)
                        }
                        Text(type.title)
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        if windowManager.isWindowOpen(type: type) {
                            Text("открыто")
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Divider().background(Color.white.opacity(0.10)).padding(.vertical, 6)
            Text("LinuxARM • этап 2: ядро Linux")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
        }
        .frame(width: 250)
        .background(solidPanels ? Color(red: 0.13, green: 0.13, blue: 0.16) : Color.clear)
        .backgroundIfMaterial(solid: solidPanels)
        .cornerRadius(12)
        .shadow(color: .black.opacity(0.4), radius: 24, x: 0, y: 10)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.16), lineWidth: 1))
    }

    // MARK: - Приложения на панели

    private func taskButton(for type: WindowType) -> some View {
        let isOpen = windowManager.isWindowOpen(type: type)
        let isFocused = windowManager.isWindowFocused(type: type)
        return Button(action: {
            if isFocused {
                if let window = windowManager.windows.first(where: { $0.type == type }) {
                    windowManager.minimizeWindow(id: window.id)
                }
            } else {
                windowManager.openWindow(type: type)
            }
        }) {
            VStack(spacing: 2) {
                HStack(spacing: 7) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 6)
                            .fill(type.tint.gradient)
                            .frame(width: 26, height: 26)
                        Image(systemName: type.icon)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                    }
                    Text(shortTitle(for: type))
                        .font(.system(size: 12, weight: isFocused ? .semibold : .regular))
                        .foregroundColor(isOpen ? .primary : .secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(isFocused ? Color.white.opacity(0.16) : (isOpen ? Color.white.opacity(0.08) : Color.clear))
                .cornerRadius(6)
                RoundedRectangle(cornerRadius: 1)
                    .fill(isOpen ? Color(red: 0.25, green: 0.65, blue: 1.0) : Color.clear)
                    .frame(width: isFocused ? 22 : 10, height: 3)
            }
        }
        .buttonStyle(.plain)
    }

    private func shortTitle(for type: WindowType) -> String {
        switch type {
        case .alpine: return "Alpine"
        default: return type.title
        }
    }

    // MARK: - Трей

    private var tray: some View {
        HStack(spacing: 10) {
            Image(systemName: "wifi")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            Image(systemName: "battery.100")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            TimelineView(.periodic(from: Date(), by: 60)) { context in
                VStack(alignment: .trailing, spacing: 1) {
                    Text(Self.timeFormatter.string(from: context.date))
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                    Text(Self.dateFormatter.string(from: context.date))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(.trailing, 4)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "dd.MM.yyyy"
        return formatter
    }()
}

private extension View {
    @ViewBuilder
    func backgroundIfMaterial(solid: Bool) -> some View {
        if solid {
            self
        } else {
            self.background(Rectangle().fill(.ultraThinMaterial))
        }
    }
}
