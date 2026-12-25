import SwiftUI

/// Плавающий Dock снизу по центру — как в исходном интерфейсе этапа 1.
struct DockView: View {
    @EnvironmentObject var windowManager: WindowManager
    @AppStorage("useTransparency") private var useTransparency: Bool = true
    @AppStorage("batterySaver") private var batterySaver: Bool = false

    private var solidPanels: Bool { !useTransparency || batterySaver }

    var body: some View {
        HStack(spacing: 18) {
            ForEach(WindowType.allCases, id: \.self) { type in
                DockIcon(type: type)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(solidPanels ? Color(red: 0.13, green: 0.13, blue: 0.16) : Color.clear)
        .backgroundIfMaterial(solid: solidPanels)
        .cornerRadius(20)
        .shadow(color: .black.opacity(0.3), radius: 20, x: 0, y: 8)
        .overlay(
            RoundedRectangle(cornerRadius: 20)
                .stroke(Color.white.opacity(0.25), lineWidth: 0.5)
        )
    }
}

private struct DockIcon: View {
    let type: WindowType
    @EnvironmentObject var windowManager: WindowManager
    @AppStorage("dockIconSize") private var dockIconSize: Double = 48

    private var iconSize: CGFloat { CGFloat(min(max(dockIconSize, 36), 60)) }

    private var isOpen: Bool {
        windowManager.windows.contains { $0.type == type }
    }

    private var isFocused: Bool {
        windowManager.isWindowFocused(type: type)
    }

    var body: some View {
        VStack(spacing: 4) {
            Button(action: { windowManager.openWindow(type: type) }) {
                ZStack {
                    RoundedRectangle(cornerRadius: iconSize * 0.25)
                        .fill(type.tint.gradient)
                        .frame(width: iconSize, height: iconSize)
                        .clickFrame(id: "dock:\(type.rawValue)")
                        .shadow(color: type.tint.opacity(0.4), radius: 8, x: 0, y: 4)
                    Image(systemName: type.icon)
                        .font(.system(size: iconSize * 0.46, weight: .semibold))
                        .foregroundColor(.white)
                }
            }
            .buttonStyle(.plain)
            Circle()
                .fill(isOpen ? (isFocused ? Color.white : Color.white.opacity(0.55)) : Color.clear)
                .frame(width: 4, height: 4)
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
