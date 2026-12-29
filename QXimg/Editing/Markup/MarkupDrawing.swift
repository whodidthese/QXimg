import CoreGraphics
import CoreText
import Foundation

/// 箭頭的形狀：實心三角形的頭，加上圓頭的桿子。
///
/// 頭的長與寬都是粗細的 5 倍。箭頭比頭短時只剩頭，等比例縮小到剛好那麼長。
struct ArrowGeometry {
    static let headLength = 5.0
    static let headWidth = 5.0

    /// 尖端、兩個底角。
    let head: [CGPoint]
    /// 桿子從尾端到這裡（三角形的底邊）；只剩頭時是 `nil`。
    let shaftEnd: CGPoint?
    let path: CGPath

    init(from: CGPoint, to: CGPoint, lineWidth: Double) {
        let length = hypot(to.x - from.x, to.y - from.y)
        let ux = length > 0 ? (to.x - from.x) / length : 1, uy = length > 0 ? (to.y - from.y) / length : 0
        let headLength = min(Self.headLength * lineWidth, length)
        let half = headLength * Self.headWidth / Self.headLength / 2, base = length - headLength
        /// 沿著箭頭 `along`、往右手邊 `side` 的位置。
        func point(_ along: Double, _ side: Double) -> CGPoint {
            CGPoint(x: from.x + ux * along - uy * side, y: from.y + uy * along + ux * side)
        }
        head = [to, point(base, half), point(base, -half)]
        shaftEnd = base > 0 ? point(base, 0) : nil

        // 整個箭頭是一條不重疊的外框，填色一次畫完，接縫不會有抗鋸齒的痕跡。
        let path = CGMutablePath(), radius = lineWidth / 2
        path.move(to: to)
        path.addLine(to: head[1])
        if base > 0 {
            path.addLine(to: point(base, radius))
            path.addLine(to: point(0, radius))
            // 尾端的半圓，從右手邊經過正後方到左手邊。
            let angle = atan2(ux, -uy)
            path.addRelativeArc(center: from, radius: radius, startAngle: angle, delta: .pi)
            path.addLine(to: point(base, -radius))
        }
        path.addLine(to: head[2])
        path.closeSubpath()
        self.path = path
    }

    func headContains(_ point: CGPoint) -> Bool {
        let sides = (0..<3).map { i in
            let a = head[i], b = head[(i + 1) % 3]
            return (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
        }
        return sides.allSatisfy { $0 >= 0 } || sides.allSatisfy { $0 <= 0 }
    }
}

/// 一個物件準備好的畫法：路徑與樣式。輸出與畫面都用這一份。馬賽克不是線條，沒有這個（見 `MosaicPreview`）。
///
/// 單位是圖片的像素，y 向下。
struct MarkupDrawing {
    /// 要畫的路徑。`lineWidth` 不是 `nil` 時是中心線，沿著它畫線；是 `nil` 時填滿它（箭頭與文字，用 nonzero 規則）。
    let path: CGPath
    let lineWidth: CGFloat?
    let lineCap = CGLineCap.round
    /// 矩形的角是直角，其他是圓的。
    let lineJoin: CGLineJoin
    let color: MarkupColor
    /// 整條線一次套用，所以自己重疊的地方不會加深。
    let opacity: Double
    /// 有沒有路徑畫不出來的字（表情符號）。有的時候不能只用 `path`，要用 `draw(in:)`。
    var hasColorGlyphs: Bool { !colorGlyphs.isEmpty }
    /// 畫出來的東西都在這個範圍裡。文字的筆畫可能超出外框。
    let bounds: CGRect

    /// 表情符號，不能變成路徑。位置是基線的起點。
    private struct ColorGlyphs {
        let font: CTFont
        let glyphs: [CGGlyph]
        let positions: [CGPoint]
        let baseline: CGPoint
    }

    private let colorGlyphs: [ColorGlyphs]
    /// 有東西的範圍分成小塊，用來略過沒有畫到的地方。
    private let pieces: [CGRect]

