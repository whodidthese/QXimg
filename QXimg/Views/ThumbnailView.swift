import AppKit

/// 一張縮圖。目前這張外面有一圈強調色的框。出現時才要求縮圖，重複使用或捲出畫面時取消。
final class ThumbnailView: NSView {
    enum Style {
        /// 等比填滿方格，四周留出外框的位置。
        case filmstrip
        /// 等比填滿方格，沒有外框。側邊面板用。
        case row
        /// 整張完整顯示，不裁切也不放大。網格用。
        case grid
    }

    private let style: Style
    private let picture = CALayer()
    private let ring = CALayer()
    private let badge = NSImageView()
    private var task: Task<Void, Never>?

    private var decoded: DecodedImage? {
        didSet {
            needsDisplay = true
            if style == .grid { needsLayout = true }
        }
    }
    var image: CGImage? { decoded?.image }
    var isBroken = false { didSet { needsDisplay = true } }
    var isCurrent = false {
        didSet {
            needsDisplay = true
            setAccessibilitySelected(isCurrent)
        }
    }

    init(_ style: Style) {
        self.style = style
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        picture.contentsGravity = style == .grid ? .resize : .resizeAspectFill
        picture.masksToBounds = true
        picture.cornerRadius = 4
        picture.cornerCurve = .continuous
        picture.minificationFilter = .trilinear
        ring.borderWidth = 2.5
        ring.cornerRadius = 7
        ring.cornerCurve = .continuous
        layer?.addSublayer(ring)
        layer?.addSublayer(picture)
        badge.image = NSImage(systemSymbolName: "photo.badge.exclamationmark", accessibilityDescription: nil)
        badge.symbolConfiguration = .init(pointSize: style == .grid ? 24 : 18, weight: .regular)
        badge.contentTintColor = .tertiaryLabelColor
        // NSImageView 預設會接收拖放，會擋住整個視窗的「拖檔案進來打開」。
        badge.unregisterDraggedTypes()
        addSubview(badge)
        setAccessibilityElement(style == .filmstrip)
        setAccessibilityRole(.button)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    // MARK: 載入

    func load(_ item: FileItem, app: AppState, level: ImageLevel = .thumbnail) {
        cancel()
        isBroken = false
        let ready = app.cachedThumbnail(for: item, level: level)
        // 較大的還沒好之前，先用縮圖列的小圖。
        decoded = ready ?? (level == .thumbnail ? nil : app.cachedThumbnail(for: item))
        guard ready == nil else { return }
        task = Task { [weak self] in
            do {
                let image = try await app.thumbnail(for: item, level: level)
                if !Task.isCancelled { self?.decoded = image }
            } catch {
                if !Task.isCancelled, error is ImageDecodeError { self?.isBroken = true }
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    // MARK: 顯示

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.contents = image
        // 不用半透明的系統填色：疊在縮圖列上，深色模式會變成接近全黑的方塊。
        let empty = NSColor.windowBackgroundColor.blended(withFraction: 0.08, of: .labelColor)
        picture.backgroundColor = image == nil ? empty?.cgColor : nil
        ring.borderColor = NSColor.controlAccentColor.cgColor
        ring.isHidden = !isCurrent || style == .row
        CATransaction.commit()
        badge.isHidden = !isBroken
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// 圖片在方格裡的位置。
    var pictureFrame: CGRect {
        switch style {
        case .row: return bounds
        // 每一張都留出外框的位置，切換時縮圖的大小不會變。
        case .filmstrip: return bounds.insetBy(dx: 4, dy: 4)
        case .grid:
            let area = bounds.insetBy(dx: 4, dy: 4)
            guard let size = decoded?.pixelSize else { return area }
            return GridGeometry.fit(CGSize(width: size.width, height: size.height), in: area,
                                    backingScale: Double(window?.backingScaleFactor ?? 1))
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = pictureFrame
        ring.frame = pictureFrame.insetBy(dx: -4, dy: -4)
        CATransaction.commit()
        badge.frame = bounds
    }
}

/// 把 App 裡的圖拖到 Finder 或其他 App。一律是複製，不會變成搬移。
@MainActor
final class FileDrag: NSObject, NSDraggingSource {
    static let shared = FileDrag()

    static func isFarEnough(from start: CGPoint, to event: NSEvent) -> Bool {
        hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 4
    }

    /// - Parameter files: 檔案、在 `view` 裡的位置，以及拖曳時顯示的縮圖。
    static func begin(_ files: [(url: URL, frame: CGRect, image: CGImage?)], from view: NSView, event: NSEvent, app: AppState) {
        let items = files.map { file in
            let item = NSDraggingItem(pasteboardWriter: file.url as NSURL)
            let size = file.image.map { CGSize(width: $0.width, height: $0.height) } ?? file.frame.size
            let frame = GridGeometry.fit(size, in: file.frame, backingScale: 1)
            item.setDraggingFrame(frame, contents: file.image.map { NSImage(cgImage: $0, size: frame.size) })
            return item
        }
        app.startDrag(view, items, event, shared)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, willBeginAt point: NSPoint) { AppState.shared.isDraggingOut = true }
    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        AppState.shared.isDraggingOut = false
    }
}
