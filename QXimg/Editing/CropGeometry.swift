import CoreGraphics
import Foundation

/// 裁切範圍，單位是像素，(0, 0) 在左上角。座標是「套用 EXIF 方向與旋轉之後」的圖。
struct CropRect: Hashable, Sendable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int

    var size: PixelSize { PixelSize(width: width, height: height) }
    var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }

    /// 包含兩者的最小範圍。
    func union(_ other: CropRect) -> CropRect {
        let left = min(x, other.x), top = min(y, other.y)
        return CropRect(x: left, y: top, width: max(x + width, other.x + other.width) - left, height: max(y + height, other.y + other.height) - top)
    }

    /// 圖片向右轉 90 度之後，同一塊內容的位置。`canvas` 是轉之前的圖片尺寸。
    func rotatedRight(in canvas: PixelSize) -> CropRect {
        CropRect(x: canvas.height - y - height, y: x, width: height, height: width)
    }

    /// 圖片向左轉 90 度之後，同一塊內容的位置。`canvas` 是轉之前的圖片尺寸。
    func rotatedLeft(in canvas: PixelSize) -> CropRect {
        CropRect(x: y, y: canvas.width - x - width, width: height, height: width)
    }
}

extension PixelSize {
    var swapped: PixelSize { PixelSize(width: height, height: width) }
}

/// 順時針旋轉的角度。
enum Rotation: Int, CaseIterable, Sendable {
    case none = 0, right90 = 90, half = 180, left90 = 270

    var swapsSides: Bool { self == .right90 || self == .left90 }
    var quarterTurns: Int { rawValue / 90 }

    func adding(quarterTurns: Int) -> Rotation {
        Rotation(rawValue: ((self.quarterTurns + quarterTurns) % 4 + 4) % 4 * 90)!
    }
}

enum CropRatio: String, CaseIterable, Sendable {
    case free, original
    case square = "1:1", portrait3x4 = "3:4", landscape4x3 = "4:3", portrait9x16 = "9:16", landscape16x9 = "16:9"

    /// 固定比例的寬與高。自由與原比例沒有。
    var units: PixelSize? {
        switch self {
        case .free, .original: nil
        case .square: PixelSize(width: 1, height: 1)
        case .portrait3x4: PixelSize(width: 3, height: 4)
        case .landscape4x3: PixelSize(width: 4, height: 3)
        case .portrait9x16: PixelSize(width: 9, height: 16)
        case .landscape16x9: PixelSize(width: 16, height: 9)
        }
    }

    /// 圖片轉 90 度之後對應的比例。
    var rotated: CropRatio {
        switch self {
        case .free, .original, .square: self
        case .portrait3x4: .landscape4x3
        case .landscape4x3: .portrait3x4
        case .portrait9x16: .landscape16x9
        case .landscape16x9: .portrait9x16
        }
    }
}

/// 八個控制點。
enum CropHandle: CaseIterable, Sendable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    /// 拖曳時動的是哪一邊：-1 是左，1 是右，0 是水平方向不動。
    var horizontal: Int {
        switch self {
        case .topLeft, .left, .bottomLeft: -1
        case .topRight, .right, .bottomRight: 1
        case .top, .bottom: 0
        }
    }

    /// -1 是上，1 是下，0 是垂直方向不動。
    var vertical: Int {
        switch self {
        case .topLeft, .top, .topRight: -1
        case .bottomLeft, .bottom, .bottomRight: 1
        case .left, .right: 0
        }
    }

    var isCorner: Bool { horizontal != 0 && vertical != 0 }

    /// 控制點的中心，單位是圖片的像素。
    func position(on crop: CropRect) -> CGPoint {
        CGPoint(x: Double(crop.x) + Double(crop.width) * Double(horizontal + 1) / 2,
                y: Double(crop.y) + Double(crop.height) * Double(vertical + 1) / 2)
    }
}

/// 一次拖曳在調整什麼。
enum CropDrag: Hashable, Sendable {
    case move
    case resize(CropHandle)

    /// 這個位置點到了什麼；都不是時回傳 `nil`（畫布改做平移）。
    ///
    /// 控制點在畫面上的大小固定。框很小時，每個控制點往框內最多佔三分之一，中間一定留得下可以移動的範圍，
    /// 控制點彼此也不會重疊；往框外的範圍不變。
    ///
    /// - Parameters:
    ///   - point: 畫面座標，以圖片的左上角為原點、y 向下。
    ///   - scale: 圖片一個像素在畫面上是多少點。
    ///   - radius: 控制點中心到感應範圍邊緣的距離，單位是點。
    static func hit(at point: CGPoint, crop: CropRect, scale: Double, radius: Double) -> CropDrag? {
        let frame = CGRect(x: Double(crop.x) * scale, y: Double(crop.y) * scale,
                           width: Double(crop.width) * scale, height: Double(crop.height) * scale)
        // 角落優先於邊。
        for handle in CropHandle.allCases.filter(\.isCorner) + CropHandle.allCases.filter({ !$0.isCorner })
        where reaches(point.x, frame.minX, frame.width, side: handle.horizontal, radius: radius)
            && reaches(point.y, frame.minY, frame.height, side: handle.vertical, radius: radius) {
            return .resize(handle)
        }
        return point.x >= frame.minX && point.x <= frame.maxX && point.y >= frame.minY && point.y <= frame.maxY ? .move : nil
    }

