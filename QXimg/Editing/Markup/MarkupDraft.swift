import CoreGraphics
import Foundation

/// 正在畫的一筆：按下時建立，移動時更新，放開時用 `finished(scale:)` 取得要加進去的物件。文字不走這裡，用 `Markup.text`。
struct MarkupDraft: Sendable {
    /// 在畫面上拖不到這麼多點就放開時，不建立物件。
    static let minimumDrag = 3.0

    let tool: MarkupTool
    let start: MarkupPoint
    let style: MarkupStyle
    let canvas: PixelSize
    private let id = UUID()
    private let lineWidth: Double
    private(set) var current: MarkupPoint
    private var isConstrained = false
    /// 指標經過的點，已經精簡。按著 Shift 時也照記，放開 Shift 就回到畫過的線。
    private var points: [MarkupPoint]
    /// 離起點最遠到過哪裡（像素）。畫一圈回到起點也算有畫。
    private var farthest = 0.0

    /// 起點不在圖片內，或工具是文字時是 `nil`。
    init?(tool: MarkupTool, at start: CGPoint, style: MarkupStyle, canvas: PixelSize) {
        guard tool != .text, start.x >= 0, start.y >= 0, start.x <= Double(canvas.width), start.y <= Double(canvas.height) else { return nil }
        self.tool = tool
        self.start = MarkupPoint(start)
        self.style = style
        self.canvas = canvas
        let metrics = MarkupMetrics(canvas: canvas)
        lineWidth = Double(tool == .highlighter ? metrics.highlighterWidth(style.size) : metrics.lineWidth(style.size))
        current = self.start
        points = [self.start]
    }

    /// 指標移到新的位置（圖片的像素，超出圖片時停在邊界）。Shift 按下或放開而指標沒動時，用同一個位置再呼叫一次。
    mutating func move(to point: CGPoint, shift: Bool) {
        current = MarkupGeometry.clamped(point, in: canvas)
        isConstrained = shift
        farthest = max(farthest, hypot(current.x - start.x, current.y - start.y))
        if tool == .pen || tool == .highlighter { StrokeCurve.append(current, to: &points, lineWidth: lineWidth) }
    }

    /// 目前的樣子，識別在整個拖曳期間都相同。還沒有離開起點時是 `nil`。
    var markup: Markup? {
        let shape: MarkupShape
        switch tool {
        case .arrow, .line:
            let end = isConstrained ? MarkupGeometry.lockedTo45Degrees(from: start, to: current, in: canvas) : current
            guard end != start else { return nil }
            shape = tool == .arrow ? .arrow(from: start, to: end) : .line(from: start, to: end)
        case .rectangle, .ellipse:
            guard current != start else { return nil }
            let rect = MarkupRect(MarkupGeometry.box(anchor: start.cgPoint, pointer: current.cgPoint, square: isConstrained, in: canvas))
            shape = tool == .rectangle ? .rectangle(rect) : .ellipse(rect)
        case .mosaic:
            guard current != start else { return nil }
            // 碰到的像素都算在內。
            func outward(_ start: Double, _ current: Double) -> (Double, Double) {
                current >= start ? (start.rounded(.down), current.rounded(.up)) : (start.rounded(.up), current.rounded(.down))
            }
            let (x0, x1) = outward(start.x, current.x), (y0, y1) = outward(start.y, current.y)
            shape = .mosaic(MarkupGeometry.pixels(MarkupGeometry.box(anchor: CGPoint(x: x0, y: y0), pointer: CGPoint(x: x1, y: y1),
                                                                     square: isConstrained, in: canvas)))
        case .pen, .highlighter:
            let points = isConstrained ? [start, current] : points
            guard points.count >= 2, points[0] != points[1] || points.count > 2 else { return nil }
            shape = tool == .pen ? .pen(points) : .highlighter(points)
        case .text:
            return nil
        }
        return Markup(id: id, shape: shape, style: style)
    }

