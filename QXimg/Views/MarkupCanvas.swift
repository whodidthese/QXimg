import AppKit

/// 畫布上的標記。每個物件是一兩個圖層，座標是旋轉之後的圖片像素；縮放與捲動由系統合成，主執行緒不必重畫。
///
/// 向量的線條由 `CAShapeLayer` 畫，任何倍率都是清楚的。內容沒變的物件不重算。
@MainActor
final class MarkupRenderer {
    /// 馬賽克預覽的來源：畫面上的影像（還沒旋轉）與原圖的尺寸。
    struct Source {
        let image: CGImage
        let imageSize: PixelSize
        let rotation: Rotation
        /// 影像每換一次就加一。
        let number: Int
    }

    private struct MosaicRequest: Equatable {
        let rect: CropRect
        let rotation: Rotation
        let source: Int
    }

    private final class Item {
        let layer = PlainLayer()
        var markup: Markup
        /// 要顯示的馬賽克，以及畫面上（或算不出來）的那一個。
        var wanted: MosaicRequest?
        var shown: MosaicRequest?
        var isComputing = false

        init(_ markup: Markup) {
            self.markup = markup
            layer.anchorPoint = .zero
        }
    }

    /// 放進文件 view。超出圖片的部分裁掉，和輸出一樣。
    let layer: CALayer = {
        let layer = PlainLayer()
        layer.anchorPoint = .zero
        layer.masksToBounds = true
        layer.isHidden = true
        return layer
    }()

    private var canvas = PixelSize(width: 1, height: 1)
    private var markups: [Markup] = []
    private var live: Markup?
    private var source: Source?
    private var items: [Markup.ID: Item] = [:]
    /// 每次換上新的馬賽克預覽時呼叫，給量測與測試用。
    var onMosaic: ((CropRect) -> Void)?

    /// 圖片在文件座標裡的大小改變。`canvas` 是旋轉之後的圖片像素尺寸。
    func setSize(_ size: CGSize, canvas: PixelSize) {
        layer.bounds.size = CGSize(width: canvas.width, height: canvas.height)
        layer.position = CGPoint(x: 0, y: size.height)
        // 標記的 y 向下，文件的 y 向上。
        layer.setAffineTransform(CGAffineTransform(scaleX: size.width / Double(max(canvas.width, 1)), y: -size.height / Double(max(canvas.height, 1))))
    }

    /// - Parameter live: 正在畫、移動或調整的那一個。清單裡有它時蓋掉原本的樣子，沒有時畫在最上面。
    func show(_ markups: [Markup], live: Markup?, canvas: PixelSize, source: Source?) {
        let isNewCanvas = canvas != self.canvas
        // 沒有改變的清單是同一塊記憶體，比較不花時間。
        let isNewList = isNewCanvas || markups != self.markups || live?.id != self.live?.id
        let isNewSource = source?.number != self.source?.number || source?.rotation != self.source?.rotation
        let oldLive = self.live
        (self.canvas, self.markups, self.live, self.source) = (canvas, markups, live, source)
        if isNewList {
            var all = markups
            if let live {
                if let index = all.firstIndex(where: { $0.id == live.id }) { all[index] = live } else { all.append(live) }
            }
            sync(all.inDrawingOrder)
        } else if let live, live != oldLive {
            items[live.id].map { update($0, live) }
        }
        if isNewList || isNewSource { for item in items.values where item.markup.tool == .mosaic { refresh(item) } }
    }

    private func sync(_ all: [Markup]) {
        var kept: [Markup.ID: Item] = [:]
        for markup in all {
            if let item = items[markup.id] {
                if item.markup != markup { update(item, markup) }
                kept[markup.id] = item
            } else {
                let item = Item(markup)
                update(item, markup)
                kept[markup.id] = item
            }
        }
        items = kept
        let layers = all.compactMap { kept[$0.id]?.layer }
        if (layer.sublayers ?? []) != layers { layer.sublayers = layers }
        if layer.isHidden != all.isEmpty { layer.isHidden = all.isEmpty }
    }

