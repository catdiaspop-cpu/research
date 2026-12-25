import SwiftUI

struct WindowContainerView: View {
    let window: WindowModel
    @EnvironmentObject var windowManager: WindowManager
    @State private var dragOffset: CGSize = .zero
    @State private var startPosition: CGPoint = .zero
    @State private var isDragging: Bool = false

    var isFocused: Bool {
        windowManager.focusedWindowID == window.id
    }

    var body: some View {
        VStack(spacing: 0) {
            // Title bar - macOS style, medium size
            HStack(spacing: 8) {
                // Traffic lights
                HStack(spacing: 6) {
                    Button(action: { windowManager.closeWindow(id: window.id) }) {
                        Circle()
                            .fill(Color(red: 1.0, green: 0.37, blue: 0.36))
                            .frame(width: 12, height: 12)
                            .overlay(Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundColor(.black.opacity(0.4)))
                    }
                    Button(action: { windowManager.minimizeWindow(id: window.id) }) {
                        Circle()
                            .fill(Color(red: 1.0, green: 0.76, blue: 0.03))
                            .frame(width: 12, height: 12)
                            .overlay(Image(systemName: "minus").font(.system(size: 7, weight: .bold)).foregroundColor(.black.opacity(0.4)))
                    }
                    Circle()
                        .fill(Color(red: 0.2, green: 0.78, blue: 0.35))
                        .frame(width: 12, height: 12)
                        .overlay(Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 6, weight: .bold)).foregroundColor(.black.opacity(0.4)))
                }
                .padding(.leading, 4)

                // Title
                HStack(spacing: 6) {
                    Image(systemName: window.type.icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(isFocused ? .primary : .secondary)
                    Text(window.type.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(isFocused ? .primary : .secondary)
                }
                .frame(maxWidth: .infinity)

                Spacer()
                    .frame(width: 52)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(isFocused ? Color.white.opacity(0.08) : Color.clear)
            .contentShape(Rectangle())
            .gesture(
                DragGesture()
                    .onChanged { value in
                        if !isDragging {
                            startPosition = window.position
                            isDragging = true
                        }
                        dragOffset = value.translation
                    }
                    .onEnded { _ in
                        let newPos = CGPoint(
                            x: startPosition.x + dragOffset.width,
                            y: startPosition.y + dragOffset.height
                        )
                        windowManager.updatePosition(id: window.id, position: newPos)
                        dragOffset = .zero
                        startPosition = .zero
                        isDragging = false
                    }
            )
            .onTapGesture {
                windowManager.focusWindow(id: window.id)
            }

            Divider()
                .background(Color.white.opacity(0.1))

            // Content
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
        }
        .frame(width: window.size.width, height: window.size.height)
        .background(.ultraThinMaterial)
        .cornerRadius(14)
        .shadow(color: .black.opacity(isFocused ? 0.35 : 0.2), radius: isFocused ? 24 : 12, x: 0, y: 10)
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(isFocused ? Color.white.opacity(0.3) : Color.white.opacity(0.15), lineWidth: 0.5)
        )
        .offset(x: window.position.x + dragOffset.width, y: window.position.y + dragOffset.height)
        .zIndex(window.zIndex)
        .onTapGesture {
            windowManager.focusWindow(id: window.id)
        }
    }
}
