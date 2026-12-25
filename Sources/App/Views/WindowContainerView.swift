import SwiftUI

/// Одно окно рабочего стола в стиле Windows: кнопки справа в заголовке,
/// размер/позиция всегда внутри экрана, разворот на весь рабочий стол.
struct WindowContainerView: View {
    let window: WindowModel
    let viewport: CGSize

    @EnvironmentObject var windowManager: WindowManager
    @AppStorage("useTransparency") private var useTransparency: Bool = true
    @AppStorage("batterySaver") private var batterySaver: Bool = false

    @State private var dragStart: CGPoint = .zero
    @State private var isDragging: Bool = false
    @State private var resizeStart: CGSize = .zero
    @State private var isResizing: Bool = false

    private var isFocused: Bool {
        windowManager.focusedWindowID == window.id
    }

    private var solidPanels: Bool { !useTransparency || batterySaver }

    private var usableHeight: CGFloat {
        DesktopLayout.usableHeight(screenHeight: viewport.height)
    }

    private var renderWidth: CGFloat {
        window.isMaximized ? viewport.width : window.size.width
    }

    private var renderHeight: CGFloat {
        window.isMaximized ? usableHeight : window.size.height
    }

    private var renderX: CGFloat {
        window.isMaximized ? 0 : window.position.x
    }

    private var renderY: CGFloat {
        window.isMaximized ? DesktopLayout.menuBarHeight : window.position.y
    }

    private var cornerRadius: CGFloat {
        window.isMaximized ? 0 : 9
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
        .shadow(color: .black.opacity(window.isMaximized ? 0 : (isFocused ? 0.42 : 0.25)),
                radius: isFocused ? 22 : 10, x: 0, y: 8)
        .position(x: renderX + renderWidth / 2, y: renderY + renderHeight / 2)
        .zIndex(window.zIndex)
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
        if solidPanels {
            Color(red: 0.115, green: 0.115, blue: 0.135)
        } else {
            Rectangle().fill(.ultraThinMaterial)
        }
    }

    // MARK: - Заголовок (Windows style)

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
            .onTapGesture { windowManager.focusWindow(id: window.id) }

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
                }
                windowManager.focusWindow(id: window.id)
                windowManager.moveWindow(
                    id: window.id,
                    to: CGPoint(x: dragStart.x + value.translation.width,
                                y: dragStart.y + value.translation.height)
                )
            }
            .onEnded { _ in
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
                        }
                        windowManager.focusWindow(id: window.id)
                        windowManager.resizeWindow(
                            id: window.id,
                            to: CGSize(width: resizeStart.width + value.translation.width,
                                       height: resizeStart.height + value.translation.height)
                        )
                    }
                    .onEnded { _ in isResizing = false }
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
