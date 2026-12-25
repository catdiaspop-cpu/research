import SwiftUI

/// Одно окно рабочего стола: заголовок (иконка + название слева, кнопки Windows-стиля
/// справа — иконки видны всегда, ховер-текста нет), перетаскивание за заголовок,
/// ресайз за любую кромку и угол. Жесты пишут только в локальное состояние,
/// менеджер обновляется один раз в onEnded — окно не дрожит, шапка не пропадает.
struct WindowContainerView: View {
    let window: WindowModel
    let viewport: CGSize

    @EnvironmentObject var windowManager: WindowManager
    @AppStorage("useTransparency") private var useTransparency: Bool = true
    @AppStorage("batterySaver") private var batterySaver: Bool = false

    @State private var dragOffset: CGSize = .zero
    @State private var dragStart: CGPoint = .zero
    @State private var isDragging: Bool = false

    @State private var resizeEdge: ResizeEdge = []
    @State private var resizeStartPos: CGPoint = .zero
    @State private var resizeStartSize: CGSize = .zero
    @State private var resizeTranslation: CGSize = .zero
    @State private var isResizing: Bool = false

    private struct ResizeEdge: OptionSet {
        let rawValue: Int
        static let left = ResizeEdge(rawValue: 1 << 0)
        static let right = ResizeEdge(rawValue: 1 << 1)
        static let top = ResizeEdge(rawValue: 1 << 2)
        static let bottom = ResizeEdge(rawValue: 1 << 3)
    }

    private var isFocused: Bool {
        windowManager.focusedWindowID == window.id
    }

    private var solidPanels: Bool { !useTransparency || batterySaver }
    private var busy: Bool { isDragging || isResizing }

    private var usableHeight: CGFloat {
        DesktopLayout.usableHeight(screenHeight: viewport.height)
    }

    /// Отображаемый кадр: модель, но во время жеста — с локальным сдвигом/размером.
    private var displayFrame: (pos: CGPoint, size: CGSize) {
        if window.isMaximized {
            return (CGPoint(x: 0, y: DesktopLayout.menuBarHeight),
                    CGSize(width: viewport.width, height: usableHeight))
        }
        var pos = window.position
        var size = window.size
        if isDragging {
            pos.x += dragOffset.width
            pos.y += dragOffset.height
        } else if isResizing {
            let frame = resizedFrame(edge: resizeEdge, translation: resizeTranslation)
            pos = frame.pos
            size = frame.size
        }
        return (pos, size)
    }

    private func resizedFrame(edge: ResizeEdge, translation: CGSize) -> (pos: CGPoint, size: CGSize) {
        var pos = resizeStartPos
        var size = resizeStartSize
        if edge.contains(.right) { size.width += translation.width }
        if edge.contains(.left) {
            pos.x += translation.width
            size.width -= translation.width
        }
        if edge.contains(.bottom) { size.height += translation.height }
        if edge.contains(.top) {
            pos.y += translation.height
            size.height -= translation.height
        }
        if size.width < 280 {
            let fix = 280 - size.width
            size.width = 280
            if edge.contains(.left) { pos.x -= fix }
        }
        if size.height < 200 {
            let fix = 200 - size.height
            size.height = 200
            if edge.contains(.top) { pos.y -= fix }
        }
        size.width = min(size.width, viewport.width)
        size.height = min(size.height, usableHeight)
        pos.x = min(max(pos.x, 0), max(0, viewport.width - size.width))
        pos.y = min(max(pos.y, DesktopLayout.menuBarHeight),
                    max(DesktopLayout.menuBarHeight, DesktopLayout.menuBarHeight + usableHeight - size.height))
        return (pos, size)
    }

