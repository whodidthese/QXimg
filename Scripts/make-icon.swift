// 產生 QXimg 的 App Icon。
//
// 用法（在專案根目錄）：
//     swift Scripts/make-icon.swift
//         把各種尺寸的 PNG 與 Contents.json 寫到 QXimg/Support/Assets.xcassets/AppIcon.appiconset。
//     swift Scripts/make-icon.swift --preview <png> [--size N]
//         只輸出一張預覽圖（預設 1024），不動到專案裡的檔案。
//     swift Scripts/make-icon.swift --sheet <png>
//         輸出各尺寸的對照表，不動到專案裡的檔案。
//
// 底板與 QXfc 相同（深石墨色圓角方形），圖樣是取景框：四個裁切角框住山與太陽（青綠）。
//
// 小尺寸不是把大圖縮小：16 與 32 像素各有自己的座標，而且對齊像素格
// （16 像素時一格是 64 單位，32 像素時一格是 32 單位）。

import AppKit
import CoreGraphics

/// 依輸出像素決定畫法的繁簡。
enum Detail {
    case tiny // 16
    case small // 32
    case full

    init(size: Int) {
        self = size <= 16 ? .tiny : size <= 32 ? .small : .full
    }
}

enum Palette {
    static let top: UInt32 = 0x7DF5D6
    static let middle: UInt32 = 0x25D3B4
    static let bottom: UInt32 = 0x0A9C94
    static let main = [top, middle, bottom]
    /// 太陽。
    static let light: UInt32 = 0xE2FFF5
    /// 後面那座山。
    static let deep: UInt32 = 0x0E7F7B
    static let glow: UInt32 = 0x18C9AE
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: sRGB, components: [
        CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255, alpha,
    ])!
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: locations)!
}

