import SwiftUI

/// Кадры кликабельных элементов в координатах рабочего стола (пространство "desktop").
/// Нужны, чтобы клики виртуальным курсором и кнопки ЛКМ/ПКМ попадали в кнопки окон,
/// Dock и иконки рабочего стола так же, как прямые тапы пальцем.
struct ClickFramePreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

extension View {
    /// Регистрирует элемент для хит-теста курсорных кликов. id: "dock:<type>", "desk:<type>",
    /// "win:<uuid>:close|min|max".
    func clickFrame(id: String) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear
                    .preference(key: ClickFramePreferenceKey.self,
                                value: [id: proxy.frame(in: .named("desktop"))])
            }
        )
    }
}