    private func update(_ item: Item, _ markup: Markup) {
        item.markup = markup
        guard let drawing = MarkupDrawing(markup, canvas: canvas) else { return refresh(item) }
        if drawing.hasColorGlyphs {
            let picture = item.layer.sublayers?.first as? PictureLayer ?? PictureLayer()
            picture.show(drawing, in: canvas)
            if picture.superlayer == nil { item.layer.sublayers = [picture] }
        } else {
            let shape = item.layer.sublayers?.first as? ShapeLayer ?? ShapeLayer()
            shape.show(drawing)
            if shape.superlayer == nil { item.layer.sublayers = [shape] }
        }
    }

    // MARK: 馬賽克

    /// 一次只算一個，算的期間又改變時只補算最後一次。新的好了才換掉舊的。
    private func refresh(_ item: Item) {
        guard case .mosaic(let rect) = item.markup.shape, let source else { return }
        let request = MosaicRequest(rect: rect, rotation: source.rotation, source: source.number)
        item.wanted = request
        // 旋轉之後、新的算好之前，舊的先跟著轉。
        if let shown = item.shown { turn(item, from: shown.rotation) }
        guard !item.isComputing, item.shown != request else { return }
        item.isComputing = true
        Task { [weak self] in
            let preview = await MosaicPreview.make(rect: request.rect, image: source.image, imageSize: source.imageSize, rotation: request.rotation)
            item.isComputing = false
            // 期間被刪除或換了圖。
            guard let self, items[item.markup.id] === item else { return }
            item.shown = request
            if let preview {
                let mosaic = item.layer.sublayers?.first as? MosaicLayer ?? MosaicLayer()
                mosaic.show(preview)
                if mosaic.superlayer == nil { item.layer.sublayers = [mosaic] }
                turn(item, from: request.rotation)
                onMosaic?(request.rect)
            }
            if item.wanted != request { refresh(item) }
        }
    }

    /// 預覽是在 `rotation` 這個方向算的，轉到目前的方向。
    private func turn(_ item: Item, from rotation: Rotation) {
        let width = Double(canvas.width), height = Double(canvas.height)
        // 轉之後的尺寸是 `canvas`。
        let transform: CGAffineTransform = switch ((source?.rotation ?? .none).quarterTurns - rotation.quarterTurns + 4) % 4 {
        case 1: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: width, ty: 0)
        case 2: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: width, ty: height)
        case 3: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: height)
        default: .identity
        }
        item.layer.setAffineTransform(transform)
    }

    // MARK: 測試用

    /// 每個馬賽克的預覽目前畫在哪裡、有沒有跟上。
    var mosaicFrames: [Markup.ID: (clip: CGRect, isCurrent: Bool)] {
        items.compactMapValues { item in
            (item.layer.sublayers?.first as? MosaicLayer).map { ($0.frame, item.shown == item.wanted && !item.isComputing) }
        }
    }
}

/// 沒有隱含動畫的圖層。
class PlainLayer: CALayer {
    override func action(forKey event: String) -> (any CAAction)? { nil }
}

private final class ShapeLayer: CAShapeLayer {
    override func action(forKey event: String) -> (any CAAction)? { nil }

    func show(_ drawing: MarkupDrawing) {
        let color = drawing.color.cgColor(opacity: drawing.opacity)
        path = drawing.path
        if let width = drawing.lineWidth {
            (fillColor, strokeColor, lineWidth) = (nil, color, width)
            lineCap = .init(drawing.lineCap)
            lineJoin = .init(drawing.lineJoin)
            miterLimit = 10
        } else {
            (fillColor, strokeColor, fillRule) = (color, nil, .nonZero)
        }
    }
}