func makeContext(width: Int, height: Int) -> CGContext {
    CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

/// 圓角多邊形；`radius` 為 0 時是尖角。
func polygon(_ points: [CGPoint], radius: CGFloat = 0) -> CGPath {
    let path = CGMutablePath()
    let last = points[points.count - 1]
    path.move(to: CGPoint(x: (last.x + points[0].x) / 2, y: (last.y + points[0].y) / 2))
    for (index, point) in points.enumerated() {
        path.addArc(tangent1End: point, tangent2End: points[(index + 1) % points.count], radius: radius)
    }
    path.closeSubpath()
    return path
}

func roundedRect(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func circle(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> CGPath {
    CGPath(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2), transform: nil)
}

/// 畫圖樣用的工具：座標一律以 1024 為基準。
struct Pen {
    let context: CGContext
    let unit: CGFloat
    let detail: Detail

    /// 用同一段上下漸層填滿，整組圖樣的顏色才會連貫；大尺寸另外加一圈柔光。
    func fill(_ path: CGPath, colors: [UInt32], from top: CGFloat, to bottom: CGFloat, glow: Bool = true) {
        if glow, detail == .full {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -6 * unit), blur: 18 * unit, color: color(Palette.glow, alpha: 0.4))
            context.addPath(path)
            context.setFillColor(color(colors[colors.count - 1]))
            context.fillPath()
            context.restoreGState()
        }
        context.saveGState()
        context.addPath(path)
        context.clip()
        let locations = colors.indices.map { CGFloat($0) / CGFloat(max(colors.count - 1, 1)) }
        context.drawLinearGradient(
            gradient(colors.map { color($0) }, locations),
            start: CGPoint(x: 0, y: top), end: CGPoint(x: 0, y: bottom),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
    }

    func fill(_ path: CGPath, _ hex: UInt32) {
        context.addPath(path)
        context.setFillColor(color(hex))
        context.fillPath()
    }
}

// MARK: - 圖樣

func drawViewfinder(_ pen: Pen) {
    /// 四個 L 形裁切角。`outer` 是外緣。
    func corners(outer: CGRect, thickness: CGFloat, arm: CGFloat, radius: CGFloat, round: Bool) -> CGPath {
        let line = outer.insetBy(dx: thickness / 2, dy: thickness / 2)
        let reach = arm - thickness / 2
        let path = CGMutablePath()
        for (x, dx) in [(line.minX, CGFloat(1)), (line.maxX, CGFloat(-1))] {
            for (y, dy) in [(line.minY, CGFloat(1)), (line.maxY, CGFloat(-1))] {
                path.move(to: CGPoint(x: x + dx * reach, y: y))
                path.addArc(tangent1End: CGPoint(x: x, y: y), tangent2End: CGPoint(x: x, y: y + dy * reach), radius: radius)
                path.addLine(to: CGPoint(x: x, y: y + dy * reach))
            }
        }
        return path.copy(strokingWithWidth: thickness, lineCap: round ? .round : .butt, lineJoin: .miter, miterLimit: 10)
    }

    switch pen.detail {
    case .tiny:
        // 一格 64：角框 10×10 格、線寬一格；裡面只留一座山與兩格見方的太陽。
        pen.fill(corners(outer: CGRect(x: 192, y: 192, width: 640, height: 640), thickness: 64, arm: 192, radius: 0, round: false),
                 colors: Palette.main, from: 832, to: 192)
        pen.fill(polygon([CGPoint(x: 288, y: 320), CGPoint(x: 736, y: 320), CGPoint(x: 448, y: 608)]), colors: Palette.main, from: 832, to: 192)
        pen.fill(CGPath(rect: CGRect(x: 576, y: 576, width: 128, height: 128), transform: nil), Palette.light)
    case .small:
        // 一格 32：線寬兩格，山是一大一小，太陽四格。
        pen.fill(corners(outer: CGRect(x: 192, y: 192, width: 640, height: 640), thickness: 64, arm: 192, radius: 32, round: false),
                 colors: Palette.main, from: 832, to: 192)
        pen.fill(polygon([CGPoint(x: 480, y: 320), CGPoint(x: 752, y: 320), CGPoint(x: 624, y: 512)]), Palette.deep)
        pen.fill(polygon([CGPoint(x: 272, y: 320), CGPoint(x: 624, y: 320), CGPoint(x: 448, y: 608)]), colors: Palette.main, from: 736, to: 256)
        pen.fill(circle(640, 640, 64), Palette.light)
    case .full:
        pen.fill(corners(outer: CGRect(x: 212, y: 212, width: 600, height: 600), thickness: 50, arm: 172, radius: 62, round: true),
                 colors: Palette.main, from: 812, to: 212)
        let near = polygon([CGPoint(x: 280, y: 336), CGPoint(x: 640, y: 336), CGPoint(x: 450, y: 632)], radius: 28)
        let far = polygon([CGPoint(x: 456, y: 336), CGPoint(x: 744, y: 336), CGPoint(x: 614, y: 524)], radius: 24)
        // 兩座山合成一個外形再加柔光，交界處才不會多一條亮邊。
        pen.fill(near.union(far), colors: [Palette.bottom, Palette.deep], from: 524, to: 336)
        pen.fill(near, colors: Palette.main, from: 640, to: 320, glow: false)
        pen.fill(circle(640, 636, 48), Palette.light)
    }
}

// MARK: - 整張圖示

/// 在 `size`×`size` 的畫布上畫出圖示。所有座標以 1024 為基準等比例縮放。
func drawIcon(size: Int) -> CGImage {
    let context = makeContext(width: size, height: size)
    let unit = CGFloat(size) / 1024
    context.scaleBy(x: unit, y: unit)
    context.setShouldAntialias(true)
    context.interpolationQuality = .high

    // macOS 圖示的標準外框：1024 畫布裡的 824 圓角方形。
    let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
    let platePath = roundedRect(plate, 186)

    // 陰影。
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -12 * unit), blur: 28 * unit, color: color(0x000000, alpha: 0.35))
    context.addPath(platePath)
    context.setFillColor(color(0x1C1C20))
    context.fillPath()
    context.restoreGState()

    // 底色：深石墨色，由上往下略暗；再加一團主色的柔光。
    context.saveGState()
    context.addPath(platePath)
    context.clip()
    context.drawLinearGradient(
        gradient([color(0x3B3B42), color(0x202024), color(0x141417)], [0, 0.55, 1]),
        start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.minY), options: [])
    context.drawRadialGradient(
        gradient([color(Palette.glow, alpha: 0.2), color(Palette.glow, alpha: 0)], [0, 1]),
        startCenter: CGPoint(x: 440, y: 540), startRadius: 0,
        endCenter: CGPoint(x: 440, y: 540), endRadius: 520, options: [])
    context.restoreGState()

    // 外框上緣的細亮邊。
    context.saveGState()
    context.addPath(platePath)
    context.clip()
    context.addPath(roundedRect(plate.insetBy(dx: 1.5, dy: 1.5), 184.5))
    context.setLineWidth(3)
    context.replacePathWithStrokedPath()
    context.clip()
    context.drawLinearGradient(
        gradient([color(0xFFFFFF, alpha: 0.22), color(0xFFFFFF, alpha: 0.02)], [0, 1]),
        start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.midY), options: [])
    context.restoreGState()

    drawViewfinder(Pen(context: context, unit: unit, detail: Detail(size: size)))
    return context.makeImage()!
}

