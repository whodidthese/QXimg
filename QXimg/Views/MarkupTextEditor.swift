import AppKit

/// 畫布上的文字輸入框。
///
/// 字一律用圖片像素的字級排版，再由 `scaler` 的座標系統整個縮放，和 `MarkupTextLayout` 畫出來的位置相同，結束輸入時字才不會跳。
/// 外框與輸入游標是自己的圖層，任何倍率都一樣粗。
final class MarkupTextEditor: NSView {
    /// 外框和字之間的空隙（點）。
    private static let padding = 4.0

    let textView = MarkupTextView(usingTextLayoutManager: true)
    private let scaler = FlippedView()
    private let border = PlainLayer()
    private let caret = PlainLayer()

    private let origin: MarkupPoint
    private let canvas: PixelSize
    private(set) var style: MarkupStyle
    private var layout: MarkupTextLayout
    /// TextKit 2 的基線比 `MarkupTextLayout` 高多少（圖片像素）。每一行都一樣，把整個檢視往下移就對齊。
    private var baselineGap = 0.0
    /// 整張圖片在畫布上的範圍。
    private var imageRect = CGRect.zero
    private weak var scrollView: NSScrollView?

    init(_ input: MarkupTextInput, canvas: PixelSize, scrollView: NSScrollView, pasteboard: @escaping () -> NSPasteboard) {
        (origin, self.canvas, style, self.scrollView) = (input.origin, canvas, input.style, scrollView)
        layout = Self.layout(input.content, input.style, canvas)
        super.init(frame: .zero)
        wantsLayer = true
        border.borderWidth = 1
        layer?.addSublayer(border)
        addSubview(scaler)
        scaler.addSubview(textView)
        caret.zPosition = 1
        layer?.addSublayer(caret)

        textView.setUp()
        textView.pasteboard = pasteboard
        textView.string = input.content
        applyStyle()
        textView.onChange = { [weak self] in self?.textChanged() }
        textView.onSelection = { [weak self] in self?.updateCaret() }
        textView.setAccessibilityLabel(String(localized: "Markup Text"))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    private static func layout(_ content: String, _ style: MarkupStyle, _ canvas: PixelSize) -> MarkupTextLayout {
        MarkupTextLayout(content, fontSize: MarkupMetrics(canvas: canvas).fontSize(style.size))
    }

    // MARK: 內容與樣式

    /// 選字中的字也算。
    var content: String { textView.string }

    func setStyle(_ new: MarkupStyle) {
        guard new != style else { return }
        style = new
        layout = Self.layout(content, style, canvas)
        applyStyle()
        place()
    }

    private func applyStyle() {
        let paragraph = NSMutableParagraphStyle()
        (paragraph.minimumLineHeight, paragraph.maximumLineHeight) = (layout.lineHeight, layout.lineHeight)
        let attributes: [NSAttributedString.Key: Any] = [.font: layout.font as NSFont, .paragraphStyle: paragraph,
                                                         .foregroundColor: NSColor(cgColor: style.color.cgColor()) ?? .labelColor]
        baselineGap = (layout.lines.first?.baseline ?? 0) - Self.baseline(of: attributes)
        textView.apply(attributes)
    }

    /// TextKit 2 把第一行的基線放在哪裡。它把字體的行距分到上下兩邊，沒有直接的數值可以查。
    private static func baseline(of attributes: [NSAttributedString.Key: Any]) -> Double {
        let storage = NSTextContentStorage(), manager = NSTextLayoutManager()
        manager.textContainer = NSTextContainer(size: .zero)
        storage.addTextLayoutManager(manager)
        storage.attributedString = NSAttributedString(string: "x", attributes: attributes)
        manager.ensureLayout(for: manager.documentRange)
        guard let fragment = manager.textLayoutFragment(for: manager.documentRange.location), let line = fragment.textLineFragments.first else { return 0 }
        return fragment.layoutFragmentFrame.minY + line.typographicBounds.minY + line.glyphOrigin.y
    }

    private func textChanged() {
        layout = Self.layout(content, style, canvas)
        place()
    }

    /// 輸入游標放在圖片的這個位置。
    func setCaret(at point: CGPoint?) {
        let index = point.map { layout.index(at: CGPoint(x: $0.x - origin.x, y: $0.y - origin.y)) } ?? (content as NSString).length
        // 不可以停在表情符號的中間。
        let range = (content as NSString).length > index ? (content as NSString).rangeOfComposedCharacterSequence(at: index) : NSRange(location: index, length: 0)
        textView.setSelectedRange(NSRange(location: range.location, length: 0))
    }

    // MARK: 位置

    /// 縮放、捲動或視窗改變大小：跟著圖片走。
    func place(in imageRect: CGRect) {
        guard imageRect != self.imageRect else { return }
        self.imageRect = imageRect
        place()
    }

    private var scale: Double { imageRect.width / Double(max(canvas.width, 1)) }

    private func place() {
        guard scale > 0 else { return }
        // 空的時候也看得到、點得到。
        let size = CGSize(width: max(layout.size.width, layout.lineHeight / 2), height: layout.size.height)
        let text = CGRect(x: imageRect.minX + origin.x * scale, y: imageRect.maxY - (origin.y + size.height) * scale,
                          width: size.width * scale, height: size.height * scale)
        frame = text.insetBy(dx: -Self.padding, dy: -Self.padding)
        scaler.frame = CGRect(x: Self.padding, y: Self.padding, width: text.width, height: text.height)
        scaler.setBoundsSize(size)
        textView.frame = CGRect(origin: CGPoint(x: 0, y: baselineGap), size: size)
        // 倍率很高時框可能有幾十萬點寬，畫布外的部分不必交給系統。
        let visible = superview.map { convert($0.bounds, from: $0).insetBy(dx: -10, dy: -10) } ?? bounds
        border.frame = bounds.intersection(visible)
        border.isHidden = border.frame.isNull
        border.borderColor = NSColor.controlAccentColor.cgColor
        updateCaret()
    }

    /// 系統的輸入游標會跟著縮放，縮小看大圖時細得看不見，所以自己畫。
    private func updateCaret() {
        let selection = textView.selectedRange()
        caret.isHidden = selection.length > 0 || window?.firstResponder !== textView
        guard !caret.isHidden else { return }
        let top = layout.caret(at: selection.location), height = layout.lineHeight * scale
        caret.frame = CGRect(x: Self.padding + top.x * scale - 1, y: bounds.height - Self.padding - top.y * scale - height, width: 2, height: height)
        caret.backgroundColor = NSColor.controlAccentColor.cgColor
        let blink = CAKeyframeAnimation(keyPath: "opacity")
        (blink.values, blink.keyTimes, blink.calculationMode, blink.duration, blink.repeatCount) = ([1, 0], [0, 0.5, 1], .discrete, 1.06, .infinity)
        caret.add(blink, forKey: "blink")
    }

    /// 輸入游標在畫布上的範圍，看不到時是 `nil`。
    var caretFrame: CGRect? { caret.isHidden ? nil : convert(caret.frame, to: superview) }

    func focus() {
        window?.makeFirstResponder(textView)
        updateCaret()
    }

    // MARK: 事件

    /// 外框與字之間的空隙也算輸入框。
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? textView : nil }

