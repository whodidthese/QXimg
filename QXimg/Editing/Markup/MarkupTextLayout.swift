import CoreGraphics
import CoreText
import Foundation

/// 文字的排版：系統字體的粗體、靠左、只在換行字元換行。缺的字由系統找替代字體。
///
/// 單位一律是圖片的像素。系統字體在不同字級的字距不同，**畫在畫面上時要把整個結果縮放，不要換成畫面上的字級重排**，
/// 否則寬度會和輸出對不上。
struct MarkupTextLayout {
    struct Line {
        let text: String
        /// 這一行的上緣，從外框的上緣算起。
        let top: Double
        /// 基線的位置，從外框的上緣算起。
        let baseline: Double
        /// 包含行尾的空白。
        let width: Double
        let line: CTLine
    }

    let font: CTFont
    let lines: [Line]
    /// 每一行一樣高，和裡面有沒有替代字體、表情符號無關。
    let lineHeight: Double
    /// 外框的大小：最寬的一行 × 行數。空字串的寬度是 0、高度是一行。
    let size: CGSize

    init(_ content: String, fontSize: Int) {
        font = Self.font(size: fontSize)
        let ascent = CTFontGetAscent(font), height = ascent + CTFontGetDescent(font) + CTFontGetLeading(font)
        let attributes = [kCTFontAttributeName: font, kCTForegroundColorFromContextAttributeName: true] as CFDictionary
        // "\r\n" 在 Swift 是一個字元，算一次換行。
        lines = content.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated().map { index, text in
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, String(text) as CFString, attributes))
            return Line(text: String(text), top: Double(index) * height, baseline: Double(index) * height + ascent,
                        width: CTLineGetTypographicBounds(line, nil, nil, nil), line: line)
        }
        lineHeight = height
        func snapped(_ value: Double) -> Double { (value * 128).rounded(.up) / 128 }
        size = CGSize(width: snapped(lines.map(\.width).max() ?? 0), height: snapped(Double(lines.count) * height))
    }

    /// 系統字體的粗體，和 `NSFont.boldSystemFont(ofSize:)` 相同，可以直接轉成 `NSFont` 給輸入框用。
    static func font(size: Int) -> CTFont {
        CTFontCreateUIFontForLanguage(.emphasizedSystem, Double(size), nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, Double(size), nil)
    }
}

extension MarkupText {
    /// 排版並算出外框的大小。
    init(_ content: String, at origin: MarkupPoint, size: MarkupSize, canvas: PixelSize) {
        self.init(content: content, origin: origin,
                  size: MarkupTextLayout(content, fontSize: MarkupMetrics(canvas: canvas).fontSize(size)).size)
    }
}
