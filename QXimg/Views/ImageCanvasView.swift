import AppKit
import SwiftUI

/// 圖片畫布。縮放與平移交給圖層合成，不在主執行緒重繪圖片。
struct CanvasRepresentable: NSViewRepresentable {
    let app: AppState
    /// 全螢幕時背景是黑色。
    let isFullScreen: Bool

    func makeNSView(context: Context) -> ImageCanvasView {
        let view = ImageCanvasView(app: app)
        view.isBlack = isFullScreen
        app.attach(view)
        return view
    }

    func updateNSView(_ view: ImageCanvasView, context: Context) { view.isBlack = isFullScreen }
}

/// 由下而上：背景色、棋盤格、`NSScrollView`（裡面是圖片與標記）、裁切框、選取的標記的外框、文字輸入框。倍率與位置的計算都在 `CanvasGeometry`。
final class ImageCanvasView: NSView, ImageCanvas {
    private let app: AppState
    private let checkerboard = CheckerboardView()
    let scrollView = CanvasScrollView()
    let clipView = CanvasClipView()
    private let document = ImageDocumentView()
    private let cropOverlay = CropOverlayView()
    private let selectionOverlay = MarkupSelectionView()
    /// 正在輸入文字時才有。
    private(set) var textEditor: MarkupTextEditor?

    /// 原圖的尺寸，還沒旋轉。
    private var pixelSize: PixelSize?
    private(set) var zoom: ZoomMode = .fit
    /// 畫布中央在文件座標裡的位置，視窗改變大小時用它維持畫面中心。
    private var center = CGPoint.zero
    /// 自己正在改變倍率或位置，不是使用者捲動。
    private var isAdjusting = false

    private var stepper = ScrollStepper()
    private var drag: (start: CGPoint, x: Double, y: Double)?
    private var motion: (x: PanMotion, y: PanMotion)?
    private var motionLink: CADisplayLink?
    private var lastDrag: (location: CGPoint, time: TimeInterval)?

    /// 編輯面板開著、而且有圖片時才有值。
    private(set) var edit: EditState?
    /// 正在拖裁切框：拖的是哪裡，以及按下時指標在圖片上的位置（像素）。
    private var cropDrag: (drag: CropDrag, start: CGPoint)?
    /// 滑鼠停在畫布上的位置，只有編輯時才追蹤。
    private var hoverLocation: CGPoint?
    private var hoverArea: NSTrackingArea?
    /// 拖標記時指標最後的位置：Shift 按下或放開時指標沒有動，要用它再算一次。
    private var markupLocation: CGPoint?
    /// 按在空白處的位置。沒有拖動就放開時取消選取。
    private var blankClick: CGPoint?
    /// 這一串連續點擊的第一下是用來結束輸入的，後面的也不作用。
    private var ignoresClicks = false
    /// 圖層的影像換過幾次，馬賽克的預覽才知道要不要重算。
    private var contentsNumber = 0

    /// 清單不是空的、也不是無法顯示的檔案，圖層內容卻被清掉的次數。任何時候都應該是 0（規格 P3）。
    private(set) var blankCount = 0
    /// 圖層內容每次改變時呼叫，給量測用。
    var onContents: (() -> Void)?

    var isBlack = false { didSet { if oldValue != isBlack { needsDisplay = true } } }