/// 有表情符號的文字，路徑畫不出來，先畫成一張圖。
private final class PictureLayer: PlainLayer {
    /// 長邊的上限。再大的文字用縮小的版本，主執行緒才不會停頓。
    private static let maximumSide = 2048.0
    /// 一個圖片像素最多畫成幾點。系統把表情符號對齊到整數的點，畫得密，放大之後的位置才和輸入時相同，也比較清楚。
    private static let maximumScale = 4.0

    func show(_ drawing: MarkupDrawing, in canvas: PixelSize) {
        let area = drawing.bounds.intersection(CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)).integral
        contents = nil
        guard !area.isEmpty else { return }
        let scale = min(Self.maximumScale, Self.maximumSide / max(area.width, area.height))
        let width = max(1, Int(area.width * scale)), height = max(1, Int(area.height * scale))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        // 圖片的像素、左上角為原點、y 向下。
        context.translateBy(x: 0, y: Double(height))
        context.scaleBy(x: Double(width) / area.width, y: -Double(height) / area.height)
        context.translateBy(x: -area.minX, y: -area.minY)
        drawing.draw(in: context)
        contents = context.makeImage()
        place(in: area)
        minificationFilter = .trilinear
    }
}

private extension CALayer {
    /// 上層的 y 向下，圖層的內容會上下顛倒，要翻回來。
    func place(in rect: CGRect) {
        bounds.size = rect.size
        position = CGPoint(x: rect.midX, y: rect.midY)
        setAffineTransform(CGAffineTransform(scaleX: 1, y: -1))
    }
}

/// 一格一個像素的小圖，用最近點放大；外層裁掉最右與最下多出來的部分。
private final class MosaicLayer: PlainLayer {
    private let cells = PlainLayer()

    override init() {
        super.init()
        masksToBounds = true
        cells.magnificationFilter = .nearest
        cells.minificationFilter = .nearest
        addSublayer(cells)
    }

    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func show(_ preview: MosaicPreview) {
        frame = preview.clip
        cells.contents = preview.image
        cells.place(in: preview.frame.offsetBy(dx: -preview.clip.minX, dy: -preview.clip.minY))
    }
}

private extension CAShapeLayerLineCap {
    init(_ cap: CGLineCap) {
        self = switch cap {
        case .round: .round
        case .square: .square
        default: .butt
        }
    }
}

private extension CAShapeLayerLineJoin {
    init(_ join: CGLineJoin) {
        self = switch join {
        case .round: .round
        case .bevel: .bevel
        default: .miter
        }
    }
}

/// 選取的標記的外框與控制點。在裁切框之上，不參與點擊。
final class MarkupSelectionView: NSView {
    private let outline = PlainLayer()
    private var handles: [PlainLayer] = []
    private(set) var geometry: MarkupSelectionGeometry?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = true
        isHidden = true
        outline.borderWidth = 1
        layer?.addSublayer(outline)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ new: MarkupSelectionGeometry?) {
        geometry = new
        if isHidden != (new == nil) { isHidden = new == nil }
        guard let new else { return }
        outline.borderColor = NSColor.controlAccentColor.cgColor
        // 倍率很高時外框可能有幾十萬點寬，畫布外的部分不必交給系統。
        outline.frame = new.frame.intersection(bounds.insetBy(dx: -10, dy: -10))
        outline.isHidden = outline.frame.isNull
        while handles.count < new.handles.count {
            let handle = PlainLayer.handle()
            layer?.addSublayer(handle)
            handles.append(handle)
        }
        for (index, handle) in handles.enumerated() {
            handle.isHidden = index >= new.handles.count
            if index < new.handles.count { handle.frame = new.handles[index] }
        }
    }
}

extension PlainLayer {
    /// 裁切框與標記共用的控制點。
    static func handle() -> PlainLayer {
        let layer = PlainLayer()
        layer.backgroundColor = .white
        layer.cornerRadius = 2
        // 白底的圖上也看得出來。
        layer.borderColor = CGColor(gray: 0, alpha: 0.45)
        layer.borderWidth = 1
        return layer
    }
}
