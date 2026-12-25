import SwiftUI

struct ContentView: View {
    @EnvironmentObject var windowManager: WindowManager
    @EnvironmentObject var downloadManager: AlpineDownloadManager

    @AppStorage("wallpaper") private var wallpaper: String = "depth"
    @AppStorage("showDock") private var showDock: Bool = true
    @AppStorage("uiScale") private var uiScale: Double = 1.0
    @AppStorage("openTerminalOnLaunch") private var openTerminalOnLaunch: Bool = false

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                wallpaperView

                // Desktop icons (top-left, like macOS Finder desktop)
                VStack(alignment: .leading, spacing: 14) {
                    DesktopIcon(type: .alpine, subtitle: downloadManager.statusText)
                    DesktopIcon(type: .terminal, subtitle: "Shell")
                    DesktopIcon(type: .files, subtitle: "RootFS")
                    DesktopIcon(type: .settings, subtitle: "Настройки")
                }
                .padding(.leading, 14)
                .padding(.top, 54)

                // Windows layer
                ZStack(alignment: .topLeading) {
                    ForEach(windowManager.windows) { window in
                        if !window.isMinimized {
                            WindowContainerView(window: window)
                        }
                    }
                }
                .scaleEffect(CGFloat(min(max(uiScale, 0.85), 1.05)), anchor: .center)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)

                VStack(spacing: 0) {
                    MenuBarView()
                    Spacer()
                    if showDock {
                        DockView()
                            .padding(.bottom, 12)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
            }
            .ignoresSafeArea(.container, edges: .bottom)
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if windowManager.windows.isEmpty {
                windowManager.openWindow(type: .alpine)
                if openTerminalOnLaunch {
                    windowManager.openWindow(type: .terminal)
                }
            }
            downloadManager.updateSizes()
        }
    }

    @ViewBuilder
    private var wallpaperView: some View {
        switch wallpaper {
        case "sunset":
            LinearGradient(colors: [Color(red: 0.98, green: 0.45, blue: 0.28),
                                      Color(red: 0.55, green: 0.25, blue: 0.65),
                                      Color(red: 0.10, green: 0.08, blue: 0.30)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        case "ocean":
            LinearGradient(colors: [Color(red: 0.02, green: 0.35, blue: 0.55),
                                     Color(red: 0.02, green: 0.55, blue: 0.65),
                                     Color(red: 0.05, green: 0.15, blue: 0.40)],
                           startPoint: .top, endPoint: .bottom)
        case "graphite":
            LinearGradient(colors: [Color(red: 0.16, green: 0.16, blue: 0.18),
                                     Color(red: 0.07, green: 0.07, blue: 0.09)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        default: // depth — тёмная «глубина» в стиле macOS
            LinearGradient(colors: [Color(red: 0.05, green: 0.12, blue: 0.35),
                                     Color(red: 0.20, green: 0.10, blue: 0.45),
                                     Color(red: 0.02, green: 0.03, blue: 0.10)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }
}

struct DesktopIcon: View {
    let type: WindowType
    var subtitle: String? = nil
    @EnvironmentObject var windowManager: WindowManager

    var body: some View {
        Button(action: { windowManager.openWindow(type: type) }) {
            VStack(spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: 11)
                        .fill(iconColor.gradient)
                        .frame(width: 44, height: 44)
                        .shadow(color: .black.opacity(0.35), radius: 6, x: 0, y: 3)
                    Image(systemName: type.icon)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundColor(.white)
                }
                Text(type.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.6), radius: 3, x: 0, y: 1)
                    .lineLimit(1)
                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(.system(size: 9))
                        .foregroundColor(.white.opacity(0.85))
                        .shadow(color: .black.opacity(0.6), radius: 3, x: 0, y: 1)
                        .lineLimit(1)
                }
            }
            .frame(width: 64)
        }
        .buttonStyle(.plain)
    }

    private var iconColor: Color {
        switch type {
        case .terminal: return .black
        case .files: return .blue
        case .alpine: return .orange
        case .settings: return .gray
        }
    }
}
