import CoreGraphics
import CoreText
import Foundation

/// 正在輸入的文字：新的，或正在改的那一個。內容在輸入框裡，結束時才寫回編輯內容。
struct MarkupTextInput: Equatable, Sendable {
    /// 正在改的物件。新的文字是 `nil`。
    let original: Markup?
    /// 第一行的左上角，單位是圖片的像素。
    let origin: MarkupPoint
    /// 一開始的內容。
    let content: String
    var style: MarkupStyle

    init(at origin: MarkupPoint, style: MarkupStyle) {
        (original, self.origin, content, self.style) = (nil, origin, "", style)
    }

    /// 不是文字物件時是 `nil`。
    init?(editing markup: Markup) {
        guard case .text(let text) = markup.shape, let style = markup.style else { return nil }
        (original, origin, content, self.style) = (markup, text.origin, text.content, style)
    }

    /// 結束輸入：建立、改內容與樣式，或沒有看得到的字時刪除。沒有改變時回傳相等的值。
    func applied(_ content: String, to state: EditState) -> EditState {
        let canvas = state.canvasSize
        guard let original else {
            return Markup.text(content, at: CGPoint(x: origin.x, y: origin.y), style: style, canvas: canvas).map(state.adding) ?? state
        }
        guard let new = original.with(text: content, in: canvas) else { return state.removing(original.id) }
        return state.replacing(new.with(color: style.color).with(size: style.size, in: canvas))
    }
}

extension MarkupText {
    /// 輸入框只收純文字：各種換行統一成 `\n`，Tab 換成四個空白。輸入框與輸出的 Tab 寬度不同，留著的話字會跳位置。
    static func cleaned(_ content: String) -> String {
        guard content.contains(where: { $0 == "\t" || $0.isNewline && $0 != "\n" }) else { return content }
        return content.reduce(into: "") { $0 += $1 == "\t" ? "    " : $1.isNewline ? "\n" : String($1) }
    }
}

/// 輸入游標。位置是 UTF-16 的索引，和 `NSTextView` 相同；內容要先經過 `MarkupText.cleaned`。
extension MarkupTextLayout {
    /// 輸入游標的上端，從外框的左上角算起。
    func caret(at index: Int) -> CGPoint {
        var start = 0
        for line in lines {
            let length = line.text.utf16.count
            if index <= start + length { return CGPoint(x: Double(CTLineGetOffsetForStringIndex(line.line, max(index - start, 0), nil)), y: line.top) }
            start += length + 1
        }
        return CGPoint(x: lines.last?.width ?? 0, y: lines.last?.top ?? 0)
    }

    /// 離這個位置最近的字縫。
    func index(at point: CGPoint) -> Int {
        let row = min(max(Int((point.y / lineHeight).rounded(.down)), 0), lines.count - 1)
        let start = lines[..<row].reduce(0) { $0 + $1.text.utf16.count + 1 }
        guard !lines[row].text.isEmpty else { return start }
        let index = CTLineGetStringIndexForPosition(lines[row].line, CGPoint(x: point.x, y: 0))
        return start + min(max(index == kCFNotFound ? 0 : index, 0), lines[row].text.utf16.count)
    }
}

extension [Markup] {
    /// 離開這張圖會不會丟掉還沒輸出過的標記。只比畫面上的樣子：刪掉再畫一個一樣的不算改過。
    ///
    /// - Parameter saved: 上次成功匯出、另存或拷貝時的標記。從來沒有輸出過是 `nil`。
    func needsSaving(since saved: [Markup]?) -> Bool {
        guard !isEmpty else { return false }
        guard let saved, count == saved.count else { return true }
        return !zip(inDrawingOrder, saved.inDrawingOrder).allSatisfy { $0.shape == $1.shape && $0.style == $1.style }
    }
}