// MARK: - 對照表

/// 上半淺色、下半深色；左邊是各尺寸的實際像素，右邊是 32 與 16 放大 8 倍。
func drawSheet() -> CGImage {
    let sizes = [16, 32, 64, 128, 256, 512]
    let margin = 40
    let zoom = 8
    let half = 512 + margin * 2
    let width = sizes.reduce(margin) { $0 + $1 + margin } + (32 + 16) * zoom + margin * 2
    let context = makeContext(width: width, height: half * 2)
    context.interpolationQuality = .none

    let icons = sizes.map { drawIcon(size: $0) }
    for (originY, background) in [(half, UInt32(0xF2F2F4)), (0, UInt32(0x1E1E20))] {
        context.setFillColor(color(background))
        context.fill(CGRect(x: 0, y: originY, width: width, height: half))
        var x = margin
        for (size, icon) in zip(sizes, icons) {
            context.draw(icon, in: CGRect(x: x, y: originY + (half - size) / 2, width: size, height: size))
            x += size + margin
        }
        for index in [1, 0] {
            let side = sizes[index] * zoom
            context.draw(icons[index], in: CGRect(x: x, y: originY + (half - side) / 2, width: side, height: side))
            x += side + margin
        }
    }
    return context.makeImage()!
}

// MARK: - 輸出

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("make-icon：\(message)\n".utf8))
    exit(1)
}

func writePNG(_ image: CGImage, to url: URL) throws {
    let representation = NSBitmapImageRep(cgImage: image)
    representation.size = NSSize(width: image.width, height: image.height)
    guard let data = representation.representation(using: .png, properties: [:]) else {
        fail("無法產生 PNG")
    }
    try data.write(to: url)
}

// 不認得的參數一律停下來：打錯字時不能落到「寫進專案」的模式。
var options: [String: String] = [:]
var remaining = Array(CommandLine.arguments.dropFirst())
while !remaining.isEmpty {
    let name = remaining.removeFirst()
    guard ["--preview", "--sheet", "--size"].contains(name) else { fail("不認得的參數 \(name)") }
    guard let value = remaining.first, !value.hasPrefix("--") else { fail("\(name) 後面少了值") }
    options[name] = value
    remaining.removeFirst()
}

if options["--preview"] != nil, options["--sheet"] != nil { fail("--preview 與 --sheet 只能選一個") }
if options["--size"] != nil, options["--preview"] == nil { fail("--size 只能和 --preview 一起用") }

if let path = options["--preview"] {
    guard let size = Int(options["--size"] ?? "1024"), (16...4096).contains(size) else { fail("--size 要是 16 到 4096 的整數") }
    try writePNG(drawIcon(size: size), to: URL(fileURLWithPath: path))
    exit(0)
}
if let path = options["--sheet"] {
    try writePNG(drawSheet(), to: URL(fileURLWithPath: path))
    exit(0)
}

let catalog = URL(fileURLWithPath: "QXimg/Support/Assets.xcassets", isDirectory: true)
guard FileManager.default.fileExists(atPath: catalog.path) else { fail("找不到 \(catalog.path)，請在專案根目錄執行") }
let iconset = catalog.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

var entries: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try writePNG(drawIcon(size: points * scale), to: iconset.appendingPathComponent(name))
        entries.append(["filename": name, "idiom": "mac", "scale": "\(scale)x", "size": "\(points)x\(points)"])
    }
}
let contents: [String: Any] = ["images": entries, "info": ["author": "xcode", "version": 1]]
let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
try json.write(to: iconset.appendingPathComponent("Contents.json"))
print("已寫入 \(entries.count) 張圖示到 \(iconset.path)")
