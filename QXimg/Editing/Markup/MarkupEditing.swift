import CoreGraphics

/// 選取的物件上可以拖的點。
enum MarkupHandle: Hashable, Sendable {
    /// 箭頭與直線的起點（尾端）與終點。
    case start, end
    /// 矩形、橢圓、馬賽克的四角與四邊。
    case box(CropHandle)

    /// 控制點中心到感應範圍邊緣的距離（點），和裁切框相同。
    static let hitRadius = CropOverlayGeometry.hitRadius
}

// 修改都對**按下時**的物件呼叫，位移是從按下到現在的總和（圖片的像素），不要接在上一次的結果後面。
extension Markup {
    /// 控制點與中心的位置（像素）。手繪筆、螢光筆、文字沒有控制點。
    var handles: [(handle: MarkupHandle, position: CGPoint)] {
        switch shape {
        case .arrow(let from, let to), .line(let from, let to): [(.start, from.cgPoint), (.end, to.cgPoint)]
        case .rectangle, .ellipse, .mosaic:
            CropHandle.allCases.map { (.box($0), Self.position(of: $0, on: frame)) }
        case .pen, .highlighter, .text: []
        }
    }

    private static func position(of handle: CropHandle, on frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + frame.width * Double(handle.horizontal + 1) / 2, y: frame.minY + frame.height * Double(handle.vertical + 1) / 2)
    }

    /// 移動。留在圖片內，碰到邊界就停。文字放不下時只有左上角留在圖片內。
    func moved(by translation: CGSize, in canvas: PixelSize) -> Markup {
        guard translation != .zero else { return self }
        let frame = frame
        var isText = false
        if case .text = shape { isText = true }
        func limited(_ delta: Double, _ start: Double, _ length: Double, _ side: Int) -> Double {
            let room = isText && length > Double(side) ? Double(side) : Double(side) - length
            return (delta.isNaN ? start : min(max(start + delta, 0), room)) - start
        }
        // 位移也對齊到刻度，每個點移動的距離才完全相同。
        let dx = MarkupPoint.snapped(limited(translation.width, frame.minX, frame.width, canvas.width))
        let dy = MarkupPoint.snapped(limited(translation.height, frame.minY, frame.height, canvas.height))
        let delta = CGSize(width: dx, height: dy)
        var new = self
        new.shape = switch shape {
        case .arrow(let a, let b): .arrow(from: a.offset(by: delta), to: b.offset(by: delta))
        case .line(let a, let b): .line(from: a.offset(by: delta), to: b.offset(by: delta))
        case .rectangle(let rect): .rectangle(MarkupRect(rect.min.offset(by: delta), rect.max.offset(by: delta)))
        case .ellipse(let rect): .ellipse(MarkupRect(rect.min.offset(by: delta), rect.max.offset(by: delta)))
        case .pen(let points): .pen(points.map { $0.offset(by: delta) })
        case .highlighter(let points): .highlighter(points.map { $0.offset(by: delta) })
        case .text(let text): .text(text.moved(to: text.origin.offset(by: delta)))
        case .mosaic(let rect):
            .mosaic(CropRect(x: rect.x + Int(dx.rounded()), y: rect.y + Int(dy.rounded()), width: rect.width, height: rect.height))
        }
        return new
    }

    /// 拖控制點。物件沒有這個控制點時不變。
    func resized(_ handle: MarkupHandle, by translation: CGSize, shift: Bool, in canvas: PixelSize) -> Markup {
        var new = self
        switch (shape, handle) {
        case (.arrow(let from, let to), .start):
            new.shape = .arrow(from: Self.endpoint(from, other: to, translation, shift, canvas), to: to)
        case (.arrow(let from, let to), .end):
            new.shape = .arrow(from: from, to: Self.endpoint(to, other: from, translation, shift, canvas))
        case (.line(let from, let to), .start):
            new.shape = .line(from: Self.endpoint(from, other: to, translation, shift, canvas), to: to)
        case (.line(let from, let to), .end):
            new.shape = .line(from: from, to: Self.endpoint(to, other: from, translation, shift, canvas))
        case (.rectangle(let rect), .box(let handle)):
            new.shape = .rectangle(MarkupRect(Self.box(rect.cgRect, handle, translation, shift, canvas, wholePixels: false)))
        case (.ellipse(let rect), .box(let handle)):
            new.shape = .ellipse(MarkupRect(Self.box(rect.cgRect, handle, translation, shift, canvas, wholePixels: false)))
        case (.mosaic(let rect), .box(let handle)):
            new.shape = .mosaic(MarkupGeometry.pixels(Self.box(rect.cgRect, handle, translation, shift, canvas, wholePixels: true)))
        default: break
        }
        return new
    }

    private static func endpoint(_ point: MarkupPoint, other: MarkupPoint, _ translation: CGSize, _ shift: Bool, _ canvas: PixelSize) -> MarkupPoint {
        var new = MarkupGeometry.clamped(CGPoint(x: point.x + translation.width, y: point.y + translation.height), in: canvas)
        if shift { new = MarkupGeometry.lockedTo45Degrees(from: other, to: new, in: canvas) }
        guard new == other else { return new }
        // 兩端疊在一起就看不到、也點不到了，沿著原本的方向留 1 像素。
        let dx = point.x - other.x, dy = point.y - other.y, length = hypot(dx, dy)
        return length <= 1 ? point : MarkupPoint(x: other.x + dx / length, y: other.y + dy / length)
    }

    private static func box(_ rect: CGRect, _ handle: CropHandle, _ translation: CGSize, _ square: Bool, _ canvas: PixelSize,
                            wholePixels: Bool) -> CGRect {
        let grabbed = position(of: handle, on: rect)
        var pointer = MarkupGeometry.clamped(CGPoint(x: grabbed.x + translation.width, y: grabbed.y + translation.height), in: canvas).cgPoint
        if wholePixels { pointer = CGPoint(x: pointer.x.rounded(), y: pointer.y.rounded()) }
        // 對面那一邊不動。
        let anchor = CGPoint(x: handle.horizontal < 0 ? rect.maxX : rect.minX, y: handle.vertical < 0 ? rect.maxY : rect.minY)
        if handle.isCorner { return MarkupGeometry.box(anchor: anchor, pointer: pointer, square: square, in: canvas) }

        let isHorizontal = handle.horizontal != 0
        let along = isHorizontal ? Double(canvas.width) : Double(canvas.height), across = isHorizontal ? Double(canvas.height) : Double(canvas.width)
        let start = isHorizontal ? anchor.x : anchor.y
        var length = isHorizontal ? pointer.x - anchor.x : pointer.y - anchor.y
        var (low, size) = isHorizontal ? (rect.minY, rect.height) : (rect.minX, rect.width)
        if square {
            // 另一個方向以中心對稱，所以最多長到中心到較近那一邊的兩倍。
            let center = low + size / 2
            let room = max(1, 2 * min(center, across - center))
            if abs(length) > room { length = length < 0 ? -room : room }
            size = max(abs(length), 1)
            low = center - size / 2
            if wholePixels { low = low.rounded(.down) }
            low = min(max(low, 0), across - size)
        }
        let (first, extent) = MarkupGeometry.span(start, length, along)
        return isHorizontal ? CGRect(x: first, y: low, width: extent, height: size) : CGRect(x: low, y: first, width: size, height: extent)
    }

    /// 換文字的內容，左上角不動。沒有看得到的字時是 `nil`，也就是要刪除。不是文字時不變。
    func with(text content: String, in canvas: PixelSize) -> Markup? {
        guard case .text(let text) = shape, content != text.content else { return self }
        guard MarkupText.isVisible(content) else { return nil }
        var new = self
        new.shape = .text(MarkupText(content, at: text.origin, size: storedStyle.size, canvas: canvas))
        return new
    }
}
