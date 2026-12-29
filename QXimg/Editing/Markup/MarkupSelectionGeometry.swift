import CoreGraphics

/// 選取的標記在畫布上的外框與控制點。純計算，單位是點，左下角為原點。大小固定，不跟著倍率變。
struct MarkupSelectionGeometry: Equatable, Sendable {
    /// 包住畫出來的線（含粗細），對齊實體像素。
    let frame: CGRect
    /// 物件在畫面上很小時，邊上的控制點會和角落的疊在一起，就不畫。
    let handles: [CGRect]

    /// - Parameters:
    ///   - canvas: 旋轉之後的圖片像素尺寸。
    ///   - imageRect: 整張圖片在畫布上的範圍。
    init(_ markup: Markup, canvas: PixelSize, imageRect: CGRect, backingScale: Double) {
        func aligned(_ value: Double) -> Double { (value * backingScale).rounded() / backingScale }
        let scaleX = imageRect.width / Double(max(canvas.width, 1)), scaleY = imageRect.height / Double(max(canvas.height, 1))
        func x(_ pixel: Double) -> Double { imageRect.minX + pixel * scaleX }
        func y(_ pixel: Double) -> Double { imageRect.maxY - pixel * scaleY }

        let outer = markup.selectionFrame(in: canvas)
        let left = aligned(x(outer.minX)), right = aligned(x(outer.maxX)), bottom = aligned(y(outer.maxY)), top = aligned(y(outer.minY))
        frame = CGRect(x: left, y: bottom, width: right - left, height: top - bottom)

        let size = CropOverlayGeometry.handleSize, inner = markup.frame
        handles = markup.handles.compactMap { handle, position in
            if case .box(let side) = handle {
                if side.horizontal == 0, inner.width * scaleX < 3 * size { return nil }
                if side.vertical == 0, inner.height * scaleY < 3 * size { return nil }
            }
            return CGRect(x: aligned(x(position.x) - size / 2), y: aligned(y(position.y) - size / 2), width: size, height: size)
        }
    }
}

extension Markup {
    /// 拖這個控制點時的方向，給游標用。箭頭與直線看另一端在哪一邊，取八個方向裡最接近的。
    func direction(of handle: MarkupHandle) -> CropHandle {
        switch (handle, shape) {
        case (.box(let side), _): return side
        case (_, .arrow(let from, let to)), (_, .line(let from, let to)):
            let sign = handle == .end ? 1.0 : -1.0, dx = (to.x - from.x) * sign, dy = (to.y - from.y) * sign
            // 22.5 度的正切。
            let limit = 0.41421356237309503
            let horizontal = abs(dx) <= abs(dy) * limit ? 0 : dx < 0 ? -1 : 1, vertical = abs(dy) <= abs(dx) * limit ? 0 : dy < 0 ? -1 : 1
            return CropHandle.allCases.first { $0.horizontal == horizontal && $0.vertical == vertical } ?? .right
        default: return .right
        }
    }
}
