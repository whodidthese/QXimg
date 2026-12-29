import CoreGraphics
import Foundation

/// 八種畫圖的工具，也就是八種物件。「選取」不是一種物件，由介面自己表示。
enum MarkupTool: String, CaseIterable, Sendable {
    case arrow, rectangle, ellipse, line, pen, highlighter, text, mosaic
}

/// 標記的座標，單位是像素，(0, 0) 在左上角、y 向下。座標是「套用 EXIF 方向與旋轉之後」的圖。
///
/// 建立時對齊到 1/256 像素。圖片的寬高減去這種數值不會有捨入誤差，所以左轉再右轉、同方向轉四次都會回到完全相同的值。
struct MarkupPoint: Hashable, Sendable {
    let x: Double
    let y: Double

    init(x: Double, y: Double) {
        self.x = Self.snapped(x)
        self.y = Self.snapped(y)
    }

    init(_ point: CGPoint) { self.init(x: point.x, y: point.y) }

    var cgPoint: CGPoint { CGPoint(x: x, y: y) }

    static func snapped(_ value: Double) -> Double { value.isFinite ? (value * 256).rounded() / 256 : 0 }

    func offset(by translation: CGSize) -> MarkupPoint { MarkupPoint(x: x + translation.width, y: y + translation.height) }

    /// 圖片轉 90 度之後的位置。`canvas` 是轉之前的圖片尺寸。
    func rotatedRight(in canvas: PixelSize) -> MarkupPoint { MarkupPoint(x: Double(canvas.height) - y, y: x) }
    func rotatedLeft(in canvas: PixelSize) -> MarkupPoint { MarkupPoint(x: y, y: Double(canvas.width) - x) }
}

/// 矩形與橢圓的範圍，寬高一定不是負的。
struct MarkupRect: Hashable, Sendable {
    /// 左上角與右下角。
    let min: MarkupPoint
    let max: MarkupPoint

    /// 任意兩個對角。
    init(_ a: MarkupPoint, _ b: MarkupPoint) {
        min = MarkupPoint(x: Swift.min(a.x, b.x), y: Swift.min(a.y, b.y))
        max = MarkupPoint(x: Swift.max(a.x, b.x), y: Swift.max(a.y, b.y))
    }

    init(_ rect: CGRect) {
        self.init(MarkupPoint(x: rect.minX, y: rect.minY), MarkupPoint(x: rect.maxX, y: rect.maxY))
    }

    var cgRect: CGRect { CGRect(x: min.x, y: min.y, width: max.x - min.x, height: max.y - min.y) }
}

/// 文字的內容與位置。外框的大小在建立時排版一次就存起來，點擊判定與旋轉不必重新排版。
struct MarkupText: Hashable, Sendable {
    let content: String
    /// 外框的左上角。可以在圖片外（打字或旋轉之後超出的部分不推回來）。
    let origin: MarkupPoint
    /// 外框的大小，對齊到 1/128 像素，中心才會落在 `MarkupPoint` 的刻度上。
    let size: CGSize

    var frame: CGRect { CGRect(origin: origin.cgPoint, size: size) }

    func moved(to origin: MarkupPoint) -> MarkupText { MarkupText(content: content, origin: origin, size: size) }

    /// 中心換到 `center`，大小不變。
    fileprivate func centered(at center: MarkupPoint) -> MarkupText {
        moved(to: MarkupPoint(x: center.x - size.width / 2, y: center.y - size.height / 2))
    }

    fileprivate var center: MarkupPoint { MarkupPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2) }
}

/// 物件的形狀。
enum MarkupShape: Hashable, Sendable {
    /// 從尾端到箭頭。
    case arrow(from: MarkupPoint, to: MarkupPoint)
    case rectangle(MarkupRect)
    case ellipse(MarkupRect)
    case line(from: MarkupPoint, to: MarkupPoint)
    /// 手繪筆經過的點，已經精簡過；平滑是畫的時候才算（`StrokeCurve`）。
    case pen([MarkupPoint])
    case highlighter([MarkupPoint])
    case text(MarkupText)
    /// 整數像素的範圍。
    case mosaic(CropRect)
}

/// 圖上的一個標記。值型別，每個操作都回傳新的值，`id` 不變。
///
/// 函式的 `canvas` 一律是**旋轉之後、裁切之前**的整張圖片尺寸（`EditState.canvasSize`）。
struct Markup: Identifiable, Hashable, Sendable {
    /// 建立之後不再改變。用它記住選取的是哪一個，復原與重做之後仍然對得上。
    let id: UUID
    var shape: MarkupShape
    /// 存的是「哪一種顏色、哪一級大小」，不是算好的數字。馬賽克沒有樣式，這個值對它沒有意義。
    private(set) var storedStyle: MarkupStyle