    init?(_ markup: Markup, canvas: PixelSize) {
        let width = markup.lineWidth(in: canvas)
        var pieces: [CGRect] = [], colorGlyphs: [ColorGlyphs] = []
        var lineWidth: CGFloat? = width, lineJoin = CGLineJoin.round
        func box(_ a: CGPoint, _ b: CGPoint) -> CGRect { CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)) }
        /// 斜線的外框很大，切成幾段。
        func split(_ a: CGPoint, _ b: CGPoint) -> [CGRect] {
            let points = (0...16).map { CGPoint(x: a.x + (b.x - a.x) * Double($0) / 16, y: a.y + (b.y - a.y) * Double($0) / 16) }
            return zip(points, points.dropFirst()).map(box)
        }
        switch markup.shape {
        case .mosaic:
            return nil
        case .line(let from, let to):
            let line = CGMutablePath()
            line.move(to: from.cgPoint)
            line.addLine(to: to.cgPoint)
            path = line
            pieces = split(from.cgPoint, to.cgPoint)
        case .arrow(let from, let to):
            let arrow = ArrowGeometry(from: from.cgPoint, to: to.cgPoint, lineWidth: width)
            path = arrow.path
            lineWidth = nil
            pieces = split(from.cgPoint, to.cgPoint) + [box(arrow.head[0], arrow.head[1]).union(box(arrow.head[0], arrow.head[2]))]
        case .rectangle(let rect):
            let frame = rect.cgRect
            path = CGPath(rect: frame, transform: nil)
            lineJoin = .miter
            let corners = [CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY),
                           CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.maxY)]
            pieces = (0..<4).map { box(corners[$0], corners[($0 + 1) % 4]) }
        case .ellipse(let rect):
            let frame = rect.cgRect
            path = CGPath(ellipseIn: frame, transform: nil)
            // 四個頂點都在分段的端點上，每一段的外框就是兩個端點的外框。
            let points = (0...32).map { i in
                let angle = Double(i) * .pi / 16
                return CGPoint(x: frame.midX + frame.width / 2 * cos(angle), y: frame.midY + frame.height / 2 * sin(angle))
            }
            pieces = zip(points, points.dropFirst()).map(box)
        case .pen(let points), .highlighter(let points):
            path = StrokeCurve.path(points, lineWidth: width)
            let segments = StrokeCurve.segments(points, lineWidth: width)
            pieces = stride(from: 0, to: segments.count, by: 16).map { start in
                segments[start..<min(start + 16, segments.count)].reduce(CGRect.null) { $0.union($1.bounds) }
            }
        case .text(let text):
            let layout = MarkupTextLayout(text.content, fontSize: MarkupMetrics(canvas: canvas).fontSize(markup.storedStyle.size))
            (path, colorGlyphs, pieces) = Self.outlines(of: layout, at: text.origin.cgPoint)
            lineWidth = nil
        }
        // 半條線的粗細，再多留抗鋸齒的一個像素。
        let margin = width / 2 + 1
        self.pieces = pieces.map { $0.insetBy(dx: -margin, dy: -margin) }
        bounds = self.pieces.reduce(CGRect.null) { $0.union($1) }
        self.lineWidth = lineWidth
        self.lineJoin = lineJoin
        self.colorGlyphs = colorGlyphs
        color = markup.storedStyle.color
        opacity = markup.tool == .highlighter ? MarkupMetrics.highlighterOpacity : 1
    }

    /// 字用筆畫的路徑畫，不用系統的文字繪製：後者會依畫面調整筆畫的粗細與位置，兩邊就不一樣。
    private static func outlines(of layout: MarkupTextLayout, at origin: CGPoint) -> (CGPath, [ColorGlyphs], [CGRect]) {
        let path = CGMutablePath()
        var colorGlyphs: [ColorGlyphs] = [], pieces: [CGRect] = []
        for line in layout.lines {
            let baseline = CGPoint(x: origin.x, y: origin.y + line.baseline)
            for run in CTLineGetGlyphRuns(line.line) as! [CTRun] {
                let count = CTRunGetGlyphCount(run)
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard count > 0, let value = attributes[kCTFontAttributeName] else { continue }
                let font = value as! CTFont
                var glyphs = [CGGlyph](repeating: 0, count: count), positions = [CGPoint](repeating: .zero, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                if CTFontGetSymbolicTraits(font).contains(.traitColorGlyphs) {
                    colorGlyphs.append(ColorGlyphs(font: font, glyphs: glyphs, positions: positions, baseline: baseline))
                    var boxes = [CGRect](repeating: .zero, count: count)
                    CTFontGetBoundingRectsForGlyphs(font, .default, glyphs, &boxes, count)
                    for (box, position) in zip(boxes, positions) where !box.isEmpty {
                        // 點陣的表情符號可能比回報的範圍大一點。
                        pieces.append(CGRect(x: baseline.x + position.x + box.minX, y: baseline.y - position.y - box.maxY,
                                             width: box.width, height: box.height).insetBy(dx: -box.width / 4, dy: -box.height / 4))
                    }
                    continue
                }
                for (glyph, position) in zip(glyphs, positions) {
                    // 字的座標是 y 向上。
                    var transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: baseline.x + position.x, ty: baseline.y - position.y)
                    guard let outline = CTFontCreatePathForGlyph(font, glyph, &transform) else { continue }
                    path.addPath(outline)
                    pieces.append(outline.boundingBoxOfPath)
                }
            }
        }
        return (path, colorGlyphs, pieces.filter { !$0.isNull })
    }

    /// 這個範圍裡可能有東西。只會多報，不會漏掉。
    func touches(_ rect: CGRect) -> Bool { pieces.contains { $0.intersects(rect) } }

    /// 畫進 `context`。它的座標要是「圖片的像素、左上角為原點、y 向下」，由呼叫端先設好轉換。
    func draw(in context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.addPath(path)
        let color = color.cgColor(opacity: opacity)
        if let lineWidth {
            context.setLineWidth(lineWidth)
            context.setLineCap(lineCap)
            context.setLineJoin(lineJoin)
            context.setStrokeColor(color)
            context.strokePath()
        } else {
            context.setFillColor(color)
            context.fillPath(using: .winding)
        }
        for run in colorGlyphs {
            context.saveGState()
            context.translateBy(x: run.baseline.x, y: run.baseline.y)
            context.scaleBy(x: 1, y: -1)
            context.textMatrix = .identity
            CTFontDrawGlyphs(run.font, run.glyphs, run.positions, run.glyphs.count, context)
            context.restoreGState()
        }
    }
}

extension [Markup] {
    /// 把全部標記照上下順序畫進 `context`，馬賽克在最下面。畫面、縮圖都可以用；輸出走同一份 `MarkupDrawing`。
    ///
    /// - Parameters:
    ///   - context: 座標要是「旋轉之後的圖片像素、左上角為原點、y 向下」，由呼叫端先設好轉換。
    ///   - mosaics: 每個馬賽克算好的格子。沒有的就不畫。
    func draw(in context: CGContext, canvas: PixelSize, mosaics: [Markup.ID: MosaicPreview] = [:]) {
        for markup in inDrawingOrder {
            if case .mosaic = markup.shape {
                mosaics[markup.id]?.draw(in: context)
            } else {
                MarkupDrawing(markup, canvas: canvas)?.draw(in: context)
            }
        }
    }
}