    init(app: AppState) {
        self.app = app
        super.init(frame: .zero)
        wantsLayer = true
        // 文字輸入框是子 view，可以比畫布大。不裁切的話，超出的部分會畫到旁邊的面板上。
        clipsToBounds = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay

        scrollView.contentView = clipView
        scrollView.documentView = document
        scrollView.canvas = self
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.allowsMagnification = true
        scrollView.usesPredominantAxisScrolling = false
        checkerboard.isHidden = true
        addSubview(checkerboard)
        addSubview(scrollView)
        addSubview(cropOverlay)
        addSubview(selectionOverlay)

        document.imageLayer.onChange = { [weak self] wasCleared in self?.contentsChanged(wasCleared: wasCleared) }
        clipView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(boundsChanged), name: NSView.boundsDidChangeNotification, object: clipView)
        NotificationCenter.default.addObserver(self, selector: #selector(scrollerStyleChanged), name: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: - ImageCanvas

    var contents: CGImage? {
        guard let contents = document.imageLayer.contents else { return nil }
        return (contents as! CGImage)
    }

    func show(_ image: CGImage, pixelSize: PixelSize, zoom: ZoomMode, edit: EditState?) {
        stopMotion()
        endPanning()
        cropDrag = nil
        // 重新載入同一張圖而且尺寸相同時，連位置一起維持。
        let keepsPosition = zoom != .fit && pixelSize == self.pixelSize && edit?.rotation == self.edit?.rotation
        self.pixelSize = pixelSize
        self.zoom = zoom
        self.edit = edit
        updateHoverTracking()
        blankClick = nil
        document.imageLayer.contents = image
        contentsNumber += 1
        checkerboard.isHidden = !image.hasAlpha
        guard let geometry else { return updateMarkups() }
        document.setSize(geometry.documentSize, rotation: rotation, canvas: geometry.pixelSize)
        updateMarkups()
        if !keepsPosition { center = CGPoint(x: geometry.documentSize.width / 2, y: geometry.documentSize.height / 2) }
        applyZoom()
        setAccessibilityLabel(app.current?.name)
    }

    func replace(_ image: CGImage) {
        guard pixelSize != nil else { return }
        document.imageLayer.contents = image
        contentsNumber += 1
        updateMarkups()
    }

    func clear() {
        stopMotion()
        endPanning()
        cropDrag = nil
        pixelSize = nil
        edit = nil
        updateHoverTracking()
        updateMarkups()
        updateCropOverlay()
        checkerboard.isHidden = true
        document.imageLayer.contents = nil
        setAccessibilityLabel(nil)
        updateCursor()
    }

    /// 編輯內容改變。只移動圖層，不重畫、不搬動圖片的像素；標記只重算有改變的。
    func setEdit(_ new: EditState?) {
        let old = edit, turns = (new?.rotation ?? .none).quarterTurns - rotation.quarterTurns
        let before = geometry
        edit = new
        if new == nil { cropDrag = nil }
        updateHoverTracking()
        guard let before else { return updateMarkups() }
        // 旋轉改變尺寸，面板的開關改變「符合視窗」的留白。其他的只動裁切框。
        guard turns != 0 || (old == nil) != (new == nil) else {
            updateMarkups()
            updateCropOverlay()
            if cropDrag == nil { updateCursor() }
            return
        }
        stopMotion()
        if turns != 0, let geometry {
            endPanning()
            center = CanvasGeometry.rotated(center, in: before.documentSize, quarterTurns: turns)
            document.setSize(geometry.documentSize, rotation: rotation, canvas: geometry.pixelSize)
        }
        updateMarkups()
        applyZoom()
    }

    func setZoom(_ zoom: ZoomMode) {
        setZoom(zoom, at: CGPoint(x: bounds.midX, y: bounds.midY))
    }

    /// 改變倍率，畫布上的 `location` 底下的圖片位置不動。
    func setZoom(_ mode: ZoomMode, at location: CGPoint) {
        guard let geometry else { return }
        stopMotion()
        let old = scale
        let origin = clipView.bounds.origin
        // 在圖片外面縮放時，以圖片上最近的點為準。
        let point = CGPoint(x: min(max(origin.x + location.x / old, 0), geometry.documentSize.width),
                            y: min(max(origin.y + location.y / old, 0), geometry.documentSize.height))
        zoom = mode
        let scale = geometry.scale(for: mode)
        if case .scale = mode { zoom = .scale(scale) }
        move(to: geometry.origin(at: scale, placing: point, at: location), scale: scale)
        report()
    }

    // MARK: - 版面

    var scale: Double { Double(scrollView.magnification) }

    /// 放大時不做平滑處理，直接顯示像素格。
    var isPixelated: Bool { document.imageLayer.magnificationFilter == .nearest }

    var geometry: CanvasGeometry? {
        guard let pixelSize, bounds.width > 0, bounds.height > 0 else { return nil }
        return CanvasGeometry(pixelSize: rotation.swapsSides ? pixelSize.swapped : pixelSize, backingScale: backingScale,
                              viewport: bounds.size, fitMargin: edit == nil ? 0 : Self.editingMargin)
    }

    /// 編輯面板開著時，「符合視窗」四周的留白。
    private static let editingMargin = 20.0
    private var rotation: Rotation { edit?.rotation ?? .none }

    private var backingScale: Double { Double(window?.backingScaleFactor ?? 1) }

    override func layout() {
        super.layout()
        checkerboard.needsDisplay = true
        guard scrollView.frame != bounds else { return }
        stopMotion()
        isAdjusting = true
        scrollView.frame = bounds
        cropOverlay.frame = bounds
        selectionOverlay.frame = bounds
        isAdjusting = false
        applyZoom()
    }

    /// 依目前的模式重算倍率，維持畫面中心。
    private func applyZoom() {
        guard let geometry else { return }
        if document.frame.size != geometry.documentSize {
            // 圖片比畫布更早準備好（從 Finder 啟動）時，到這裡才知道畫布與螢幕。
            document.setSize(geometry.documentSize, rotation: rotation, canvas: geometry.pixelSize)
            center = CGPoint(x: geometry.documentSize.width / 2, y: geometry.documentSize.height / 2)
        }
        let scale = geometry.scale(for: zoom)
        move(to: geometry.origin(at: scale, centeredOn: center), scale: scale)
        report()
    }

    private func move(to origin: CGPoint, scale: Double) {
        guard let geometry else { return }
        isAdjusting = true
        scrollView.minMagnification = geometry.minimumScale
        scrollView.maxMagnification = ZoomScale.maximum
        if self.scale != scale { scrollView.magnification = scale }
        clipView.setBoundsOrigin(origin)
        scrollView.reflectScrolledClipView(clipView)
        isAdjusting = false
        document.imageLayer.magnificationFilter = scale >= ZoomScale.pixelated ? .nearest : .linear
        positionChanged()
        updateCursor()
    }

    @objc private func boundsChanged() {
        if !isAdjusting { positionChanged() }
    }

    private func positionChanged() {
        guard let geometry else { return }
        center = geometry.center(ofOrigin: clipView.bounds.origin, at: scale)
        updateCropOverlay()
        let imageRect = geometry.imageRect(origin: clipView.bounds.origin, at: scale)
        textEditor?.place(in: imageRect)
        guard !checkerboard.isHidden else { return }
        checkerboard.imageRect = imageRect
        checkerboard.frame = checkerboard.imageRect.intersection(bounds)
    }

    /// 裁切框目前的樣子。沒有在編輯時是 `nil`。
    var cropGeometry: CropOverlayGeometry? {
        guard let edit, let geometry else { return nil }
        return CropOverlayGeometry(crop: edit.crop, canvas: edit.canvasSize,
                                   imageRect: geometry.imageRect(origin: clipView.bounds.origin, at: scale),
                                   viewport: bounds.size, backingScale: backingScale)
    }

    private func updateCropOverlay() {
        cropOverlay.show(cropGeometry, isDragging: cropDrag != nil)
        updateSelection()
    }

    /// 三等分線有沒有出現。
    var showsThirds: Bool { cropOverlay.showsThirds }
    var showsCropOverlay: Bool { !cropOverlay.isHidden }

    private func report() {
        guard let geometry else { return }
        let shown = contents.map { PixelSize(width: $0.width, height: $0.height) } ?? geometry.pixelSize
        app.canvasDidZoom(zoom, scale: scale, needsFullResolution: geometry.needsFullResolution(at: scale, shown: shown))
    }

    @objc private func scrollerStyleChanged() { scrollView.scrollerStyle = .overlay }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeScreenNotification, object: nil)
        guard let window else { return stopMotion() }
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged), name: NSWindow.didChangeScreenNotification, object: window)
        screenChanged()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        screenChanged()
    }

    @objc private func screenChanged() {
        if let screen = window?.screen {
            app.setScreenPixelLimit(Int(max(screen.frame.width, screen.frame.height) * screen.backingScaleFactor))
        }
        guard let geometry, document.frame.size != geometry.documentSize else { return }
        // 螢幕倍率變了：文件的大小跟著變，中心要換算成新的座標。
        let ratio = CGPoint(x: center.x / max(document.frame.width, 1), y: center.y / max(document.frame.height, 1))
        document.setSize(geometry.documentSize, rotation: rotation, canvas: geometry.pixelSize)
        center = CGPoint(x: ratio.x * geometry.documentSize.width, y: ratio.y * geometry.documentSize.height)
        applyZoom()
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        // 比視窗的底色深一點：白底的圖才看得出邊界，也和縮圖列分開。
        let neutral = NSColor.windowBackgroundColor.shadow(withLevel: 0.06) ?? .windowBackgroundColor
        layer?.backgroundColor = isBlack ? .black : neutral.cgColor
    }

    private func contentsChanged(wasCleared: Bool) {
        if wasCleared, !app.items.isEmpty, app.failure == nil { blankCount += 1 }
        onContents?()
    }

    // MARK: - 觸控板與滾輪

    var overflows: Bool { geometry?.overflows(at: scale) ?? false }

    /// 處理捲動事件。回傳 `false` 時交給 `NSScrollView` 平移。
    func handleScroll(_ event: NSEvent) -> Bool {
        stopMotion()
        if event.modifierFlags.contains(.command) {
            guard event.momentumPhase.isEmpty else { return true }
            let factor = event.hasPreciseScrollingDeltas ? exp(event.scrollingDeltaY * 0.01)
                                                         : (event.scrollingDeltaY > 0 ? 1.15 : event.scrollingDeltaY < 0 ? 1 / 1.15 : 1)
            magnify(by: factor, at: convert(event.locationInWindow, from: nil))
            return true
        }
        guard !overflows else { return false }
        // 拖裁切框或標記的途中不小心碰到滾輪，不可以換圖而丟掉正在做的調整。
        if cropDrag != nil || app.markupDrag != nil { return true }
        let phase: ScrollStepper.Phase = if !event.momentumPhase.isEmpty { .momentum }
            else if event.phase.contains(.began) || event.phase.contains(.mayBegin) { .began }
            else if event.phase.contains(.ended) || event.phase.contains(.cancelled) { .ended }
            else if event.phase.isEmpty { .wheel }
            else { .changed }
        let steps = stepper.handle(phase, deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY,
                                   isPrecise: event.hasPreciseScrollingDeltas)
        if steps != 0 { app.perform(steps > 0 ? .next : .previous) }
        return true
    }

    func magnify(by factor: Double, at location: CGPoint) {
        guard pixelSize != nil, factor.isFinite, factor > 0, factor != 1 else { return }
        setZoom(.scale(scale * factor), at: location)
    }

    /// 在「符合視窗」與 100% 之間切換。
    func toggleZoom(at location: CGPoint) {
        setZoom(zoom == .fit ? .scale(1) : .fit, at: location)
    }

    // MARK: - 滑鼠

    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        stopMotion()
        blankClick = nil
        // 在輸入框以外點一下只結束輸入。
        ignoresClicks = textEditor != nil || ignoresClicks && event.clickCount > 1
        app.endTextInput()
        window?.makeFirstResponder(self)
        guard !ignoresClicks else { return }
        let location = convert(event.locationInWindow, from: nil)
        // 畫圖的工具：拖曳一律是畫。連續快速地畫兩筆時點擊數是 2，不可以當成點兩下。
        if edit != nil, app.markupTool != .select {
            guard let point = pixel(at: location) else { return }
            if app.markupTool == .text {
                if let geometry { app.beginTextInput(at: point, scale: geometry.pointsPerPixel(at: scale)) }
            } else if app.beginDrawing(at: point) { markupLocation = location }
            return
        }
        // 點兩下文字是改內容。
        if event.clickCount == 2, let target = markupTarget(at: location), target.handle == nil, target.markup.tool == .text,
           app.beginTextInput(editing: target.markup, at: pixel(at: location)) { return }
        if beginMarkupDrag(at: location) { return }
        if event.clickCount == 2 {
            toggleZoom(at: location)
            return
        }
        blankClick = location
        if beginCropDrag(at: location) { return }
        guard overflows else { return }
        let origin = clipView.bounds.origin
        drag = (location, origin.x * scale, origin.y * scale)
        motion = (PanMotion(position: origin.x * scale, velocity: 0), PanMotion(position: origin.y * scale, velocity: 0))
        lastDrag = (location, event.timestamp)
        NSCursor.closedHand.push()
    }

    override func mouseDragged(with event: NSEvent) {
        if app.markupDrag != nil {
            markupLocation = convert(event.locationInWindow, from: nil)
            dragMarkup(shift: event.modifierFlags.contains(.shift))
            return
        }
        if let click = blankClick {
            let location = convert(event.locationInWindow, from: nil)
            if hypot(location.x - click.x, location.y - click.y) >= MarkupDraft.minimumDrag { blankClick = nil }
        }
        if let cropDrag {
            guard let pixel = pixel(at: convert(event.locationInWindow, from: nil)) else { return }
            app.dragCrop(cropDrag.drag, by: CGSize(width: pixel.x - cropDrag.start.x, height: pixel.y - cropDrag.start.y))
            return
        }
        guard let drag, let geometry, var motion, let lastDrag else { return }
        let location = convert(event.locationInWindow, from: nil)
        let ranges = scrollRanges(geometry)
        let time = event.timestamp - lastDrag.time
        if time > 0 {
            // 取最近幾次移動的平均，放開時的速度才穩定。
            let weight = min(1, time / 0.04)
            motion.x.velocity += ((lastDrag.location.x - location.x) / time - motion.x.velocity) * weight
            motion.y.velocity += ((lastDrag.location.y - location.y) / time - motion.y.velocity) * weight
            self.lastDrag = (location, event.timestamp)
        }
        motion.x.position = PanMotion.rubberBand(drag.x + drag.start.x - location.x, in: ranges.x, viewport: bounds.width)
        motion.y.position = PanMotion.rubberBand(drag.y + drag.start.y - location.y, in: ranges.y, viewport: bounds.height)
        self.motion = motion
        applyMotion()
    }

    override func mouseUp(with event: NSEvent) {
        if app.markupDrag != nil {
            if let geometry { app.endMarkupDrag(scale: geometry.pointsPerPixel(at: scale)) } else { app.cancelMarkupDrag() }
            hoverLocation = convert(event.locationInWindow, from: nil)
            updateCursor()
            return
        }
        // 點空白處。拖曳裁切框或平移時選取留著。
        if blankClick != nil { app.selectMarkup(nil) }
        blankClick = nil
        if cropDrag != nil {
            app.endCropDrag()
            hoverLocation = convert(event.locationInWindow, from: nil)
            updateCursor()
            return
        }
        guard drag != nil else { return }
        endPanning()
        // 停住一下才放開，就不要有慣性。
        if let lastDrag, event.timestamp - lastDrag.time > 0.08 {
            motion?.x.velocity = 0
            motion?.y.velocity = 0
        }
        motionLink = displayLink(target: self, selector: #selector(advanceMotion))
        motionLink?.add(to: .main, forMode: .common)
    }

    private func scrollRanges(_ geometry: CanvasGeometry) -> (x: ClosedRange<Double>, y: ClosedRange<Double>) {
        (CanvasGeometry.scrollRange(document: geometry.documentSize.width, viewport: bounds.width, scale: scale),
         CanvasGeometry.scrollRange(document: geometry.documentSize.height, viewport: bounds.height, scale: scale))
    }

    @objc private func advanceMotion(_ link: CADisplayLink) {
        guard var motion, let geometry else { return stopMotion() }
        let ranges = scrollRanges(geometry)
        let time = min(max(link.targetTimestamp - link.timestamp, 1.0 / 240), 1.0 / 30)
        let movesX = motion.x.advance(time, in: ranges.x), movesY = motion.y.advance(time, in: ranges.y)
        self.motion = motion
        applyMotion()
        if !movesX, !movesY { stopMotion() }
    }

    private func applyMotion() {
        guard let motion else { return }
        clipView.allowsOverscroll = true
        clipView.setBoundsOrigin(CGPoint(x: motion.x.position / scale, y: motion.y.position / scale))
        scrollView.reflectScrolledClipView(clipView)
    }

    /// 停止慣性。還在邊界外時直接回到範圍內。
    private func stopMotion() {
        motionLink?.invalidate()
        motionLink = nil
        clipView.allowsOverscroll = false
        guard motion != nil else { return }
        motion = nil
        guard drag == nil, let geometry else { return }
        clipView.setBoundsOrigin(geometry.constrained(clipView.bounds.origin, at: scale))
        scrollView.reflectScrolledClipView(clipView)
    }

    /// 平移結束或被打斷，把游標還原。
    private func endPanning() {
        guard drag != nil else { return }
        drag = nil
        NSCursor.pop()
    }

    // MARK: - 標記

    /// 標記的圖層跟上目前的編輯內容與正在拖的那一個。
    private func updateMarkups() {
        // 正在改的文字由輸入框顯示。
        let editing = app.markupInput?.original?.id
        let markups = (edit?.markups ?? []).filter { $0.id != editing }, live = app.markupDrag?.markup
        let source = markups.isEmpty && live == nil ? nil : edit.flatMap { edit in
            contents.map { MarkupRenderer.Source(image: $0, imageSize: edit.imageSize, rotation: edit.rotation, number: contentsNumber) }
        }
        document.markups.show(markups, live: edit == nil ? nil : live, canvas: edit?.canvasSize ?? PixelSize(width: 1, height: 1), source: source)
    }

    /// 工具、選取，或正在拖的標記改變了。
    func markupChanged() {
        updateMarkups()
        updateSelection()
        updateCursor()
    }

    /// 選取的標記目前的外框與控制點。沒有選取時是 `nil`。
    private var selectionGeometry: MarkupSelectionGeometry? {
        guard app.markupInput == nil, let id = app.markupSelection?.id, let edit, let geometry else { return nil }
        let live = app.markupDrag?.markup
        guard let markup = live?.id == id ? live : edit.markup(id) else { return nil }
        return MarkupSelectionGeometry(markup, canvas: edit.canvasSize, imageRect: geometry.imageRect(origin: clipView.bounds.origin, at: scale),
                                       backingScale: backingScale)
    }

    private func updateSelection() { selectionOverlay.show(selectionGeometry) }

    /// 畫面上的外框與控制點，沒有選取時是 `nil`。
    var shownSelection: MarkupSelectionGeometry? { selectionOverlay.geometry }
    var markupRenderer: MarkupRenderer { document.markups }

    /// 這個位置會拖到哪個標記：先看選取的物件的控制點，再看物件。都不是時是 `nil`。
    func markupTarget(at location: CGPoint) -> (markup: Markup, handle: MarkupHandle?)? {
        guard let edit, !edit.markups.isEmpty, let geometry, let point = pixel(at: location) else { return nil }
        let points = geometry.pointsPerPixel(at: scale)
        if let id = app.markupSelection?.id, let selected = edit.markup(id), let handle = selected.handle(at: point, scale: points) {
            return (selected, handle)
        }
        return edit.markups.hit(at: point, scale: points, canvas: edit.canvasSize).map { ($0, nil) }
    }

    private func beginMarkupDrag(at location: CGPoint) -> Bool {
        guard let target = markupTarget(at: location), let point = pixel(at: location),
              app.beginMarkupDrag(target.markup, handle: target.handle, at: point) else { return false }
        markupLocation = location
        return true
    }

    private func dragMarkup(shift: Bool) {
        guard let geometry, let point = markupLocation.flatMap(pixel(at:)) else { return }
        app.dragMarkup(to: point, shift: shift, scale: geometry.pointsPerPixel(at: scale))
    }

    override func flagsChanged(with event: NSEvent) {
        if app.markupDrag != nil { dragMarkup(shift: event.modifierFlags.contains(.shift)) } else { super.flagsChanged(with: event) }
    }

    // MARK: - 文字輸入框

    func beginText(_ input: MarkupTextInput, at point: CGPoint?) {
        guard let edit, let geometry else { return }
        let editor = MarkupTextEditor(input, canvas: edit.canvasSize, scrollView: scrollView) { [app] in app.pasteboard }
        editor.textView.onFinish = { [app] in app.endTextInput() }
        // 正在換焦點的當下不能拿掉輸入框，等這一輪做完。
        editor.textView.onResign = { [weak self, weak editor] in
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated {
                    guard let self, let editor, editor === self.textEditor, self.window?.firstResponder !== editor.textView else { return }
                    self.app.endTextInput()
                }
            }
        }
        textEditor = editor
        addSubview(editor)
        editor.place(in: geometry.imageRect(origin: clipView.bounds.origin, at: scale))
        editor.focus()
        editor.setCaret(at: point)
    }

    func setTextStyle(_ style: MarkupStyle) { textEditor?.setStyle(style) }

    func endText() -> String? {
        guard let editor = textEditor else { return nil }
        textEditor = nil
        // 選字中的字留在內容裡，輸入法的視窗要關掉。
        let content = editor.content
        if editor.textView.hasMarkedText() { editor.textView.inputContext?.discardMarkedText() }
        if window?.firstResponder === editor.textView { window?.makeFirstResponder(self) }
        editor.removeFromSuperview()
        return content
    }

    // MARK: - 裁切

    /// 畫布上的位置是圖片的哪個像素，(0, 0) 是左上角。可以在圖片外面。
    private func pixel(at location: CGPoint) -> CGPoint? {
        guard let geometry else { return nil }
        let offset = geometry.offset(of: location, origin: clipView.bounds.origin, at: scale), points = geometry.pointsPerPixel(at: scale)
        return CGPoint(x: offset.x / points, y: offset.y / points)
    }

    /// 這個位置會拖到裁切框的哪裡。`nil` 是沒有在編輯、在框外，或框就是整張圖而沒有地方可以移動：這時拖曳是平移。
    func cropDrag(at location: CGPoint) -> CropDrag? {
        guard let edit, let geometry else { return nil }
        let hit = CropDrag.hit(at: geometry.offset(of: location, origin: clipView.bounds.origin, at: scale), crop: edit.crop,
                               scale: geometry.pointsPerPixel(at: scale), radius: CropOverlayGeometry.hitRadius)
        return hit == .move && !edit.isCropped ? nil : hit
    }

    private func beginCropDrag(at location: CGPoint) -> Bool {
        guard let drag = cropDrag(at: location), let start = pixel(at: location), app.beginCropDrag() else { return false }
        cropDrag = (drag, start)
        updateCropOverlay()
        updateCursor()
        return true
    }

    /// 這一次拖曳結束或取消了。放開滑鼠之前的移動不再有作用。
    func stopCropDrag() {
        guard cropDrag != nil else { return }
        cropDrag = nil
        updateCropOverlay()
        updateCursor()
    }

    private func updateHoverTracking() {
        guard (hoverArea != nil) != (edit != nil) else { return }
        if let hoverArea {
            removeTrackingArea(hoverArea)
            self.hoverArea = nil
            hoverLocation = nil
        } else {
            let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
            addTrackingArea(area)
            hoverArea = area
        }
    }

    override func mouseMoved(with event: NSEvent) {
        hoverLocation = convert(event.locationInWindow, from: nil)
        updateCursor()
    }

    override func mouseExited(with event: NSEvent) {
        hoverLocation = nil
    }

    private func updateCursor() {
        let cursor: NSCursor? = if let markupDrag = app.markupDrag { MarkupCursor.cursor(for: markupDrag) }
            else if let cropDrag { CropCursor.cursor(for: cropDrag.drag, isDragging: true) }
            else if edit != nil, app.markupTool != .select { app.markupTool == .text ? MarkupCursor.text : MarkupCursor.crosshair }
            else if let target = hoverLocation.flatMap(markupTarget(at:)) { MarkupCursor.cursor(for: target.markup, target.handle) }
            else if let drag = hoverLocation.flatMap(cropDrag(at:)) { CropCursor.cursor(for: drag, isDragging: false) }
            else { overflows ? .openHand : nil }
        if scrollView.documentCursor !== cursor { scrollView.documentCursor = cursor }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        // 選單的項目作用在圖片上，不是輸入框裡的字。
        app.endTextInput()
        return app.current == nil ? nil : FileMenu.make(app)
    }
}

