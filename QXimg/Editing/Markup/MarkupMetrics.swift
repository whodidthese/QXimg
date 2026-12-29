import CoreGraphics

/// 八種顏色。以 sRGB 的固定數值定義，不跟著系統的深淺色外觀變。
enum MarkupColor: String, CaseIterable, Sendable {
    case red, orange, yellow, green, blue, purple, black, white

    /// 0xRRGGBB。
    var hex: Int {
        switch self {
        case .red: 0xFF3B30
        case .orange: 0xFF9500
        case .yellow: 0xFFCC00
        case .green: 0x34C759
        case .blue: 0x007AFF
        case .purple: 0xAF52DE
        case .black: 0x000000
        case .white: 0xFFFFFF
        }
    }

    /// sRGB 的顏色。畫進別的色彩空間時由 CoreGraphics 換算。
    func cgColor(opacity: Double = 1) -> CGColor {
        CGColor(srgbRed: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255, alpha: opacity)
    }
}

enum MarkupSize: String, CaseIterable, Sendable {
    case small, medium, large
}

struct MarkupStyle: Hashable, Sendable {
    var color = MarkupColor.red
    var size = MarkupSize.medium
}

/// 由整張圖的長邊算出的粗細、字級與格子，單位是像素。
///
/// 旋轉不改變長邊，所以用旋轉前或旋轉後的尺寸都一樣；**不可以用裁切之後的尺寸**。
struct MarkupMetrics: Sendable {
    static let highlighterOpacity = 0.4

    let longSide: Int

    init(canvas: PixelSize) { longSide = canvas.longSide }

    func lineWidth(_ size: MarkupSize) -> Int {
        switch size {
        case .small: divided(by: 800, atLeast: 1)
        case .medium: divided(by: 400, atLeast: 2)
        case .large: divided(by: 200, atLeast: 4)
        }
    }

    func highlighterWidth(_ size: MarkupSize) -> Int { 4 * lineWidth(size) }

    func fontSize(_ size: MarkupSize) -> Int {
        switch size {
        case .small: divided(by: 72, atLeast: 10)
        case .medium: divided(by: 48, atLeast: 14)
        case .large: divided(by: 32, atLeast: 20)
        }
    }

    /// 馬賽克格子的邊長。
    var mosaicCell: Int { divided(by: 64, atLeast: 8) }

    /// 取最接近的整數，剛好一半時進位。
    private func divided(by divisor: Int, atLeast minimum: Int) -> Int { max(minimum, (2 * longSide + divisor) / (2 * divisor)) }
}
