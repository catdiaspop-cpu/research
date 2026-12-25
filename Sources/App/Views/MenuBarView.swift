import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var windowManager: WindowManager
    @EnvironmentObject var downloadManager: AlpineDownloadManager
    @AppStorage("useTransparency") private var useTransparency: Bool = true
    @AppStorage("batterySaver") private var batterySaver: Bool = false

    @State private var openMenu: String?

    private var solidPanels: Bool { !useTransparency || batterySaver }

    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "cpu.fill")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(.orange)
                Text("LinuxARM")
                    .font(.system(size: 12, weight: .bold))
            }
            .padding(.horizontal, 8)

            menuButton(title: "Файл", menu: "Файл")
            menuButton(title: "Вид", menu: "Вид")
            menuButton(title: "Окно", menu: "Окно")
            menuButton(title: "Справка", menu: "Справка")

            Spacer()

            HStack(spacing: 8) {
                statusChip
                Button(action: { windowManager.openWindow(type: .settings) }) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13))
                        .foregroundColor(.secondary)
                        .frame(width: 28, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: DesktopLayout.menuBarHeight)
        .background(panelBackground)
        .overlay(
            Rectangle()
                .frame(height: 1)
                .foregroundColor(Color.white.opacity(0.14)),
            alignment: .bottom
        )
        .zIndex(2000)
    }

    @ViewBuilder
    private var panelBackground: some View {
        if solidPanels {
            Color(red: 0.10, green: 0.10, blue: 0.12)
        } else {
            Rectangle().fill(.ultraThinMaterial)
        }
    }

    private var statusChip: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(statusColor)
                .frame(width: 7, height: 7)
            Text("Alpine: \(downloadManager.statusText)")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Color.white.opacity(0.07))
        .cornerRadius(12)
    }

    private var statusColor: Color {
        switch downloadManager.state {
        case .ready: return .green
        case .failed: return .red
        case .downloading, .extracting: return .orange
        default: return .gray
        }
    }

    private func menuButton(title: String, menu: String) -> some View {
        let isOpen = openMenu == menu
        return Button(action: { openMenu = isOpen ? nil : menu }) {
            Text(title)
                .font(.system(size: 12, weight: isOpen ? .semibold : .regular))
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(isOpen ? Color.white.opacity(0.16) : Color.clear)
                .cornerRadius(5)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topLeading) {
            if isOpen {
                dropdown(for: menu)
                    .offset(x: -2, y: DesktopLayout.menuBarHeight - 4)
            }
        }
    }

    @ViewBuilder
    private func dropdown(for menu: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(menuItems(for: menu), id: \.title) { item in
                Button(action: {
                    item.action()
                    openMenu = nil
                }) {
                    HStack(spacing: 8) {
                        if let icon = item.icon {
                            Image(systemName: icon)
                                .font(.system(size: 12))
                                .frame(width: 16)
                                .foregroundColor(.secondary)
                        }
                        Text(item.title)
                            .font(.system(size: 12))
                        Spacer(minLength: 12)
                        if let shortcut = item.shortcut {
                            Text(shortcut)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 212)
        .padding(.vertical, 5)
        .background(solidPanels ? Color(red: 0.14, green: 0.14, blue: 0.17) : Color.clear)
        .backgroundIfMaterial(solid: solidPanels)
        .cornerRadius(9)
        .shadow(color: .black.opacity(0.4), radius: 18, x: 0, y: 8)
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.white.opacity(0.16), lineWidth: 1))
        .zIndex(3000)
    }

    private struct MenuItem {
        let title: String
        let icon: String?
        let shortcut: String?
        let action: () -> Void
    }

    private func menuItems(for menu: String) -> [MenuItem] {
        switch menu {
        case "Файл":
            return [
                MenuItem(title: "Открыть терминал", icon: "terminal", shortcut: nil) { windowManager.openWindow(type: .terminal) },
                MenuItem(title: "Открыть файлы", icon: "folder", shortcut: nil) { windowManager.openWindow(type: .files) },
                MenuItem(title: "Менеджер Alpine", icon: "cpu.fill", shortcut: nil) { windowManager.openWindow(type: .alpine) },
            ]
        case "Вид":
            return [
                MenuItem(title: "Настройки", icon: "gearshape", shortcut: nil) { windowManager.openWindow(type: .settings) },
            ]
        case "Окно":
            return [
                MenuItem(title: "Свернуть активное окно", icon: "minus", shortcut: nil) {
                    if let focused = windowManager.focusedWindowID {
                        windowManager.minimizeWindow(id: focused)
                    }
                },
                MenuItem(title: "Развернуть / восстановить", icon: "square", shortcut: nil) {
                    if let focused = windowManager.focusedWindowID {
                        windowManager.toggleMaximize(id: focused)
                    }
                },
                MenuItem(title: "Закрыть активное окно", icon: "xmark", shortcut: nil) {
                    if let focused = windowManager.focusedWindowID {
                        windowManager.closeWindow(id: focused)
                    }
                },
            ]
        case "Справка":
            return [
                MenuItem(title: "О программе", icon: "info.circle", shortcut: nil) { windowManager.openWindow(type: .settings) },
            ]
        default:
            return []
        }
    }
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