/// 捲動與縮放手勢先交給畫布決定。
final class CanvasScrollView: NSScrollView {
    weak var canvas: ImageCanvasView?

    override func scrollWheel(with event: NSEvent) {
        if canvas?.handleScroll(event) != true { super.scrollWheel(with: event) }
    }

    override func magnify(with event: NSEvent) {
        guard let canvas else { return }
        canvas.magnify(by: 1 + event.magnification, at: canvas.convert(event.locationInWindow, from: nil))
    }

    override func smartMagnify(with event: NSEvent) {
        guard let canvas else { return }
        canvas.toggleZoom(at: canvas.convert(event.locationInWindow, from: nil))
    }
}

/// 圖片比畫布小時置中。
final class CanvasClipView: NSClipView {
    /// 滑鼠拖曳與回彈的期間可以超出邊界。
    var allowsOverscroll = false

    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        if allowsOverscroll { return proposed }
        guard let documentView, proposed.width > 0 else { return super.constrainBoundsRect(proposed) }
        var rect = proposed
        rect.origin = CanvasGeometry.constrained(
            proposed.origin, visible: proposed.size, document: documentView.frame.size,
            pixelsPerUnit: frame.width / proposed.width * (window?.backingScaleFactor ?? 1))
        return rect
    }
}

/// 只有圖層，沒有 `draw(_:)`。標記疊在圖片上，跟著一起縮放與捲動。
private final class ImageDocumentView: NSView {
    let imageLayer = ImageLayer()
    let markups = MarkupRenderer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        imageLayer.contentsGravity = .resize
        // 螢幕等級的影像可能比畫布大很多，縮小時要用 mipmap，細線才不會閃爍。
        imageLayer.minificationFilter = .trilinear
        layer?.addSublayer(imageLayer)
        layer?.addSublayer(markups.layer)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// 旋轉由系統合成圖層時套用，圖片的像素不動。`size` 與 `canvas`（像素）是轉過之後的大小。
    func setSize(_ size: CGSize, rotation: Rotation, canvas: PixelSize) {
        setFrameSize(size)
        markups.setSize(size, canvas: canvas)
        imageLayer.bounds.size = rotation.swapsSides ? CGSize(width: size.height, height: size.width) : size
        imageLayer.position = CGPoint(x: size.width / 2, y: size.height / 2)
        // 直接寫整數，用三角函數算的 90 度會差一點點。這裡的 y 向上，順時針是負的角度。
        let transform: CGAffineTransform = switch rotation {
        case .none: .identity
        case .right90: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0)
        case .half: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0)
        case .left90: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0)
        }
        imageLayer.setAffineTransform(transform)
    }
}

