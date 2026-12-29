import Foundation
import Observation

/// 新標記的顏色與大小，存在 `UserDefaults`。螢光筆另外記自己的顏色。
@MainActor
@Observable
final class MarkupSettings {
    private enum Key {
        static let color = "markup.color"
        static let highlighterColor = "markup.highlighterColor"
        static let size = "markup.size"
    }

    private(set) var color: MarkupColor { didSet { defaults.set(color.rawValue, forKey: Key.color) } }
    private(set) var highlighterColor: MarkupColor { didSet { defaults.set(highlighterColor.rawValue, forKey: Key.highlighterColor) } }
    var size: MarkupSize { didSet { defaults.set(size.rawValue, forKey: Key.size) } }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        color = defaults.string(forKey: Key.color).flatMap(MarkupColor.init) ?? .red
        highlighterColor = defaults.string(forKey: Key.highlighterColor).flatMap(MarkupColor.init) ?? .yellow
        size = defaults.string(forKey: Key.size).flatMap(MarkupSize.init) ?? .medium
    }

    /// 用這個工具畫新物件時的樣式。`nil` 是「選取」，和一般的工具相同。
    func style(for tool: MarkupTool?) -> MarkupStyle {
        MarkupStyle(color: tool == .highlighter ? highlighterColor : color, size: size)
    }

    func setColor(_ new: MarkupColor, for tool: MarkupTool?) {
        if tool == .highlighter { highlighterColor = new } else { color = new }
    }
}