    private static func reaches(_ value: Double, _ start: Double, _ length: Double, side: Int, radius: Double) -> Bool {
        let inner = min(radius, length / 3)
        return switch side {
        case -1: value >= start - radius && value <= start + inner
        case 1: value >= start + length - inner && value <= start + length + radius
        default: abs(value - start - length / 2) <= min(radius, length / 2)
        }
    }
}

/// 某個比例在某張圖上可以用的所有框的大小，由小到大編號。相鄰的兩個只差一個單位。
struct CropSizes {
    /// 每邊最小的像素。圖片比這個小時以圖片為限。
    static let minimumSide = 16

    private enum Rule {
        /// 編號是比例的倍數。
        case multiples(of: PixelSize)
        /// 編號是長邊的長度，短邊取最接近的整數。
        case proportional(to: PixelSize)
        /// 圖片連一個單位都放不下，只有一種大小。
        case single(PixelSize)
    }

    private let rule: Rule
    let steps: ClosedRange<Int>
    /// 編號加一時，寬與高平均增加多少。
    let unitWidth: Double
    let unitHeight: Double

    /// 自由比例沒有這份清單，回傳 `nil`。
    init?(ratio: CropRatio, canvas: PixelSize) {
        if ratio == .free { return nil }
        guard let units = ratio.units else {
            let long = canvas.longSide, short = min(canvas.width, canvas.height)
            rule = .proportional(to: canvas)
            let minimumShort = min(Self.minimumSide, short)
            // 短邊取整後剛好到最小值的長邊。先用估的，再往上找到第一個符合的。
            var low = min(long, max(min(Self.minimumSide, long), (2 * minimumShort - 1) * long / (2 * short)))
            while low < long, Self.scaled(low, short, long) < minimumShort { low += 1 }
            steps = low...long
            unitWidth = Double(canvas.width) / Double(long)
            unitHeight = Double(canvas.height) / Double(long)
            return
        }
        let most = min(canvas.width / units.width, canvas.height / units.height)
        guard most >= 1 else {
            let isWide = canvas.width * units.height > canvas.height * units.width
            let size = isWide
                ? PixelSize(width: max(1, Self.scaled(canvas.height, units.width, units.height)), height: canvas.height)
                : PixelSize(width: canvas.width, height: max(1, Self.scaled(canvas.width, units.height, units.width)))
            rule = .single(size)
            steps = 1...1
            unitWidth = Double(size.width)
            unitHeight = Double(size.height)
            return
        }
        let short = min(units.width, units.height)
        rule = .multiples(of: units)
        steps = min(most, (Self.minimumSide + short - 1) / short)...most
        unitWidth = Double(units.width)
        unitHeight = Double(units.height)
    }

    func size(_ step: Int) -> PixelSize {
        switch rule {
        case .multiples(let units): PixelSize(width: units.width * step, height: units.height * step)
        case .proportional(let canvas):
            canvas.width >= canvas.height
                ? PixelSize(width: step, height: max(1, Self.scaled(step, canvas.height, canvas.width)))
                : PixelSize(width: max(1, Self.scaled(step, canvas.width, canvas.height)), height: step)
        case .single(let size): size
        }
    }

    /// 最接近 `step` 而且放得進 `width` × `height` 的大小。連最小的都放不下時仍回傳最小的。
    func size(nearest step: Double, width: Int, height: Int) -> PixelSize {
        let largest = min(Double(width) / unitWidth, Double(height) / unitHeight).rounded(.up) + 1
        var index = Int(min(max(step.isNaN ? 0 : step.rounded(), Double(steps.lowerBound)),
                            Double(steps.upperBound), max(largest, Double(steps.lowerBound))))
        while index > steps.lowerBound, size(index).width > width || size(index).height > height { index -= 1 }
        return size(index)
    }

    /// `value × numerator ÷ denominator`，四捨五入。
    private static func scaled(_ value: Int, _ numerator: Int, _ denominator: Int) -> Int {
        (2 * value * numerator + denominator) / (2 * denominator)
    }
}
