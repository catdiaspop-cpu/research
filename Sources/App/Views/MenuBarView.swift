import SwiftUI

struct MenuBarView: View {
    @EnvironmentObject var windowManager: WindowManager
    @State private var showingMenu: String? = nil

    var body: some View {
        HStack(spacing: 16) {
            // App name
            HStack(spacing: 6) {
                Image(systemName: "cpu.fill")
                    .font(.system(size: 14, weight: .semibold))
                Text("LinuxARM")
                    .font(.system(size: 13, weight: .bold))
            }
            .padding(.horizontal, 8)

            // Menus - macOS style but touch friendly
            HStack(spacing: 4) {
                MenuButton(title: "File", isActive: showingMenu == "File") {
                    showingMenu = showingMenu == "File" ? nil : "File"
                }
                MenuButton(title: "View", isActive: showingMenu == "View") {
                    showingMenu = showingMenu == "View" ? nil : "View"
                }
                MenuButton(title: "Window", isActive: showingMenu == "Window") {
                    showingMenu = showingMenu == "Window" ? nil : "Window"
                }
                MenuButton(title: "Help", isActive: showingMenu == "Help") {
                    showingMenu = showingMenu == "Help" ? nil : "Help"
                }
            }

            Spacer()

            // Right side
            HStack(spacing: 12) {
                Image(systemName: "wifi")
                    .font(.system(size: 12))
                Image(systemName: "battery.100")
                    .font(.system(size: 12))
                Text(currentTime())
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                Button(action: { windowManager.openWindow(type: .settings) }) {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .overlay(
            Rectangle()
                .frame(height: 0.5)
                .foregroundColor(Color.white.opacity(0.2)),
            alignment: .bottom
        )
        .overlay(alignment: .topLeading) {
            if let menu = showingMenu {
                MenuDropdownView(menu: menu, onClose: { showingMenu = nil })
                    .offset(x: menuOffset(for: menu), y: 36)
            }
        }
    }

    private func menuOffset(for menu: String) -> CGFloat {
        switch menu {
        case "File": return 90
        case "View": return 140
        case "Window": return 200
        case "Help": return 270
        default: return 90
        }
    }

    private func currentTime() -> String {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f.string(from: Date())
    }
}

struct MenuButton: View {
    let title: String
    let isActive: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: isActive ? .semibold : .regular))
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(isActive ? Color.white.opacity(0.25) : Color.clear)
                .cornerRadius(6)
        }
        .buttonStyle(.plain)
    }
}

struct MenuDropdownView: View {
    let menu: String
    let onClose: () -> Void
    @EnvironmentObject var windowManager: WindowManager

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items, id: \.title) { item in
                Button(action: {
                    item.action()
                    onClose()
                }) {
                    HStack {
                        if let icon = item.icon {
                            Image(systemName: icon)
                                .font(.system(size: 12))
                                .frame(width: 18)
                        }
                        Text(item.title)
                            .font(.system(size: 13))
                        Spacer()
                        if let shortcut = item.shortcut {
                            Text(shortcut)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Divider().padding(.horizontal, 8)
            }
        }
        .frame(width: 220)
        .background(.ultraThinMaterial)
        .cornerRadius(10)
        .shadow(color: .black.opacity(0.25), radius: 20, x: 0, y: 8)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(Color.white.opacity(0.2), lineWidth: 0.5)
        )
    }

    struct Item {
        let title: String
        let icon: String?
        let shortcut: String?
        let action: () -> Void
    }

    var items: [Item] {
        switch menu {
        case "File":
            return [
                Item(title: "New Terminal", icon: "terminal", shortcut: "⌘T") { windowManager.openWindow(type: .terminal) },
                Item(title: "Open Files", icon: "folder", shortcut: "⌘O") { windowManager.openWindow(type: .files) },
                Item(title: "Alpine Manager", icon: "cpu.fill", shortcut: nil) { windowManager.openWindow(type: .alpine) },
            ]
        case "View":
            return [
                Item(title: "Settings", icon: "gearshape", shortcut: "⌘,") { windowManager.openWindow(type: .settings) },
                Item(title: "Toggle Dock", icon: "dock.rectangle", shortcut: nil) {},
            ]
        case "Window":
            return [
                Item(title: "Minimize", icon: "minus", shortcut: "⌘M") {},
                Item(title: "Zoom", icon: "arrow.up.left.and.arrow.down.right", shortcut: nil) {},
            ]
        case "Help":
            return [
                Item(title: "About LinuxARM", icon: "info.circle", shortcut: nil) { windowManager.openWindow(type: .settings) },
            ]
        default:
            return []
        }
    }
}
