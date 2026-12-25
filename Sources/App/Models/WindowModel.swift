import SwiftUI

/// Геометрия рабочего стола (ландшафт в первую очередь).
enum DesktopLayout {
    static let menuBarHeight: CGFloat = 34
    static let taskBarHeight: CGFloat = 54

    static func usableHeight(screenHeight: CGFloat) -> CGFloat {
        max(180, screenHeight - menuBarHeight - taskBarHeight)
    }
}

enum WindowType: String, CaseIterable {
    case terminal
    case files
    case alpine
    case settings

    var title: String {
        switch self {
        case .terminal: return "Terminal"
        case .files: return "Files"
        case .alpine: return "Alpine Linux"
        case .settings: return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .terminal: return "terminal"
        case .files: return "folder"
        case .alpine: return "cpu.fill"
        case .settings: return "gearshape"
        }
    }

    var tint: Color {
        switch self {
        case .terminal: return .black
        case .files: return .blue
        case .alpine: return .orange
        case .settings: return .gray
        }
    }
}

struct WindowModel: Identifiable {
    let id = UUID()
    let type: WindowType
    var position: CGPoint
    var size: CGSize
    var isMinimized: Bool = false
    var isMaximized: Bool = false
    var previousPosition: CGPoint = .zero
    var previousSize: CGSize = .zero
    var zIndex: Double = 0
}

class WindowManager: ObservableObject {
    @Published var windows: [WindowModel] = []
    @Published var focusedWindowID: UUID?

    private var zCounter: Double = 1
    private(set) var viewport: CGSize = .zero

    // MARK: - Вьюпорт и клампинг

    /// Вызывается из ContentView при появлении и при каждом изменении геометрии экрана.
    func setViewport(_ size: CGSize) {
        guard size.width > 0 && size.height > 0, size != viewport else { return }
        viewport = size
        for index in windows.indices {
            let clamped = clampedFrame(position: windows[index].position, size: windows[index].size)
            windows[index].position = clamped.position
            windows[index].size = clamped.size
        }
    }

    private func windowSizePresetMultiplier() -> CGFloat {
        switch UserDefaults.standard.string(forKey: "windowSizePreset") ?? "normal" {
        case "compact": return 0.85
        case "large": return 1.12
        default: return 1.0
        }
    }

    private func defaultFrame(for type: WindowType, cascade: Int) -> (position: CGPoint, size: CGSize) {
        guard viewport.width > 0 else {
            return (CGPoint(x: 12, y: DesktopLayout.menuBarHeight + 8), CGSize(width: 360, height: 420))
        }
        let usableH = DesktopLayout.usableHeight(screenHeight: viewport.height)
        let multiplier = windowSizePresetMultiplier()
        let widthFraction: CGFloat
        let heightFraction: CGFloat
        let maxWidth: CGFloat
        switch type {
        case .settings:
            widthFraction = 0.94; heightFraction = 0.94; maxWidth = 940
        case .alpine:
            widthFraction = 0.80; heightFraction = 0.94; maxWidth = 600
        case .terminal:
            widthFraction = 0.82; heightFraction = 0.90; maxWidth = 680
        case .files:
            widthFraction = 0.82; heightFraction = 0.90; maxWidth = 640
        }
        var width = min(viewport.width * widthFraction, maxWidth) * multiplier
        var height = min(usableH * heightFraction, 600) * multiplier
        width = min(max(width, 300), viewport.width)
        height = min(max(height, 220), usableH)
        let step = CGFloat(cascade % 4)
        let originX = 84 + step * 22
        let originY = DesktopLayout.menuBarHeight + 8 + step * 16
        return clampedFrame(position: CGPoint(x: originX, y: originY), size: CGSize(width: width, height: height))
    }

    private func clampedFrame(position: CGPoint, size: CGSize) -> (position: CGPoint, size: CGSize) {
        guard viewport.width > 0 else { return (position, size) }
        let usableH = DesktopLayout.usableHeight(screenHeight: viewport.height)
        let width = min(max(size.width, 280), viewport.width)
        let height = min(max(size.height, 200), usableH)
        let minX: CGFloat = 0
        let maxX = max(minX, viewport.width - width)
        let minY = DesktopLayout.menuBarHeight
        let maxY = max(minY, DesktopLayout.menuBarHeight + usableH - height)
        let x = min(max(position.x, minX), maxX)
        let y = min(max(position.y, minY), maxY)
        return (CGPoint(x: x, y: y), CGSize(width: width, height: height))
    }

    // MARK: - Операции

    func openWindow(type: WindowType) {
        if let existingIndex = windows.firstIndex(where: { $0.type == type }) {
            windows[existingIndex].isMinimized = false
            if windows[existingIndex].isMaximized == false {
                let clamped = clampedFrame(position: windows[existingIndex].position, size: windows[existingIndex].size)
                windows[existingIndex].position = clamped.position
                windows[existingIndex].size = clamped.size
            }
            focusWindow(id: windows[existingIndex].id)
            return
        }
        let frame = defaultFrame(for: type, cascade: windows.count)
        var window = WindowModel(type: type, position: frame.position, size: frame.size)
        window.zIndex = zCounter
        zCounter += 1
        windows.append(window)
        focusedWindowID = window.id
    }

    func closeWindow(id: UUID) {
        windows.removeAll { $0.id == id }
        if focusedWindowID == id {
            focusedWindowID = windows.last(where: { !$0.isMinimized })?.id ?? windows.last?.id
        }
    }

    func focusWindow(id: UUID) {
        focusedWindowID = id
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        if windows[index].zIndex < zCounter - 1 {
            windows[index].zIndex = zCounter
            zCounter += 1
        }
    }

    func minimizeWindow(id: UUID) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        windows[index].isMinimized = true
        if focusedWindowID == id {
            focusedWindowID = windows.last(where: { !$0.isMinimized })?.id
        }
    }

    func restoreWindow(id: UUID) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        windows[index].isMinimized = false
        focusWindow(id: id)
    }

    func toggleMaximize(id: UUID) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        if windows[index].isMaximized {
            windows[index].isMaximized = false
            if windows[index].previousSize.width > 0 {
                let clamped = clampedFrame(position: windows[index].previousPosition, size: windows[index].previousSize)
                windows[index].position = clamped.position
                windows[index].size = clamped.size
            }
        } else {
            windows[index].previousPosition = windows[index].position
            windows[index].previousSize = windows[index].size
            windows[index].isMaximized = true
        }
        focusWindow(id: id)
    }

    func moveWindow(id: UUID, to position: CGPoint) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        let clamped = clampedFrame(position: position, size: windows[index].size)
        windows[index].position = clamped.position
    }

    func resizeWindow(id: UUID, to size: CGSize) {
        guard let index = windows.firstIndex(where: { $0.id == id }) else { return }
        let clamped = clampedFrame(position: windows[index].position, size: size)
        // Якорь — левый верхний угол: позиция не меняется, размер клампится к экрану
        windows[index].size = clamped.size
        windows[index].position = clamped.position
    }

    func isWindowOpen(type: WindowType) -> Bool {
        windows.contains { $0.type == type }
    }

    func isWindowFocused(type: WindowType) -> Bool {
        guard let focusedID = focusedWindowID else { return false }
        return windows.first(where: { $0.id == focusedID })?.type == type
    }
}