    // 輸入框上的捲動與縮放手勢照樣作用在圖片上。
    override func scrollWheel(with event: NSEvent) { scrollView?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { scrollView?.magnify(with: event) }
    override func smartMagnify(with event: NSEvent) { scrollView?.smartMagnify(with: event) }
}

/// 照算出來的位置畫字。系統平常會把每個字對齊螢幕像素，一行會差到 1 個像素以上。
private final class ExactTextFragment: NSTextLayoutFragment {
    override func draw(at point: CGPoint, in context: CGContext) {
        context.saveGState()
        context.setAllowsFontSubpixelPositioning(true)
        context.setShouldSubpixelPositionFonts(true)
        context.setAllowsFontSubpixelQuantization(false)
        context.setShouldSubpixelQuantizeFonts(false)
        super.draw(at: point, in: context)
        context.restoreGState()
    }
}

private final class ExactTextLayout: NSObject, NSTextLayoutManagerDelegate {
    func textLayoutManager(_ manager: NSTextLayoutManager, textLayoutFragmentFor location: any NSTextLocation,
                           in element: NSTextElement) -> NSTextLayoutFragment {
        ExactTextFragment(textElement: element, range: element.elementRange)
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// 只收純文字，打什麼就是什麼。不可以碰 `layoutManager`：會換回 TextKit 1，中文行的位置就和輸出不同。
final class MarkupTextView: NSTextView {
    var onChange: () -> Void = {}
    var onSelection: () -> Void = {}
    /// Esc 或 ⌘Return。
    var onFinish: () -> Void = {}
    /// 焦點到了別的地方。
    var onResign: () -> Void = {}
    var pasteboard: () -> NSPasteboard = { .general }

    /// 輸入框自己的還原，和編輯的步驟分開。
    private let ownUndoManager = UndoManager()
    private let exactLayout = ExactTextLayout()
    private var attributes: [NSAttributedString.Key: Any] = [:]

    override var undoManager: UndoManager? { ownUndoManager }

    func setUp() {
        textLayoutManager?.delegate = exactLayout
        drawsBackground = false
        isRichText = false
        importsGraphics = false
        usesFontPanel = false
        allowsUndo = true
        isVerticallyResizable = false
        isHorizontallyResizable = false
        textContainerInset = .zero
        insertionPointColor = .clear
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = false
        textContainer?.size = CGSize(width: 1e7, height: 1e7)

        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isAutomaticSpellingCorrectionEnabled = false
        isAutomaticTextCompletionEnabled = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
        isContinuousSpellCheckingEnabled = false
        isGrammarCheckingEnabled = false
        smartInsertDeleteEnabled = false
        inlinePredictionType = .no
        mathExpressionCompletionType = .no
        writingToolsBehavior = .none
        updateDragTypeRegistration()
    }

    /// 全部的字換成這個樣式，之後打的也是。
    func apply(_ new: [NSAttributedString.Key: Any]) {
        attributes = new
        typingAttributes = new
        guard let textStorage else { return }
        textStorage.setAttributes(new, range: NSRange(location: 0, length: textStorage.length))
    }

    // MARK: 內容

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let plain = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        super.insertText(MarkupText.cleaned(plain), replacementRange: replacementRange)
    }

    override func didChangeText() {
        super.didChangeText()
        onChange()
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        onSelection()
    }

    /// 還原的字帶著當時的樣式，換成現在的。
    func undoTyping() {
        ownUndoManager.undo()
        apply(attributes)
    }

    func redoTyping() {
        ownUndoManager.redo()
        apply(attributes)
    }

    private func copySelection() -> Bool {
        let range = selectedRange()
        guard range.length > 0 else { return false }
        let board = pasteboard()
        board.clearContents()
        return board.setString((string as NSString).substring(with: range), forType: .string)
    }

    /// 剪下與貼上各算一次還原，不和前後打的字併在一起。
    private func replaceSelection(with text: String) {
        breakUndoCoalescing()
        insertText(text, replacementRange: selectedRange())
        breakUndoCoalescing()
    }

    override func copy(_ sender: Any?) { _ = copySelection() }
    override func cut(_ sender: Any?) { if copySelection() { replaceSelection(with: "") } }
    override func paste(_ sender: Any?) {
        if let text = pasteboard().string(forType: .string) { replaceSelection(with: text) }
    }
    override func pasteAsPlainText(_ sender: Any?) { paste(sender) }
    override func pasteAsRichText(_ sender: Any?) { paste(sender) }

    /// 拖進來的檔案由視窗處理（開檔），不是把路徑貼進文字裡。
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { [] }

    // MARK: 按鍵

    override func keyDown(with event: NSEvent) {
        let isReturn = [KeyShortcuts.Key.return, KeyShortcuts.Key.keypadEnter].contains(event.keyCode)
        if isReturn, !hasMarkedText(), event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command { return onFinish() }
        super.keyDown(with: event)
    }

    /// 選字中的按鍵歸輸入法，輸入法沒有處理的也不當成換行或結束。
    override func doCommand(by selector: Selector) {
        switch selector {
        case #selector(cancelOperation(_:)), #selector(complete(_:)):
            if !hasMarkedText() { onFinish() }
        case #selector(insertNewline(_:)), #selector(insertLineBreak(_:)), #selector(insertNewlineIgnoringFieldEditor(_:)):
            if !hasMarkedText() { insertText("\n", replacementRange: selectedRange()) }
        case #selector(insertTab(_:)), #selector(insertTabIgnoringFieldEditor(_:)):
            if !hasMarkedText() { insertText("\t", replacementRange: selectedRange()) }
        case #selector(insertBacktab(_:)): break
        default: super.doCommand(by: selector)
        }
    }

    override func resignFirstResponder() -> Bool {
        guard super.resignFirstResponder() else { return false }
        onResign()
        return true
    }
}
