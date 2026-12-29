import AppKit

// 標記的文字輸入。輸入框在 `Views/MarkupTextEditor.swift`，結束時才把內容寫進 `edit`，整次輸入算一步。
extension AppState {
    /// 文字工具點了一下：點到現有的文字就改它，否則在那裡開始新的。`scale` 是圖片一個像素在畫面上是多少點。
    @discardableResult
    func beginTextInput(at point: CGPoint, scale: Double) -> Bool {
        guard let edit = editable else { return false }
        if let markup = edit.markups.filter({ $0.tool == .text }).hit(at: point, scale: scale, canvas: edit.canvasSize) {
            return beginTextInput(editing: markup, at: point)
        }
        guard CGRect(x: 0, y: 0, width: edit.canvasSize.width, height: edit.canvasSize.height).contains(point) else { return false }
        return begin(MarkupTextInput(at: MarkupGeometry.clamped(point, in: edit.canvasSize), style: markupSettings.style(for: .text)), at: nil)
    }

    /// 改現有的文字，輸入游標放在點的位置。
    @discardableResult
    func beginTextInput(editing markup: Markup, at point: CGPoint?) -> Bool {
        guard editable != nil, let input = MarkupTextInput(editing: markup) else { return false }
        if markupTool == .select { selectMarkup(markup) }
        return begin(input, at: point)
    }

    private func begin(_ input: MarkupTextInput, at point: CGPoint?) -> Bool {
        guard markupInput == nil, let canvas else { return false }
        markupInput = input
        canvas.beginText(input, at: point)
        canvas.markupChanged()
        return true
    }

    /// 完成輸入。沒有在輸入時什麼都不做，所以會動到編輯內容的操作都可以先呼叫它。
    func endTextInput() {
        guard let input = markupInput else { return }
        let content = canvas?.endText() ?? input.content
        markupInput = nil
        guard let edit else { return }
        let new = input.applied(content, to: edit)
        // 沒有改變時也要讓藏起來的那一個回來。
        if new == edit { canvas?.markupChanged() } else { change(to: new, from: edit) }
    }

    /// 圖片不在了或換了尺寸：關掉輸入框，打的字不留。
    func discardTextInput() {
        guard markupInput != nil else { return }
        _ = canvas?.endText()
        markupInput = nil
    }
}
