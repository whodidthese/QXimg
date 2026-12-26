import CoreGraphics

/// 裁切框在畫布上的樣子：框、變暗的範圍、三等分線與控制點。純計算，單位是點，左下角為原點。
///
/// 控制點與線的粗細固定，不跟著倍率變。
struct CropOverlayGeometry: Equatable, Sendable {
    /// 控制點的邊長。
    static let handleSize = 10.0
    /// 控制點中心到感應範圍邊緣的距離，交給 `CropDrag.hit`。
    static let hitRadius = 12.0

    /// 裁切框，對齊實體像素。
    let frame: CGRect
    /// 圖片在框外的部分，依序是左、右、下、上，彼此不重疊。只算到畫布邊緣：倍率很高時整張圖可能有幾十萬點寬。
    let shades: [CGRect]
    /// 直的兩條、橫的兩條。
    let thirds: [CGRect]
    /// 框很小時，邊上的控制點會和角落的疊在一起，就不畫。
    let handles: [CropHandle: CGRect]

    /// - Parameters:
    ///   - canvas: 旋轉之後的圖片像素尺寸。
    ///   - imageRect: 整張圖片在畫布上的範圍。
    init(crop: CropRect, canvas: PixelSize, imageRect: CGRect, viewport: CGSize, backingScale: Double) {
        func aligned(_ value: Double) -> Double { (value * backingScale).rounded() / backingScale }
        let scaleX = imageRect.width / Double(max(canvas.width, 1)), scaleY = imageRect.height / Double(max(canvas.height, 1))
        let left = aligned(imageRect.minX + Double(crop.x) * scaleX), right = aligned(imageRect.minX + Double(crop.x + crop.width) * scaleX)
        let top = aligned(imageRect.maxY - Double(crop.y) * scaleY), bottom = aligned(imageRect.maxY - Double(crop.y + crop.height) * scaleY)
        let frame = CGRect(x: left, y: bottom, width: right - left, height: top - bottom)
        self.frame = frame

        let visible = CGRect(origin: .zero, size: viewport).intersection(imageRect)
        func shade(_ x0: Double, _ x1: Double, _ y0: Double, _ y1: Double) -> CGRect {
            let x0 = max(x0, visible.minX), x1 = min(x1, visible.maxX), y0 = max(y0, visible.minY), y1 = min(y1, visible.maxY)
            return visible.isNull || x1 <= x0 || y1 <= y0 ? .zero : CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
        }
        shades = [shade(-.infinity, left, -.infinity, .infinity), shade(right, .infinity, -.infinity, .infinity),
                  shade(left, right, -.infinity, bottom), shade(left, right, top, .infinity)]

        let line = 1 / backingScale
        thirds = [1.0, 2].map { CGRect(x: aligned(left + frame.width * $0 / 3), y: bottom, width: line, height: frame.height) }
            + [1.0, 2].map { CGRect(x: left, y: aligned(bottom + frame.height * $0 / 3), width: frame.width, height: line) }

        let size = Self.handleSize
        var handles: [CropHandle: CGRect] = [:]
        for handle in CropHandle.allCases {
            if handle.horizontal == 0, frame.width < 3 * size { continue }
            if handle.vertical == 0, frame.height < 3 * size { continue }
            let x = left + frame.width * Double(handle.horizontal + 1) / 2, y = top - frame.height * Double(handle.vertical + 1) / 2
            handles[handle] = CGRect(x: aligned(x - size / 2), y: aligned(y - size / 2), width: size, height: size)
        }
        self.handles = handles
    }
}
