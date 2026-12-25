import SwiftUI

/// Рабочий стол: обои, иконки, окна, Dock, виртуальный курсор.
/// Курсор управляется свайпом пальца по экрану (трэкпад) — захватывать саму стрелку
/// не нужно. Режимы и плавающие кнопки ЛКМ/ПКМ настраиваются в Settings → «Ввод и оверлей».
struct ContentView: View {
    @EnvironmentObject var windowManager: WindowManager
    @EnvironmentObject var downloadManager: AlpineDownloadManager

    @AppStorage("wallpaper") private var wallpaper: String = "depth"
    @AppStorage("showDock") private var showDock: Bool = true
    @AppStorage("openTerminalOnLaunch") private var openTerminalOnLaunch: Bool = false
    @AppStorage("floatingButtons") private var floatingButtons: Bool = false

    /// off | trackpad | trackpadFull | direct
    @AppStorage("cursorMode") private var cursorMode: String = "trackpad"
    @AppStorage("cursorSensitivity") private var cursorSensitivity: Double = 1.0
    @AppStorage("showLeftClick") private var showLeftClick: Bool = true
    @AppStorage("showRightClick") private var showRightClick: Bool = true
    @AppStorage("clickBtnSize") private var clickBtnSize: Double = 56
    @AppStorage("clickBtnOpacity") private var clickBtnOpacity: Double = 0.85
    @AppStorage("leftBtnX") private var leftBtnX: Double = -1
    @AppStorage("leftBtnY") private var leftBtnY: Double = -1
    @AppStorage("rightBtnX") private var rightBtnX: Double = -1
    @AppStorage("rightBtnY") private var rightBtnY: Double = -1

