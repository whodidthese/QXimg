import CoreGraphics

/// 手繪筆與螢光筆的精簡與平滑。純函式。
///
/// 存下來的是指標經過的點，去掉太密的。畫的時候先把每一點往前後兩點的中間挪一點（去掉手抖與整數座標的階梯），
/// 再用 centripetal Catmull-Rom 曲線通過它們，急轉彎也不會打結。挪動的距離與去掉的點，偏離都不超過粗細的四分之一，
/// 所以畫出來的線離指標經過的點不超過粗細的一半。
enum StrokeCurve {
    /// 相鄰兩點至少相隔多少像素。
    static func spacing(lineWidth: Double) -> Double { max(lineWidth, 1) / 4 }

    /// 加一個點，時間和已經有幾個點無關。最後一點永遠是指標目前的位置：它離前一點太近時，下一個點會取代它。
    static func append(_ point: MarkupPoint, to points: inout [MarkupPoint], lineWidth: Double) {
        guard point != points.last else { return }
        if points.count >= 2 {
            let last = points[points.count - 1], fixed = points[points.count - 2]
            let dx = last.x - fixed.x, dy = last.y - fixed.y, spacing = spacing(lineWidth: lineWidth)
            if dx * dx + dy * dy < spacing * spacing {
                points[points.count - 1] = point
                return
            }
        }
        points.append(point)
    }

    /// 一段三次曲線。
    struct Segment {
        var start: CGPoint, control1: CGPoint, control2: CGPoint, end: CGPoint

        /// 曲線一定在四個點圍成的範圍裡。
        var bounds: CGRect {
            let left = min(start.x, control1.x, control2.x, end.x), right = max(start.x, control1.x, control2.x, end.x)
            let top = min(start.y, control1.y, control2.y, end.y), bottom = max(start.y, control1.y, control2.y, end.y)
            return CGRect(x: left, y: top, width: right - left, height: bottom - top)
        }

        func point(at t: Double) -> CGPoint {
            let u = 1 - t, a = u * u * u, b = 3 * u * u * t, c = 3 * u * t * t, d = t * t * t
            return CGPoint(x: a * start.x + b * control1.x + c * control2.x + d * end.x,
                           y: a * start.y + b * control1.y + c * control2.y + d * end.y)
        }
    }

    /// 只有一個點（或全部重疊）時是空的。
    static func segments(_ points: [MarkupPoint], lineWidth: Double) -> [Segment] {
        let points = smoothed(points, limit: spacing(lineWidth: lineWidth))
        guard points.count >= 2 else { return [] }
        var lengths = [Double](repeating: 0, count: points.count - 1)
        for i in 0..<lengths.count {
            let dx = points[i + 1].x - points[i].x, dy = points[i + 1].y - points[i].y
            lengths[i] = (dx * dx + dy * dy).squareRoot()
        }
        var segments: [Segment] = []
        segments.reserveCapacity(lengths.count)
        for i in 0..<lengths.count {
            let start = points[i], end = points[i + 1], length = lengths[i]
            var control1 = start, control2 = end
            if i > 0 { control1 = control(start, toward: end, length, from: points[i - 1], lengths[i - 1]) }
            if i + 2 < points.count { control2 = control(end, toward: start, length, from: points[i + 2], lengths[i + 1]) }
            segments.append(Segment(start: start, control1: control1, control2: control2, end: end))
        }
        return segments
    }

    /// 曲線可能經過 `point` 附近 `reach` 以內。只會多報，不會漏掉：控制點離端點不超過那一段長度的三分之二，
    /// 平滑再挪動每一點最多一個 `spacing`。
    static func mayPass(_ points: [MarkupPoint], near point: CGPoint, reach: Double, lineWidth: Double) -> Bool {
        let slack = reach + 4 * spacing(lineWidth: lineWidth), x = Double(point.x), y = Double(point.y)
        return points.withUnsafeBufferPointer { points in
            guard var last = points.first else { return false }
            for index in 1..<max(points.count, 1) {
                let next = points[index], width = abs(next.x - last.x), height = abs(next.y - last.y)
                let room = slack + width + height
                if abs(x - last.x) <= room, abs(y - last.y) <= room { return true }
                last = next
            }
            return false
        }
    }

    static func path(_ points: [MarkupPoint], lineWidth: Double) -> CGPath {
        let path = CGMutablePath()
        let segments = segments(points, lineWidth: lineWidth)
        guard let first = segments.first else { return path }
        path.move(to: first.start)
        for segment in segments { path.addCurve(to: segment.end, control1: segment.control1, control2: segment.control2) }
        return path
    }

    /// 頭尾不動，中間的點往前後兩點的中間挪，最多挪 `limit`。重疊的點去掉。
    private static func smoothed(_ points: [MarkupPoint], limit: Double) -> [CGPoint] {
        var result: [CGPoint] = []
        result.reserveCapacity(points.count)
        for i in 0..<points.count {
            var x = points[i].x, y = points[i].y
            if i > 0, i + 1 < points.count {
                var dx = (points[i - 1].x + points[i + 1].x - 2 * x) / 4, dy = (points[i - 1].y + points[i + 1].y - 2 * y) / 4
                let length = (dx * dx + dy * dy).squareRoot()
                if length > limit { dx *= limit / length; dy *= limit / length }
                x += dx
                y += dy
            }
            if let last = result.last, last.x == x, last.y == y { continue }
            result.append(CGPoint(x: x, y: y))
        }
        return result
    }

    /// centripetal Catmull-Rom 換成貝茲曲線時，`point` 這一端的控制點。`length` 是這一段的長度，`previous` 是前一段另一端的點。
    private static func control(_ point: CGPoint, toward next: CGPoint, _ length: Double, from previous: CGPoint, _ before: Double) -> CGPoint {
        let a = before.squareRoot(), b = length.squareRoot()
        let scale = 1 / (3 * a * (a + b)), own = 2 * before + 3 * a * b + length
        return CGPoint(x: (before * next.x - length * previous.x + own * point.x) * scale,
                       y: (before * next.y - length * previous.y + own * point.y) * scale)
    }
}