    var body: some View {
        let frame = displayFrame
        VStack(spacing: 0) {
            titleBar
            Divider().background(Color.white.opacity(0.16))
            content
        }
        .frame(width: frame.size.width, height: frame.size.height)
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: window.isMaximized ? 0 : 10))
        .overlay(
            RoundedRectangle(cornerRadius: window.isMaximized ? 0 : 10)
                .stroke(isFocused ? Color.white.opacity(0.35) : Color.white.opacity(0.15), lineWidth: 1)
        )
        .shadow(color: .black.opacity(window.isMaximized || busy ? 0 : (isFocused ? 0.42 : 0.22)),
                radius: isFocused ? 22 : 10, x: 0, y: 8)
        .offset(x: frame.pos.x, y: frame.pos.y)
        .overlay(alignment: .topLeading) {
            if !window.isMaximized {
                resizeHandles(width: frame.size.width, height: frame.size.height)
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded { windowManager.focusWindow(id: window.id) }
        )
    }

    @ViewBuilder
    private var panelBackground: some View {
        // Во время драга/ресайза — сплошная подложка: пересчёт материал-блюра каждый кадр даёт дрожание.
        if solidPanels || busy {
            Color(red: 0.115, green: 0.115, blue: 0.135)
        } else {
            Rectangle().fill(.ultraThinMaterial)
        }
    }

    // MARK: - Заголовок: название слева, кнопки Windows справа (без светофоров)

    private var titleBar: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: window.type.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(isFocused ? .white : .white.opacity(0.75))
                Text(window.type.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(isFocused ? .white : .white.opacity(0.8))
                    .lineLimit(1)
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { windowManager.toggleMaximize(id: window.id) }

            WindowsTitleButton(symbol: "minus", size: 11, isClose: false,
                               clickID: "win:\(window.id.uuidString):min") {
                windowManager.minimizeWindow(id: window.id)
            }
            WindowsTitleButton(symbol: window.isMaximized ? "rectangle.on.rectangle" : "square",
                               size: 11, isClose: false,
                               clickID: "win:\(window.id.uuidString):max") {
                windowManager.toggleMaximize(id: window.id)
            }
            WindowsTitleButton(symbol: "xmark", size: 12, isClose: true,
                               clickID: "win:\(window.id.uuidString):close") {
                windowManager.closeWindow(id: window.id)
            }
        }
        .simultaneousGesture(titleBarDragGesture)
        .frame(height: 40)
        .background(isFocused ? Color.white.opacity(0.09) : Color.white.opacity(0.05))
    }

    /// Драг за всю шапку (simultaneous — кнопки продолжают получать тапы).
    /// Старт в зоне кнопок справа (3×46 pt) игнорируется: там клик, а не движение.
    private var titleBarDragGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                guard !window.isMaximized else { return }
                guard value.startLocation.x < displayFrame.size.width - 138 else { return }
                if !isDragging {
                    dragStart = window.position
                    isDragging = true
                    if windowManager.focusedWindowID != window.id {
                        windowManager.focusWindow(id: window.id)
                    }
                }
                dragOffset = value.translation
            }
            .onEnded { _ in
                guard isDragging else { return }
                windowManager.moveWindow(
                    id: window.id,
                    to: CGPoint(x: dragStart.x + dragOffset.width,
                                y: dragStart.y + dragOffset.height)
                )
                dragOffset = .zero
                isDragging = false
            }
    }

    // MARK: - Ресайз за кромки и углы

    private func resizeHandles(width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .frame(width: 16, height: max(0, height - 56))
                .offset(x: 0, y: 44)
                .contentShape(Rectangle())
                .gesture(resizeGesture(.left))
            Color.clear
                .frame(width: 16, height: max(0, height - 56))
                .offset(x: width - 16, y: 44)
                .contentShape(Rectangle())
                .gesture(resizeGesture(.right))
            Color.clear
                .frame(width: max(0, width - 60), height: 8)
                .offset(x: 30, y: 0)
                .contentShape(Rectangle())
                .gesture(resizeGesture(.top))
            Color.clear
                .frame(width: max(0, width - 44), height: 16)
                .offset(x: 22, y: height - 16)
                .contentShape(Rectangle())
                .gesture(resizeGesture(.bottom))

            cornerHandle(edge: [.left, .top], x: 0, y: 0, showGrip: false)
            cornerHandle(edge: [.right, .top], x: width - 24, y: 0, showGrip: false)
            cornerHandle(edge: [.left, .bottom], x: 0, y: height - 24, showGrip: false)
            cornerHandle(edge: [.right, .bottom], x: width - 24, y: height - 24, showGrip: true)
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    private func cornerHandle(edge: ResizeEdge, x: CGFloat, y: CGFloat, showGrip: Bool) -> some View {
        ZStack {
            Color.clear
            if showGrip {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.white.opacity(0.5))
                    .allowsHitTesting(false)
            }
        }
        .frame(width: 24, height: 24)
        .offset(x: x, y: y)
        .contentShape(Rectangle())
        .gesture(resizeGesture(edge))
    }

    private func resizeGesture(_ edge: ResizeEdge) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if !isResizing {
                    resizeEdge = edge
                    resizeStartPos = window.position
                    resizeStartSize = window.size
                    isResizing = true
                    resizeTranslation = .zero
                    if windowManager.focusedWindowID != window.id {
                        windowManager.focusWindow(id: window.id)
                    }
                }
                resizeTranslation = value.translation
            }
            .onEnded { _ in
                guard isResizing else { return }
                let frame = resizedFrame(edge: edge, translation: resizeTranslation)
                windowManager.moveWindow(id: window.id, to: frame.pos)
                windowManager.resizeWindow(id: window.id, to: frame.size)
                isResizing = false
                resizeTranslation = .zero
            }
    }

    // MARK: - Содержимое

    @ViewBuilder
    private var content: some View {
        Group {
            switch window.type {
            case .terminal:
                TerminalWindowView()
            case .files:
                FilesWindowView()
            case .alpine:
                AlpineDownloadView()
            case .settings:
                SettingsWindowView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

/// Кнопка окна в стиле Windows: плоская, 46×40, иконка видна всегда (без ховер-текста),
/// close подсвечивается красным только при наведении указателя.
private struct WindowsTitleButton: View {
    let symbol: String
    let size: CGFloat
    let isClose: Bool
    let clickID: String
    let action: () -> Void

    @State private var hovered: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundColor(isClose && hovered ? .white : Color.white.opacity(0.85))
                .frame(width: 46, height: 40)
                .background(hovered ? (isClose ? Color(red: 0.91, green: 0.13, blue: 0.20) : Color.white.opacity(0.14)) : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .clickFrame(id: clickID)
    }
}
