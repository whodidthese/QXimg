import CoreGraphics

/// 點擊判定。點是圖片的像素；`scale` 是圖片一個像素在畫面上是多少點，距離的容許值在畫面上固定。
extension [Markup] {
    /// 點到哪一個物件：最上面的優先，馬賽克在所有其他標記下面。
    func hit(at point: CGPoint, scale: Double, canvas: PixelSize) -> Markup? {
        reversed().first { $0.tool != .mosaic && $0.contains(point, scale: scale, canvas: canvas) }
            ?? reversed().first { $0.tool == .mosaic && $0.contains(point, scale: scale, canvas: canvas) }
    }
}

extension Markup {
    /// 離線條的邊緣多少點以內算點到。
    static let hitTolerance = 6.0

    /// 線條類看離畫出來的線多遠（矩形與橢圓只有外框）；文字與馬賽克整個範圍都算。
    func contains(_ point: CGPoint, scale: Double, canvas: PixelSize) -> Bool {
        let frame = frame, width = lineWidth(in: canvas)
        let reach = width / 2 + Self.hitTolerance / max(scale, 1e-9)
        func isNear(_ rect: CGRect, _ reach: Double) -> Bool {
            point.x >= rect.minX - reach && point.x <= rect.maxX + reach && point.y >= rect.minY - reach && point.y <= rect.maxY + reach
        }
        switch shape {
        case .text, .mosaic:
            return isNear(frame, 0)
        case .line(let from, let to):
            return Self.distance(from: point, toSegment: from.cgPoint, to.cgPoint) <= reach
        case .arrow(let from, let to):
            let arrow = ArrowGeometry(from: from.cgPoint, to: to.cgPoint, lineWidth: width)
            if let shaft = arrow.shaftEnd, Self.distance(from: point, toSegment: from.cgPoint, shaft) <= reach { return true }
            return arrow.headContains(point) || (0..<3).contains {
                Self.distance(from: point, toSegment: arrow.head[$0], arrow.head[($0 + 1) % 3]) <= reach - width / 2
            }
        case .rectangle:
            guard isNear(frame, reach) else { return false }
            let inner = frame.insetBy(dx: reach, dy: reach)
            return inner.isNull || inner.width <= 0 || inner.height <= 0 || !(point.x > inner.minX && point.x < inner.maxX
                && point.y > inner.minY && point.y < inner.maxY)
        case .ellipse:
            return isNear(frame, reach) && Self.distance(from: point, toEllipseIn: frame) <= reach
        case .pen(let points), .highlighter(let points):
            // 先用原本的點粗略過濾，大部分的點擊不必算出曲線。
            guard StrokeCurve.mayPass(points, near: point, reach: reach, lineWidth: width) else { return false }
            return StrokeCurve.segments(points, lineWidth: width).contains { segment in
                guard isNear(segment.bounds, reach) else { return false }
                var last = segment.start
                return (1...8).contains {
                    let next = segment.point(at: Double($0) / 8)
                    defer { last = next }
                    return Self.distance(from: point, toSegment: last, next) <= reach
                }
            }
        }
    }

    static func distance(from point: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y, square = dx * dx + dy * dy
        let t = square == 0 ? 0 : min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / square, 0), 1)
        return hypot(point.x - a.x - t * dx, point.y - a.y - t * dy)
    }

    /// 到橢圓線上最近的距離。用曲率中心逐步逼近，幾次就收斂，很扁的橢圓也穩定。
    static func distance(from point: CGPoint, toEllipseIn rect: CGRect) -> Double {
        let a = rect.width / 2, b = rect.height / 2
        let x = abs(point.x - rect.midX), y = abs(point.y - rect.midY)
        guard a > 0, b > 0 else { return hypot(max(x - a, 0), max(y - b, 0)) }
        var cosine = 0.5.squareRoot(), sine = cosine
        for _ in 0..<6 {
            let centerX = (a * a - b * b) * cosine * cosine * cosine / a, centerY = (b * b - a * a) * sine * sine * sine / b
            let radius = hypot(a * cosine - centerX, b * sine - centerY)
            let dx = x - centerX, dy = y - centerY, length = hypot(dx, dy)
            guard length > 0 else { break }
            cosine = min(max((dx * radius / length + centerX) / a, 0), 1)
            sine = min(max((dy * radius / length + centerY) / b, 0), 1)
            let total = hypot(cosine, sine)
            guard total > 0 else { break }
            cosine /= total
            sine /= total
        }
        return hypot(a * cosine - x, b * sine - y)
    }

    /// 點到選取物件的哪一個控制點，都不是時是 `nil`。角優先於邊。
    ///
    /// 物件在畫面上很小時感應範圍跟著縮小：線條中間至少留三分之一、每一邊至少留四分之一可以按住移動。
    func handle(at point: CGPoint, scale: Double, radius: Double = MarkupHandle.hitRadius) -> MarkupHandle? {
        let reach = radius / max(scale, 1e-9)
        switch shape {
        case .arrow(let from, let to), .line(let from, let to):
            let dx = to.x - from.x, dy = to.y - from.y, length = hypot(dx, dy)
            guard length > 0 else { return nil }
            let along = ((point.x - from.x) * dx + (point.y - from.y) * dy) / length
            let inner = min(reach, length / 3)
            if hypot(point.x - to.x, point.y - to.y) <= reach, along >= length - inner { return .end }
            if hypot(point.x - from.x, point.y - from.y) <= reach, along <= inner { return .start }
            return nil
        case .rectangle, .ellipse, .mosaic:
            let frame = frame
            func reaches(_ value: Double, _ start: Double, _ length: Double, _ side: Int) -> Bool {
                let inner = min(reach, length / 4)
                return switch side {
                case -1: value >= start - reach && value <= start + inner
                case 1: value >= start + length - inner && value <= start + length + reach
                default: abs(value - start - length / 2) <= min(reach, length / 8)
                }
            }
            let handles = CropHandle.allCases.filter(\.isCorner) + CropHandle.allCases.filter { !$0.isCorner }
            return handles.first {
                reaches(point.x, frame.minX, frame.width, $0.horizontal) && reaches(point.y, frame.minY, frame.height, $0.vertical)
            }.map { .box($0) }
        case .pen, .highlighter, .text:
            return nil
        }
    }
}
