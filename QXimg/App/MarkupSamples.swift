#if DEBUG
import CoreGraphics

/// 截圖、自我測試與量測用的標記。
enum MarkupSamples {
    /// 八種各一個，順序和面板的工具相同。位置是圖片寬高的比例，彼此不重疊。
    static func all(in canvas: PixelSize) -> [Markup] {
        func point(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x * Double(canvas.width), y: y * Double(canvas.height)) }
        func at(_ x: Double, _ y: Double) -> MarkupPoint { MarkupPoint(point(x, y)) }
        func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> MarkupRect { MarkupRect(at(x, y), at(x + width, y + height)) }
        func wave(_ x: Double, _ y: Double) -> [MarkupPoint] { (0...40).map { at(x + Double($0) / 200, y + sin(Double($0) / 4) * 0.04) } }
        let mosaic = rect(0.67, 0.72, 0.2, 0.18).cgRect.integral
        return [
            Markup(shape: .arrow(from: at(0.08, 0.28), to: at(0.27, 0.1))),
            Markup(shape: .rectangle(rect(0.37, 0.1, 0.2, 0.18)), style: MarkupStyle(color: .blue)),
            Markup(shape: .ellipse(rect(0.67, 0.1, 0.2, 0.18)), style: MarkupStyle(color: .green, size: .large)),
            Markup(shape: .line(from: at(0.08, 0.42), to: at(0.27, 0.6)), style: MarkupStyle(color: .purple)),
            Markup(shape: .pen(wave(0.37, 0.5)), style: MarkupStyle(color: .orange)),
            Markup(shape: .highlighter(wave(0.67, 0.5)), style: MarkupStyle(color: .yellow)),
            Markup.text("QXimg 標記", at: point(0.08, 0.74), style: MarkupStyle(color: .black, size: .large), canvas: canvas),
            Markup(shape: .mosaic(CropRect(x: Int(mosaic.minX), y: Int(mosaic.minY), width: Int(mosaic.width), height: Int(mosaic.height)))),
        ].compactMap(\.self)
    }

    /// 一筆畫完整張圖、有 `count` 個點的手繪線。
    static func stroke(points count: Int, in canvas: PixelSize) -> [CGPoint] {
        (0..<count).map { index in
            let t = Double(index) / Double(max(count - 1, 1))
            return CGPoint(x: (0.1 + 0.8 * t) * Double(canvas.width), y: (0.5 + 0.35 * sin(t * 60)) * Double(canvas.height))
        }
    }
}
#endif
