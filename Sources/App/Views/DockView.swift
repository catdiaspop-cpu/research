import SwiftUI

struct DockView: View {
    @EnvironmentObject var windowManager: WindowManager

    let apps: [(WindowType, String, Color)] = [
        (.terminal, "terminal", .black),
        (.files, "folder", .blue),
        (.alpine, "cpu.fill", .orange),
        (.settings, "gearshape", .gray),
    ]

    var body: some View {
        HStack(spacing: 18) {
            ForEach(apps, id: \.0) { type, icon, color in
                DockIcon(type: type, icon: icon, color: color)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial)
        .cornerRadius(20)
        .shadow(color: .black.opacity(0.3), radius: 20, x: 0, y: 8)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.white.opacity(0.25), lineWidth: 0.5)
        )
    }
}

struct DockIcon: View {
    let type: WindowType
    let icon: String
    let color: Color
    @EnvironmentObject var windowManager: WindowManager
    @AppStorage("dockIconSize") private var dockIconSize: Double = 48

    private var iconSize: CGFloat { CGFloat(min(max(dockIconSize, 36), 60)) }

    var isOpen: Bool {
        windowManager.windows.contains { $0.type == type && !$0.isMinimized }
    }

    var body: some View {
        VStack(spacing: 4) {
            Button(action: { windowManager.openWindow(type: type) }) {
                ZStack {
                    RoundedRectangle(cornerRadius: iconSize * 0.25)
                        .fill(color.gradient)
                        .frame(width: iconSize, height: iconSize)
                        .shadow(color: color.opacity(0.4), radius: 8, x: 0, y: 4)
                    Image(systemName: icon)
                        .font(.system(size: iconSize * 0.46, weight: .semibold))
                        .foregroundColor(.white)
                }
            }
            .buttonStyle(.plain)
            Circle()
                .fill(isOpen ? Color.white : Color.clear)
                .frame(width: 4, height: 4)
        }
    }
}
