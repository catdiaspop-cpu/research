import SwiftUI

struct ContentView: View {
    @EnvironmentObject var windowManager: WindowManager
    @EnvironmentObject var downloadManager: AlpineDownloadManager

    @AppStorage("wallpaper") private var wallpaper: String = "depth"
    @AppStorage("showDock") private var showDock: Bool = true
    @AppStorage("openTerminalOnLaunch") private var openTerminalOnLaunch: Bool = false
    @AppStorage("virtualCursor") private var virtualCursor: Bool = true
    @AppStorage("floatingButtons") private var floatingButtons: Bool = true

    @State private var didInitialOpen: Bool = false

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                wallpaperView
                    .frame(width: size.width, height: size.height)

                desktopIconsLayer(size: size)

                windowsLayer(size: size)

                if floatingButtons {
                    floatingButtonsLayer(size: size)
                }

                if virtualCursor {
                    VirtualCursorView(containerSize: size)
                }

                VStack(spacing: 0) {
                    MenuBarView()
                    Spacer()
                    if showDock {
                        HStack {
                            Spacer()
                            DockView()
                            Spacer()
                        }
                        .padding(.bottom, 10)
                    }
                }
                .frame(width: size.width, height: size.height)
                .zIndex(100)
            }
            .ignoresSafeArea()
            .onAppear {
                windowManager.setViewport(size)
                if !didInitialOpen {
                    didInitialOpen = true
                    windowManager.openWindow(type: .alpine)
                    if openTerminalOnLaunch {
                        windowManager.openWindow(type: .terminal)
                    }
                }
                downloadManager.updateSizes()
            }
            .onChange(of: size) { _, newSize in
                windowManager.setViewport(newSize)
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Слои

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
        default:
            LinearGradient(colors: [Color(red: 0.05, green: 0.12, blue: 0.35),
                                     Color(red: 0.20, green: 0.10, blue: 0.45),
                                     Color(red: 0.02, green: 0.03, blue: 0.10)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private func desktopIconsLayer(size: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            DesktopIcon(type: .alpine, subtitle: downloadManager.statusText)
            DesktopIcon(type: .terminal, subtitle: "Shell")
            DesktopIcon(type: .files, subtitle: "RootFS")
            DesktopIcon(type: .settings, subtitle: "Настройки")
            Spacer()
        }
        .padding(.leading, 8)
        .padding(.top, DesktopLayout.menuBarHeight + 10)
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .zIndex(1)
    }

    private func windowsLayer(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(windowManager.windows) { window in
                if !window.isMinimized {
                    WindowContainerView(window: window, viewport: size)
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .zIndex(10)
    }

    private func floatingButtonsLayer(size: CGSize) -> some View {
        VStack(spacing: 10) {
            floatingButton(icon: "terminal", tint: .black) { windowManager.openWindow(type: .terminal) }
            floatingButton(icon: "folder", tint: .blue) { windowManager.openWindow(type: .files) }
            floatingButton(icon: "cpu.fill", tint: .orange) { windowManager.openWindow(type: .alpine) }
        }
        .padding(.trailing, 10)
        .padding(.top, DesktopLayout.menuBarHeight + 14)
        .frame(width: size.width, height: size.height, alignment: .topTrailing)
        .zIndex(1500)
    }

    private func floatingButton(icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(tint.gradient)
                    .frame(width: 42, height: 42)
                    .shadow(color: .black.opacity(0.35), radius: 7, x: 0, y: 3)
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
            }
        }
        .buttonStyle(.plain)
    }
}

/// Виртуальный курсор. Состояние драга живёт в этом подвью — обновление
/// кадра не пересобирает весь ContentView, поэтому курсор едет плавно.
struct VirtualCursorView: View {
    let containerSize: CGSize

    @AppStorage("cursorSensitivity") private var cursorSensitivity: Double = 1.0
    @State private var origin: CGPoint? = nil
    @State private var dragTranslation: CGSize = .zero
    @State private var isDragging: Bool = false

    private var sensitivity: CGFloat {
        CGFloat(min(max(cursorSensitivity, 0.3), 3.0))
    }

    private func defaultOrigin(in size: CGSize) -> CGPoint {
        CGPoint(x: size.width * 0.68, y: size.height * 0.42)
    }

    private func clamped(_ point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 8), max(16, containerSize.width - 40)),
            y: min(max(point.y, DesktopLayout.menuBarHeight + 6),
                   max(DesktopLayout.menuBarHeight + 12, containerSize.height - DesktopLayout.taskBarHeight - 36))
        )
    }

    private var currentPosition: CGPoint {
        let base = origin ?? defaultOrigin(in: containerSize)
        return clamped(CGPoint(
            x: base.x + dragTranslation.width * sensitivity,
            y: base.y + dragTranslation.height * sensitivity
        ))
    }

    var body: some View {
        let position = currentPosition
        Image(systemName: "cursorarrow")
            .font(.system(size: 26))
            .foregroundColor(.white)
            .shadow(color: .black.opacity(0.55), radius: 3, x: 1, y: 2)
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if !isDragging {
                            origin = origin ?? defaultOrigin(in: containerSize)
                            isDragging = true
                        }
                        dragTranslation = value.translation
                    }
                    .onEnded { _ in
                        if let origin = origin {
                            self.origin = clamped(CGPoint(
                                x: origin.x + dragTranslation.width * sensitivity,
                                y: origin.y + dragTranslation.height * sensitivity
                            ))
                        }
                        dragTranslation = .zero
                        isDragging = false
                    }
            )
            .position(x: position.x + 14, y: position.y + 14)
            .zIndex(1600)
    }
}

struct DesktopIcon: View {
    let type: WindowType
    var subtitle: String? = nil
    @EnvironmentObject var windowManager: WindowManager
    @AppStorage("dockIconSize") private var dockIconSize: Double = 48

    private var tileSize: CGFloat { CGFloat(min(max(dockIconSize, 36), 60)) }

    var body: some View {
        Button(action: { windowManager.openWindow(type: type) }) {
            VStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: tileSize * 0.24)
                        .fill(type.tint.gradient)
                        .frame(width: tileSize, height: tileSize)
                        .shadow(color: .black.opacity(0.35), radius: 5, x: 0, y: 2)
                    Image(systemName: type.icon)
                        .font(.system(size: tileSize * 0.43, weight: .semibold))
                        .foregroundColor(.white)
                }
                Text(type.title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.white)
                    .shadow(color: .black.opacity(0.65), radius: 3, x: 0, y: 1)
                    .lineLimit(1)
                if let subtitle = subtitle {
                    Text(subtitle)
                        .font(.system(size: 8))
                        .foregroundColor(.white.opacity(0.85))
                        .shadow(color: .black.opacity(0.65), radius: 3, x: 0, y: 1)
                        .lineLimit(1)
                }
            }
            .frame(width: 62)
        }
        .buttonStyle(.plain)
    }
}
