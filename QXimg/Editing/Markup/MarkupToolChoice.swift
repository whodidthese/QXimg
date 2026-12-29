/// 介面上的九個工具：「選取」加八種物件。宣告的順序就是面板與選單的順序。
enum MarkupToolChoice: String, CaseIterable, Sendable {
    case select, arrow, rectangle, ellipse, line, pen, highlighter, text, mosaic

    /// 已經接到面板、選單與快捷鍵的工具。文字還不能輸入，所以沒有它。
    static let available = allCases.filter { $0 != .text }

    /// 畫出來的物件。「選取」是 `nil`。
    var tool: MarkupTool? { MarkupTool(rawValue: rawValue) }

    /// 單鍵快捷鍵的按鍵位置（美式鍵盤的 V、A、R、O、L、P、H、T、M）。
    var keyCode: UInt16 {
        switch self {
        case .select: 9
        case .arrow: 0
        case .rectangle: 15
        case .ellipse: 31
        case .line: 37
        case .pen: 35
        case .highlighter: 4
        case .text: 17
        case .mosaic: 46
        }
    }

    /// 這個按鍵對應的工具。不是工具的按鍵，或工具還不能用時是 `nil`。
    static func pressed(_ keyCode: UInt16) -> MarkupToolChoice? { available.first { $0.keyCode == keyCode } }
}