    /// 放開時的結果。在畫面上拖得太短時是 `nil`。
    ///
    /// - Parameter scale: 圖片一個像素在畫面上是多少點。
    func finished(scale: Double) -> Markup? { farthest * scale >= Self.minimumDrag ? markup : nil }
}

extension Markup {
    /// 文字物件。沒有看得到的字（空的，或只有空白與換行）時是 `nil`。
    ///
    /// - Parameter origin: 第一行的左上角，限制在圖片內。
    static func text(_ content: String, at origin: CGPoint, style: MarkupStyle, canvas: PixelSize) -> Markup? {
        guard MarkupText.isVisible(content) else { return nil }
        return Markup(shape: .text(MarkupText(content, at: MarkupGeometry.clamped(origin, in: canvas), size: style.size, canvas: canvas)),
                      style: style)
    }
}

extension MarkupText {
    static func isVisible(_ content: String) -> Bool { content.contains { !$0.isWhitespace } }
}

/// 建立與調整共用的計算，結果一定在圖片內。
enum MarkupGeometry {
    static func clamped(_ point: CGPoint, in canvas: PixelSize) -> MarkupPoint {
        func limit(_ value: Double, _ side: Int) -> Double { value.isNaN ? 0 : min(max(value, 0), Double(side)) }
        return MarkupPoint(x: limit(point.x, canvas.width), y: limit(point.y, canvas.height))
    }

    /// 方向鎖在 45 度的倍數。斜的時候兩個方向取平均，再縮到放得進圖片。
    static func lockedTo45Degrees(from start: MarkupPoint, to end: MarkupPoint, in canvas: PixelSize) -> MarkupPoint {
        let dx = end.x - start.x, dy = end.y - start.y
        // 22.5 度的正切。
        let limit = 0.41421356237309503
        if abs(dy) <= abs(dx) * limit { return MarkupPoint(x: end.x, y: start.y) }
        if abs(dx) <= abs(dy) * limit { return MarkupPoint(x: start.x, y: end.y) }
        let length = min((abs(dx) + abs(dy)) / 2, dx > 0 ? Double(canvas.width) - start.x : start.x,
                         dy > 0 ? Double(canvas.height) - start.y : start.y)
        return MarkupPoint(x: start.x + (dx > 0 ? length : -length), y: start.y + (dy > 0 ? length : -length))
    }

    /// 從 `anchor` 拉到 `pointer` 的範圍，每邊至少 1 像素。兩個點都是整數時結果也是整數。
    static func box(anchor: CGPoint, pointer: CGPoint, square: Bool, in canvas: PixelSize) -> CGRect {
        let width = Double(canvas.width), height = Double(canvas.height)
        var dx = pointer.x - anchor.x, dy = pointer.y - anchor.y
        if square {
            // 沒有移動的方向，往空間大的那一邊長。
            let right = dx > 0 || dx == 0 && anchor.x <= width / 2, down = dy > 0 || dy == 0 && anchor.y <= height / 2
            let side = min(max(abs(dx), abs(dy)), right ? width - anchor.x : anchor.x, down ? height - anchor.y : anchor.y)
            dx = right ? side : -side
            dy = down ? side : -side
        }
        let (x, w) = span(anchor.x, dx, width), (y, h) = span(anchor.y, dy, height)
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// 起點與長度（可以是負的）變成範圍：至少 1 像素，超出圖片就推回來。
    static func span(_ start: Double, _ length: Double, _ limit: Double) -> (Double, Double) {
        let size = min(max(abs(length), 1), limit)
        return (min(max(length < 0 ? start - size : start, 0), limit - size), size)
    }

    static func pixels(_ rect: CGRect) -> CropRect {
        CropRect(x: Int(rect.minX.rounded()), y: Int(rect.minY.rounded()), width: Int(rect.width.rounded()), height: Int(rect.height.rounded()))
    }
}