/// 裁切框。全部是單色的圖層，拖曳時只改位置，不重畫。蓋在圖片上，不參與點擊。
private final class CropOverlayView: NSView {
    private let shades = (0..<4).map { _ in PlainLayer() }
    private let thirds = (0..<4).map { _ in PlainLayer() }
    private let border = PlainLayer()
    private let handles = Dictionary(uniqueKeysWithValues: CropHandle.allCases.map { ($0, PlainLayer.handle()) })
    private(set) var showsThirds = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        isHidden = true
        for layer in shades { layer.backgroundColor = CGColor(gray: 0, alpha: 0.6) }
        for layer in thirds { layer.backgroundColor = CGColor(gray: 1, alpha: 0.6) }
        border.borderColor = .white
        border.borderWidth = 1
        for part in shades + thirds + [border] + handles.values { layer?.addSublayer(part) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ geometry: CropOverlayGeometry?, isDragging: Bool) {
        guard let geometry else {
            if !isHidden { isHidden = true }
            return
        }
        if isHidden { isHidden = false }
        showsThirds = isDragging
        for (layer, rect) in zip(shades, geometry.shades) { layer.frame = rect }
        for (layer, rect) in zip(thirds, geometry.thirds) {
            layer.isHidden = !isDragging
            layer.frame = rect
        }
        // 倍率很高時框可能有幾十萬點寬，畫布外的部分不必交給系統。
        border.frame = geometry.frame.intersection(bounds.insetBy(dx: -10, dy: -10))
        border.isHidden = border.frame.isNull
        for (handle, layer) in handles {
            layer.isHidden = geometry.handles[handle] == nil
            if let rect = geometry.handles[handle] { layer.frame = rect }
        }
    }
}