    init(id: UUID = UUID(), shape: MarkupShape, style: MarkupStyle = MarkupStyle()) {
        self.id = id
        self.shape = shape
        // 馬賽克固定用預設值，兩個相同的馬賽克才不會因為看不到的樣式而不相等。
        if case .mosaic = shape { storedStyle = MarkupStyle() } else { storedStyle = style }
    }

    /// 馬賽克是 `nil`。
    var style: MarkupStyle? {
        if case .mosaic = shape { nil } else { storedStyle }
    }

    var tool: MarkupTool {
        switch shape {
        case .arrow: .arrow
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .line: .line
        case .pen: .pen
        case .highlighter: .highlighter
        case .text: .text
        case .mosaic: .mosaic
        }
    }

    /// 線的粗細（像素）。文字與馬賽克是 0。
    func lineWidth(in canvas: PixelSize) -> Double {
        let metrics = MarkupMetrics(canvas: canvas)
        return switch shape {
        case .arrow, .rectangle, .ellipse, .line, .pen: Double(metrics.lineWidth(storedStyle.size))
        case .highlighter: Double(metrics.highlighterWidth(storedStyle.size))
        case .text, .mosaic: 0
        }
    }

    /// 幾何的範圍（像素），不含線的粗細。物件留在圖片內、控制點的位置都以它為準。
    var frame: CGRect {
        switch shape {
        case .arrow(let a, let b), .line(let a, let b): MarkupRect(a, b).cgRect
        case .rectangle(let rect), .ellipse(let rect): rect.cgRect
        case .pen(let points), .highlighter(let points): Self.bounds(of: points)
        case .text(let text): text.frame
        case .mosaic(let rect): rect.cgRect
        }
    }

    /// 選取時畫外框用的範圍（像素）：線條類往外加半條線的粗細。
    func selectionFrame(in canvas: PixelSize) -> CGRect {
        let half = lineWidth(in: canvas) / 2
        return frame.insetBy(dx: -half, dy: -half)
    }

    private static func bounds(of points: [MarkupPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var (left, top, right, bottom) = (first.x, first.y, first.x, first.y)
        for point in points {
            if point.x < left { left = point.x } else if point.x > right { right = point.x }
            if point.y < top { top = point.y } else if point.y > bottom { bottom = point.y }
        }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    // MARK: 旋轉

    /// 圖片向右轉 90 度之後的標記。`canvas` 是轉之前的尺寸。
    func rotatedRight(in canvas: PixelSize) -> Markup {
        transformed(point: { $0.rotatedRight(in: canvas) }, pixels: { $0.rotatedRight(in: canvas) })
    }

    func rotatedLeft(in canvas: PixelSize) -> Markup {
        transformed(point: { $0.rotatedLeft(in: canvas) }, pixels: { $0.rotatedLeft(in: canvas) })
    }

    /// 座標乘上倍率，粗細與字的大小不變。只給解出來的尺寸和檔頭差幾個像素的格式（部分 RAW）用。
    func scaled(x: Double, y: Double) -> Markup {
        transformed(point: { MarkupPoint(x: $0.x * x, y: $0.y * y) }, pixels: {
            let left = (Double($0.x) * x).rounded(), top = (Double($0.y) * y).rounded()
            return CropRect(x: Int(left), y: Int(top), width: max(1, Int((Double($0.x + $0.width) * x).rounded() - left)),
                            height: max(1, Int((Double($0.y + $0.height) * y).rounded() - top)))
        })
    }

    /// 文字只換中心的位置，字保持正的。
    private func transformed(point: (MarkupPoint) -> MarkupPoint, pixels: (CropRect) -> CropRect) -> Markup {
        var new = self
        new.shape = switch shape {
        case .arrow(let a, let b): .arrow(from: point(a), to: point(b))
        case .line(let a, let b): .line(from: point(a), to: point(b))
        case .rectangle(let rect): .rectangle(MarkupRect(point(rect.min), point(rect.max)))
        case .ellipse(let rect): .ellipse(MarkupRect(point(rect.min), point(rect.max)))
        case .pen(let points): .pen(points.map(point))
        case .highlighter(let points): .highlighter(points.map(point))
        case .text(let text): .text(text.centered(at: point(text.center)))
        case .mosaic(let rect): .mosaic(pixels(rect))
        }
        return new
    }

    // MARK: 樣式

    func with(color: MarkupColor) -> Markup {
        guard style != nil else { return self }
        var new = self
        new.storedStyle.color = color
        return new
    }

    /// 文字重新排版，左上角不動。
    func with(size: MarkupSize, in canvas: PixelSize) -> Markup {
        guard style != nil, size != storedStyle.size else { return self }
        var new = self
        new.storedStyle.size = size
        if case .text(let text) = shape {
            new.shape = .text(MarkupText(text.content, at: text.origin, size: size, canvas: canvas))
        }
        return new
    }
}

extension [Markup] {
    /// 畫的先後：馬賽克一律在最下面，其他照清單的順序。
    var inDrawingOrder: [Markup] { filter { $0.tool == .mosaic } + filter { $0.tool != .mosaic } }
}
