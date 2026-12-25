import SwiftUI

/// Одно окно рабочего стола: заголовок слева (иконка + название),
/// кнопки Windows-стиля справа (свернуть / развернуть / закрыть — без светофоров).
/// Перетаскивание и ресайз — через локальные @State оффсеты: менеджер окон
/// обновляется один раз в конце жеста, поэтому окно не «дрожит» при драге.
struct WindowContainerView: View {
    let window: WindowModel
    let viewport: CGSize

    @EnvironmentObject var windowManager: WindowManager
    @AppStorage("useTransparency") private var useTransparency: Bool = true
    @AppStorage("batterySaver") private var batterySaver: Bool = false

    @State private var dragOffset: CGSize = .zero
    @State private var dragStart: CGPoint = .zero
    @State private var isDragging: Bool = false
    @State private var resizeDelta: CGSize = .zero
    @State private var resizeStart: CGSize = .zero
    @State private var isResizing: Bool = false

    private var isFocused: Bool {
        windowManager.focusedWindowID == window.id
    }

    private var solidPanels: Bool { !useTransparency || batterySaver }

    private var usableHeight: CGFloat {
        DesktopLayout.usableHeight(screenHeight: viewport.height)
    }

    /// Текущий размер с учётом локального (незакоммиченного) ресайза.
    private var currentSize: CGSize {
        let width = window.size.width + (isResizing ? resizeDelta.width : 0)
        let height = window.size.height + (isResizing ? resizeDelta.height : 0)
        return CGSize(
            width: min(max(width, 280), max(280, viewport.width)),
            height: min(max(height, 200), usableHeight)
        )
    }

    private var renderWidth: CGFloat {
        window.isMaximized ? viewport.width : currentSize.width
    }

    private var renderHeight: CGFloat {
        window.isMaximized ? usableHeight : currentSize.height
    }

    private var baseX: CGFloat {
        window.isMaximized ? 0 : window.position.x
    }

    private var baseY: CGFloat {
        window.isMaximized ? DesktopLayout.menuBarHeight : window.position.y
    }

    private var cornerRadius: CGFloat {
        window.isMaximized ? 0 : 10
    }

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            Divider().background(Color.white.opacity(0.14))
            content
        }
        .frame(width: renderWidth, height: renderHeight)
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius)
                .stroke(isFocused ? Color.white.opacity(0.32) : Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(window.isMaximized || isDragging || isResizing ? 0 : (isFocused ? 0.42 : 0.25)),
                radius: isFocused ? 22 : 10, x: 0, y: 8)
        .offset(x: baseX + dragOffset.width, y: baseY + dragOffset.height)
        .overlay(alignment: .bottomTrailing) {
            if !window.isMaximized {
                resizeHandle
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded { windowManager.focusWindow(id: window.id) }
        )
    }

    @ViewBuilder
    private var panelBackground: some View {
        // Во время драга — сплошная подложка: пересчёт материал-блюра каждый кадр даёт дрожание.
        if solidPanels || isDragging || isResizing {
            Color(red: 0.115, green: 0.115, blue: 0.135)
        } else {
            Rectangle().fill(.ultraThinMaterial)
        }
    }

    // MARK: - Заголовок: название слева, кнопки Windows справа

    private var titleBar: some View {
        HStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: window.type.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(isFocused ? .primary : .secondary)
                Text(window.type.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(isFocused ? .primary : .secondary)
                    .lineLimit(1)
            }
            .padding(.leading, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 38)
            .contentShape(Rectangle())
            .gesture(windowDragGesture)
            .onTapGesture(count: 2) { windowManager.toggleMaximize(id: window.id) }

            HStack(spacing: 0) {
                WindowsTitleButton(symbol: "minus", size: 11, isClose: false) {
                    windowManager.minimizeWindow(id: window.id)
                }
                WindowsTitleButton(symbol: window.isMaximized ? "rectangle.on.rectangle" : "square",
                                   size: 11, isClose: false) {
                    windowManager.toggleMaximize(id: window.id)
                }
                WindowsTitleButton(symbol: "xmark", size: 12, isClose: true) {
                    windowManager.closeWindow(id: window.id)
                }
            }
        }
        .background(isFocused ? Color.white.opacity(0.07) : Color.white.opacity(0.03))
    }

    private var windowDragGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                guard !window.isMaximized else { return }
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

    private var resizeHandle: some View {
        Image(systemName: "arrow.up.left.and.arrow.down.right")
            .font(.system(size: 9, weight: .bold))
            .foregroundColor(.white.opacity(0.45))
            .frame(width: 26, height: 26)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        if !isResizing {
                            resizeStart = window.size
                            isResizing = true
                            if windowManager.focusedWindowID != window.id {
                                windowManager.focusWindow(id: window.id)
                            }
                        }
                        resizeDelta = value.translation
                    }
                    .onEnded { _ in
                        guard isResizing else { return }
                        windowManager.resizeWindow(
                            id: window.id,
                            to: CGSize(width: resizeStart.width + resizeDelta.width,
                                       height: resizeStart.height + resizeDelta.height)
                        )
                        resizeDelta = .zero
                        isResizing = false
                    }
            )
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

/// Кнопка окна в стиле Windows: плоская, 46×38, close подсвечивается красным.
private struct WindowsTitleButton: View {
    let symbol: String
    let size: CGFloat
    let isClose: Bool
    let action: () -> Void

    @State private var hovered: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .foregroundColor(hovered && isClose ? .white : Color.white.opacity(hovered ? 0.95 : 0.72))
                .frame(width: 46, height: 38)
                .background(hovered ? (isClose ? Color(red: 0.91, green: 0.13, blue: 0.20) : Color.white.opacity(0.14)) : Color.clear)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}