@MainActor
enum CropCursor {
    static func cursor(for drag: CropDrag, isDragging: Bool) -> NSCursor {
        switch drag {
        case .move: isDragging ? .closedHand : .openHand
        case .resize(let handle): resize[handle] ?? .arrow
        }
    }

    /// 每次取用系統的游標都可能是新的物件，先建好才能比對有沒有換。
    private static let resize = Dictionary(uniqueKeysWithValues: CropHandle.allCases.map { handle in
        let position: NSCursor.FrameResizePosition = switch handle {
        case .topLeft: .topLeft
        case .top: .top
        case .topRight: .topRight
        case .right: .right
        case .bottomRight: .bottomRight
        case .bottom: .bottom
        case .bottomLeft: .bottomLeft
        case .left: .left
        }
        return (handle, NSCursor.frameResize(position: position, directions: .all))
    })
}

@MainActor
enum MarkupCursor {
    static let crosshair = NSCursor.crosshair
    static let text = NSCursor.iBeam

    static func cursor(for drag: MarkupDrag) -> NSCursor {
        switch drag.kind {
        case .draw: crosshair
        case .move: .closedHand
        // 拖到另一邊時方向會變，看目前的樣子。
        case .resize(let original, let handle): cursor(for: drag.markup ?? original, handle)
        }
    }

