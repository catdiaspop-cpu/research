import SwiftUI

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

    /// Средний размер между телефонным и десктопным: помещается в портрет,
    /// но внутри — плотный ПК-интерфейс (шрифты 12–15 pt).
    var defaultSize: CGSize {
        switch self {
        case .terminal: return CGSize(width: 372, height: 500)
        case .files: return CGSize(width: 372, height: 500)
        case .alpine: return CGSize(width: 376, height: 552)
        case .settings: return CGSize(width: 376, height: 552)
        }
    }
}

struct WindowModel: Identifiable {
    let id = UUID()
    let type: WindowType
    var position: CGPoint
    var size: CGSize
    var isMinimized: Bool = false
    var zIndex: Double = 0

    init(type: WindowType, position: CGPoint = CGPoint(x: 0, y: 0), size: CGSize = CGSize(width: 340, height: 480)) {
        self.type = type
        self.position = position
        self.size = size
    }
}

class WindowManager: ObservableObject {
    @Published var windows: [WindowModel] = []
    @Published var focusedWindowID: UUID?
    private var zCounter: Double = 1

    func openWindow(type: WindowType) {
        if let existing = windows.first(where: { $0.type == type }) {
            focusWindow(id: existing.id)
            if let idx = windows.firstIndex(where: { $0.id == existing.id }) {
                windows[idx].isMinimized = false
            }
            return
        }

        let cascade = CGFloat(windows.count % 4)
        let newWindow = WindowModel(
            type: type,
            position: CGPoint(x: 10 + cascade * 12, y: 52 + cascade * 14),
            size: type.defaultSize
        )
        var w = newWindow
        w.zIndex = zCounter
        zCounter += 1
        windows.append(w)
        focusedWindowID = w.id
    }

    func closeWindow(id: UUID) {
        windows.removeAll { $0.id == id }
        if focusedWindowID == id {
            focusedWindowID = windows.last?.id
        }
    }

    func focusWindow(id: UUID) {
        focusedWindowID = id
        if let idx = windows.firstIndex(where: { $0.id == id }) {
            windows[idx].zIndex = zCounter
            zCounter += 1
        }
    }

    func minimizeWindow(id: UUID) {
        if let idx = windows.firstIndex(where: { $0.id == id }) {
            windows[idx].isMinimized = true
        }
    }

    func updatePosition(id: UUID, position: CGPoint) {
        if let idx = windows.firstIndex(where: { $0.id == id }) {
            windows[idx].position = position
        }
    }
}