    @State private var didInitialOpen: Bool = false
    @State private var viewportSize: CGSize = .zero
    @State private var cursorPos: CGPoint? = nil
    @State private var lastTrackpadTranslation: CGSize = .zero
    @State private var clickFrames: [String: CGRect] = [:]
    @State private var rippleID: Int = 0
    @State private var ripplePoint: CGPoint = .zero
    @State private var rippleSecondary: Bool = false
    @State private var leftDragOffset: CGSize = .zero
    @State private var rightDragOffset: CGSize = .zero

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            ZStack(alignment: .topLeading) {
                wallpaperView
                    .frame(width: size.width, height: size.height)

                desktopArea(size: size)

                windowsLayer(size: size)

                if cursorMode == "trackpadFull" {
                    fullTrackpadLayer(size: size)
                }

                if floatingButtons {
                    floatingButtonsLayer(size: size)
                }

                clickButtonsLayer(size: size)

                if rippleID > 0 {
                    ClickRippleView(secondary: rippleSecondary)
                        .id(rippleID)
                        .offset(x: ripplePoint.x - 14, y: ripplePoint.y - 14)
                        .zIndex(1550)
                        .allowsHitTesting(false)
                }

                if cursorMode != "off" {
                    cursorView(size: size)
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
            .coordinateSpace(name: "desktop")
            .onPreferenceChange(ClickFramePreferenceKey.self) { frames in
                clickFrames = frames
            }
            .ignoresSafeArea()
            .onAppear {
                viewportSize = size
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
                viewportSize = newSize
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

    /// Рабочий стол: под иконками — невидимый сенсорный слой. Свайп по пустому столу
    /// двигает курсор, тап по столу — клик туда, где палец. Иконки остаются поверх.
    private func desktopArea(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            if cursorMode == "trackpad" || cursorMode == "direct" {
                Color.clear
                    .frame(width: size.width, height: size.height)
                    .contentShape(Rectangle())
                    .simultaneousGesture(surfaceDragGesture(size: size))
                    .onTapGesture { location in
                        handleSurfaceTap(at: location, size: size)
                    }
            }
            desktopIconsLayer(size: size)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .zIndex(1)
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
    }

    private func windowsLayer(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(windowManager.windows) { window in
                if !window.isMinimized {
                    WindowContainerView(window: window, viewport: size)
                        .zIndex(window.zIndex)
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .zIndex(10)
    }

    /// Полноэкранный трэкпад поверх окон (как в Pojav): касания не доходят до окон,
    /// клики — только через курсор и кнопки ЛКМ/ПКМ.
    private func fullTrackpadLayer(size: CGSize) -> some View {
        Color.clear
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .named("desktop"))
                    .onChanged { value in
                        moveCursorRelatively(by: value.translation, size: size)
                    }
                    .onEnded { _ in
                        lastTrackpadTranslation = .zero
                    }
            )
            .onTapGesture {
                performClick(at: cursorPos ?? defaultCursorPos(in: size), secondary: false)
            }
            .zIndex(400)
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

    // MARK: - Курсор: движение от свайпа, без захвата стрелки

    private func surfaceDragGesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("desktop"))
            .onChanged { value in
                if cursorMode == "direct" {
                    cursorPos = clampedCursor(value.location, in: size)
                } else {
                    moveCursorRelatively(by: value.translation, size: size)
                }
            }
            .onEnded { value in
                lastTrackpadTranslation = .zero
                if cursorMode == "direct" {
                    cursorPos = clampedCursor(value.location, in: size)
                    let moved = hypot(value.translation.width, value.translation.height)
                    if moved < 14 {
                        performClick(at: cursorPos ?? value.location, secondary: false)
                    }
                }
            }
    }

    private func moveCursorRelatively(by translation: CGSize, size: CGSize) {
        let sensitivity = CGFloat(min(max(cursorSensitivity, 0.3), 3.0))
        let base = cursorPos ?? defaultCursorPos(in: size)
        let delta = CGSize(width: translation.width - lastTrackpadTranslation.width,
                           height: translation.height - lastTrackpadTranslation.height)
        lastTrackpadTranslation = translation
        cursorPos = clampedCursor(
            CGPoint(x: base.x + delta.width * sensitivity,
                    y: base.y + delta.height * sensitivity),
            in: size
        )
    }

    private func handleSurfaceTap(at location: CGPoint, size: CGSize) {
        let point = clampedCursor(location, in: size)
        cursorPos = point
        performClick(at: point, secondary: false)
    }

    private func defaultCursorPos(in size: CGSize) -> CGPoint {
        CGPoint(x: size.width * 0.68, y: size.height * 0.42)
    }

    private func clampedCursor(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(
            x: min(max(point.x, 4), max(12, size.width - 28)),
            y: min(max(point.y, DesktopLayout.menuBarHeight + 2),
                   max(DesktopLayout.menuBarHeight + 10, size.height - DesktopLayout.taskBarHeight - 30))
        )
    }

    private func cursorView(size: CGSize) -> some View {
        let pos = cursorPos ?? defaultCursorPos(in: size)
        return Image(systemName: "cursorarrow")
            .font(.system(size: 24))
            .foregroundColor(.white)
            .shadow(color: .black.opacity(0.6), radius: 3, x: 1, y: 2)
            .frame(width: 30, height: 30, alignment: .topLeading)
            .offset(x: pos.x - 3, y: pos.y - 3)
            .allowsHitTesting(false)
            .zIndex(1600)
    }

    // MARK: - Клики курсором (hit-test по зарегистрированным кадрам)

    private func performClick(at point: CGPoint, secondary: Bool) {
        rippleID += 1
        ripplePoint = point
        rippleSecondary = secondary

        // Сначала зарегистрированные элементы: кнопки окон, Dock, иконки стола.
        // При вложенности берём самый маленький кадр.
        let hits = clickFrames
            .filter { $0.value.contains(point) }
            .sorted { $0.value.width * $0.value.height < $1.value.width * $1.value.height }
        if let first = hits.first {
            activateClick(id: first.key, secondary: secondary)
            return
        }

        // Иначе — фокус окна под курсором (верхнее по zIndex).
        let size = viewportSize
        guard size.width > 0 else { return }
        for window in windowManager.windows.filter({ !$0.isMinimized }).sorted(by: { $0.zIndex > $1.zIndex }) {
            if windowScreenRect(window, size: size).contains(point) {
                windowManager.focusWindow(id: window.id)
                return
            }
        }
    }

    private func windowScreenRect(_ window: WindowModel, size: CGSize) -> CGRect {
        if window.isMaximized {
            return CGRect(x: 0, y: DesktopLayout.menuBarHeight, width: size.width,
                          height: DesktopLayout.usableHeight(screenHeight: size.height))
        }
        return CGRect(origin: window.position, size: window.size)
    }

    private func activateClick(id: String, secondary: Bool) {
        let parts = id.split(separator: ":").map(String.init)
        guard parts.count >= 2 else { return }
        switch parts[0] {
        case "dock", "desk":
            if let type = WindowType(rawValue: parts[1]) {
                windowManager.openWindow(type: type)
            }
        case "win" where parts.count >= 3:
            guard let uuid = UUID(uuidString: parts[1]) else { return }
            if secondary {
                windowManager.focusWindow(id: uuid)
                return
            }
            switch parts[2] {
            case "close":
                windowManager.closeWindow(id: uuid)
            case "max":
                windowManager.toggleMaximize(id: uuid)
            case "min":
                windowManager.minimizeWindow(id: uuid)
            default:
                break
            }
        default:
            break
        }
    }

    // MARK: - Плавающие кнопки ЛКМ / ПКМ (настраиваемые, перетаскиваемые)

    private func clickButtonsLayer(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            if cursorMode != "off" && showLeftClick {
                clickButton(title: "ЛКМ", secondary: false, size: size)
            }
            if cursorMode != "off" && showRightClick {
                clickButton(title: "ПКМ", secondary: true, size: size)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .zIndex(1500)
    }

    private func clickButton(title: String, secondary: Bool, size: CGSize) -> some View {
        let btnSize = CGFloat(min(max(clickBtnSize, 40), 84))
        let btnHeight = btnSize * 0.72
        let storedX = CGFloat(secondary ? rightBtnX : leftBtnX)
        let storedY = CGFloat(secondary ? rightBtnY : leftBtnY)
        let dragOffset = secondary ? rightDragOffset : leftDragOffset
        let baseX = storedX >= 0 ? storedX : size.width - btnSize - 18
        let baseY = storedY >= 0 ? storedY : size.height - btnHeight - (secondary ? 66 : 122)
        let posX = min(max(baseX + dragOffset.width, 0), max(0, size.width - btnSize))
        let posY = min(max(baseY + dragOffset.height, DesktopLayout.menuBarHeight),
                       max(DesktopLayout.menuBarHeight, size.height - btnHeight))

        return Button(action: {
            performClick(at: cursorPos ?? defaultCursorPos(in: size), secondary: secondary)
        }) {
            Text(title)
                .font(.system(size: btnSize * 0.32, weight: .bold))
                .foregroundColor(.white)
                .frame(width: btnSize, height: btnHeight)
                .background(Color.black.opacity(0.18 + 0.45 * clickBtnOpacity))
                .overlay(
                    RoundedRectangle(cornerRadius: btnHeight * 0.5)
                        .stroke(Color.white.opacity(0.15 + 0.35 * clickBtnOpacity), lineWidth: 1.5)
                )
                .cornerRadius(btnHeight * 0.5)
                .shadow(color: .black.opacity(0.35), radius: 6, x: 0, y: 3)
        }
        .buttonStyle(.plain)
        .offset(x: posX, y: posY)
        .gesture(
            DragGesture(minimumDistance: 10)
                .onChanged { value in
                    if secondary {
                        rightDragOffset = value.translation
                    } else {
                        leftDragOffset = value.translation
                    }
                }
                .onEnded { value in
                    let newX = min(max(baseX + value.translation.width, 0), max(0, size.width - btnSize))
                    let newY = min(max(baseY + value.translation.height, DesktopLayout.menuBarHeight),
                                   max(DesktopLayout.menuBarHeight, size.height - btnHeight))
                    if secondary {
                        rightBtnX = Double(newX)
                        rightBtnY = Double(newY)
                        rightDragOffset = .zero
                    } else {
                        leftBtnX = Double(newX)
                        leftBtnY = Double(newY)
                        leftDragOffset = .zero
                    }
                }
        )
    }
}

/// Волна в точке курсорного клика (зелёная — ЛКМ, оранжевая — ПКМ).
private struct ClickRippleView: View {
    let secondary: Bool
    @State private var scale: CGFloat = 0.35
    @State private var opacity: Double = 0.95

    var body: some View {
        Circle()
            .stroke(secondary ? Color.orange : Color.green, lineWidth: 2.5)
            .frame(width: 28, height: 28)
            .scaleEffect(scale)
            .opacity(opacity)
            .onAppear {
                withAnimation(.easeOut(duration: 0.38)) {
                    scale = 1.7
                    opacity = 0
                }
            }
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
                .clickFrame(id: "desk:\(type.rawValue)")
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