    static func cursor(for markup: Markup, _ handle: MarkupHandle?) -> NSCursor {
        handle.map { CropCursor.cursor(for: .resize(markup.direction(of: $0)), isDragging: false) } ?? .openHand
    }
}

/// 沒有隱含動畫，並回報內容的改變。
private final class ImageLayer: CALayer {
    /// 參數是「原本有內容，現在被清掉」。
    var onChange: ((Bool) -> Void)?

    override var contents: Any? {
        didSet { onChange?(oldValue != nil && contents == nil) }
    }

    override func action(forKey event: String) -> (any CAAction)? { nil }
}

/// 透明圖底下的棋盤格。格子大小固定，不隨倍率改變；只畫看得到的範圍。
private final class CheckerboardView: NSView {
    private static let square = 8.0
    /// 整張圖片在畫布上的範圍，格子從它的左上角開始排。
    var imageRect = CGRect.zero { didSet { if oldValue != imageRect { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        guard !bounds.isEmpty else { return }
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        NSColor.labelColor.withAlphaComponent(0.07).setFill()
        let size = Self.square
        // 圖片左上角在這個檢視裡的位置。
        let left = imageRect.minX - frame.minX, top = imageRect.maxY - frame.minY
        // 系統給的範圍可能比檢視本身大。
        let dirtyRect = dirtyRect.intersection(bounds)
        let columns = Int(floor((dirtyRect.minX - left) / size))...Int(ceil((dirtyRect.maxX - left) / size))
        let rows = Int(floor((top - dirtyRect.maxY) / size))...Int(ceil((top - dirtyRect.minY) / size))
        var squares: [NSRect] = []
        for row in rows {
            for column in columns where (row + column) & 1 == 1 {
                squares.append(NSRect(x: left + Double(column) * size, y: top - Double(row + 1) * size, width: size, height: size))
            }
        }
        squares.fill()
    }
}

private extension CGImage {
    var hasAlpha: Bool { ![.none, .noneSkipFirst, .noneSkipLast].contains(alphaInfo) }
}
