import AppKit

/// 選取的是哪一個標記，以及面板要顯示的樣式。移動與調整不會改變它，面板與選單才不用跟著重算。
struct MarkupSelection: Equatable {
    let id: Markup.ID
    let tool: MarkupTool
    /// 馬賽克是 `nil`。
    let style: MarkupStyle?

    init(_ markup: Markup) { (id, tool, style) = (markup.id, markup.tool, markup.style) }
}

/// 正在畫、移動或調整的標記。放開滑鼠之前不動 `AppState.edit`，畫布另外畫它。
struct MarkupDrag {
    enum Kind {
        case draw(MarkupDraft)
        case move(Markup)
        case resize(Markup, MarkupHandle)
    }

    private(set) var kind: Kind
    /// 按下時指標在圖片上的位置（像素）。
    let start: CGPoint
    /// 目前的樣子。還沒有動時，畫的是 `nil`，其他是原本的物件。
    private(set) var markup: Markup?
    /// 移動要先離開起點一點點才開始，點一下選取時手抖才不會移動物件。
    private var hasMoved = false

    init(_ kind: Kind, start: CGPoint) {
        self.kind = kind
        self.start = start
        markup = switch kind {
        case .draw: nil
        case .move(let markup), .resize(let markup, _): markup
        }
    }

    var isDrawing: Bool { if case .draw = kind { true } else { false } }

    /// - Parameter scale: 圖片一個像素在畫面上是多少點。
    mutating func move(to point: CGPoint, shift: Bool, scale: Double, canvas: PixelSize) {
        let translation = CGSize(width: point.x - start.x, height: point.y - start.y)
        switch kind {
        case .draw(var draft):
            draft.move(to: point, shift: shift)
            kind = .draw(draft)
            markup = draft.markup
        case .move(let original):
            hasMoved = hasMoved || hypot(translation.width, translation.height) * scale >= MarkupDraft.minimumDrag
            if hasMoved { markup = original.moved(by: translation, in: canvas) }
        case .resize(let original, let handle):
            markup = original.resized(handle, by: translation, shift: shift, in: canvas)
        }
    }
}

// 標記的工具、選取、樣式與拖曳。裁切、旋轉與復原在 `AppState+Edit.swift`。
extension AppState {
    // MARK: 工具與選取

    /// 選一個工具。畫圖的工具不能同時有選取的物件。
    func setMarkupTool(_ tool: MarkupToolChoice) {
        guard edit != nil, !isDraggingEdit, tool != markupTool else { return }
        endTextInput()
        markupTool = tool
        if tool != .select { markupSelection = nil }
        canvas?.markupChanged()
    }

    func selectMarkup(_ markup: Markup?) {
        let new = markup.map(MarkupSelection.init)
        guard new != markupSelection else { return }
        markupSelection = new
        canvas?.markupChanged()
    }

    /// 編輯內容改變之後呼叫：物件不在了就取消選取，樣式變了就更新。
    func syncMarkupSelection() {
        guard let old = markupSelection else { return }
        let new = edit?.markup(old.id).map(MarkupSelection.init)
        if new != old { markupSelection = new }
    }

    func deleteMarkup() {
        endTextInput()
        guard let edit = editable, let id = markupSelection?.id, !isDraggingEdit else { return }
        change(to: edit.removing(id), from: edit)
    }

    /// Esc 的一步：取消選取，或回到「選取」工具。都不用做時回傳 `false`。
    func escapeMarkup() -> Bool {
        guard edit != nil else { return false }
        if markupSelection != nil { selectMarkup(nil) } else if markupTool != .select { setMarkupTool(.select) } else { return false }
        return true
    }

    // MARK: 樣式

    /// 樣式屬於哪一種物件：正在輸入的文字、選取的那一個，都沒有時是目前的工具。
    private var styledTool: MarkupTool? { markupInput != nil ? .text : markupSelection?.tool ?? markupTool.tool }
    /// 馬賽克沒有樣式。
    var hasMarkupStyle: Bool { styledTool != .mosaic }
    /// 面板顯示的顏色與大小。
    var markupStyle: MarkupStyle { markupInput?.style ?? markupSelection?.style ?? markupSettings.style(for: styledTool) }

    /// 改選取的物件或輸入框裡的字，也成為之後新物件的樣式。
    func setMarkupColor(_ color: MarkupColor) {
        guard hasMarkupStyle, !isDraggingEdit else { return }
        if markupInput != nil { restyleInput { $0.color = color } } else { restyle { $0.with(color: color) } }
        markupSettings.setColor(color, for: styledTool)
    }

    func setMarkupSize(_ size: MarkupSize) {
        guard hasMarkupStyle, !isDraggingEdit, let canvas = edit?.canvasSize else { return }
        if markupInput != nil { restyleInput { $0.size = size } } else { restyle { $0.with(size: size, in: canvas) } }
        markupSettings.size = size
    }

    /// 結束輸入時才記進編輯內容。
    private func restyleInput(_ change: (inout MarkupStyle) -> Void) {
        guard var input = markupInput else { return }
        change(&input.style)
        markupInput = input
        canvas?.setTextStyle(input.style)
    }

    private func restyle(_ transform: (Markup) -> Markup) {
        guard let edit = editable, let id = markupSelection?.id, let markup = edit.markup(id) else { return }
        change(to: edit.replacing(transform(markup)), from: edit)
    }

    // MARK: 拖曳

    /// 開始畫。回傳 `false` 時不能畫：起點不在圖片內，或圖片正在切換。
    @discardableResult
    func beginDrawing(at point: CGPoint) -> Bool {
        guard let edit = editable, let tool = markupTool.tool,
              let draft = MarkupDraft(tool: tool, at: point, style: markupSettings.style(for: tool), canvas: edit.canvasSize) else { return false }
        markupDrag = MarkupDrag(.draw(draft), start: point)
        canvas?.markupChanged()
        return true
    }

    /// 選取這個物件並開始移動；有控制點時是調整。
    @discardableResult
    func beginMarkupDrag(_ markup: Markup, handle: MarkupHandle?, at point: CGPoint) -> Bool {
        guard editable != nil else { return false }
        markupDrag = MarkupDrag(handle.map { .resize(markup, $0) } ?? .move(markup), start: point)
        markupSelection = MarkupSelection(markup)
        canvas?.markupChanged()
        return true
    }

    /// 指標移動，或 Shift 按下、放開。`point` 是圖片的像素。
    func dragMarkup(to point: CGPoint, shift: Bool, scale: Double) {
        guard var drag = markupDrag, let size = edit?.canvasSize else { return }
        let old = drag.markup
        drag.move(to: point, shift: shift, scale: scale, canvas: size)
        markupDrag = drag
        if drag.markup != old { canvas?.markupChanged() }
    }

    /// 放開滑鼠：整次拖曳算一步。沒有改變就不記。
    func endMarkupDrag(scale: Double) {
        guard let drag = markupDrag, let edit else { return }
        markupDrag = nil
        let new = switch drag.kind {
        case .draw(let draft): draft.finished(scale: scale).map(edit.adding) ?? edit
        case .move, .resize: drag.markup.map(edit.replacing) ?? edit
        }
        if new == edit { canvas?.markupChanged() } else { change(to: new, from: edit) }
    }

    func cancelMarkupDrag() {
        guard markupDrag != nil else { return }
        markupDrag = nil
        canvas?.markupChanged()
    }
}
