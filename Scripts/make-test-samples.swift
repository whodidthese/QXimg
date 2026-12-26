// 測試圖產生器，由 Scripts/make-test-samples.sh 編譯執行。
// 用法：make-test-samples <輸出資料夾> [--force]
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct SampleError: Error, CustomStringConvertible {
    let description: String
}

/// 可以直接寫入像素的 RGBA 畫布。(0, 0) 在左上角，和圖檔儲存的順序相同。
final class Canvas {
    let width: Int, height: Int
    let context: CGContext
    private let pixels: UnsafeMutablePointer<UInt8>
    private let bytesPerRow: Int

    init(_ width: Int, _ height: Int, alpha: Bool = false, space: CFString = CGColorSpace.sRGB) throws {
        let info = alpha ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
        guard let colorSpace = CGColorSpace(name: space),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace, bitmapInfo: info.rawValue),
              let data = context.data
        else { throw SampleError(description: "無法建立 \(width)x\(height) 的畫布") }
        self.width = width
        self.height = height
        self.context = context
        bytesPerRow = context.bytesPerRow
        pixels = data.bindMemory(to: UInt8.self, capacity: bytesPerRow * height)
    }

    func set(_ x: Int, _ y: Int, _ rgb: (UInt8, UInt8, UInt8)) {
        let p = pixels + y * bytesPerRow + x * 4
        p[0] = rgb.0; p[1] = rgb.1; p[2] = rgb.2; p[3] = 255
    }

    func image() throws -> CGImage {
        guard let image = context.makeImage() else { throw SampleError(description: "無法從畫布取得圖片") }
        return image
    }
}

/// 固定種子的亂數，每次產生的內容都一樣。
struct FixedRandom {
    var state: UInt64
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}

// MARK: - 畫圖

func color(hue: Double, saturation: Double = 0.75, brightness: Double = 0.9, in space: CFString = CGColorSpace.sRGB) -> CGColor {
    let h = (hue - floor(hue)) * 6
    func channel(_ n: Double) -> Double {
        let k = (n + h).truncatingRemainder(dividingBy: 6)
        return brightness - brightness * saturation * max(0, min(k, 4 - k, 1))
    }
    return CGColor(colorSpace: CGColorSpace(name: space)!,
                   components: [channel(5), channel(3), channel(1), 1])!
}

/// 置中寫一段字，肉眼看圖時才分得出是哪一張、有沒有轉向。
func drawLabel(_ text: String, on canvas: Canvas, size: CGFloat) {
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    let attributes = [kCTFontAttributeName: font,
                      kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1)] as CFDictionary
    let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes))
    let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    canvas.context.textPosition = CGPoint(x: (CGFloat(canvas.width) - bounds.width) / 2 - bounds.minX,
                                          y: (CGFloat(canvas.height) - bounds.height) / 2 - bounds.minY)
    CTLineDraw(line, canvas.context)
}

/// 接近照片的內容：平滑的漸層，加上 `noise` 比例的雜訊方塊（雜訊越多，檔案越大、解碼越慢），再疊幾個幾何圖形。
func photo(_ width: Int, _ height: Int, noise: Double, seed: UInt64, label: String) throws -> CGImage {
    let canvas = try Canvas(width, height)
    let block = 64
    var random = FixedRandom(state: seed)
    let columns = (width + block - 1) / block
    var noisy = [Bool](repeating: false, count: columns)
    for y in 0..<height {
        if y % block == 0 {
            for i in 0..<columns { noisy[i] = Double(random.next() % 10_000) < noise * 10_000 }
        }
        let v = y * 255 / height
        for x in 0..<width {
            let u = x * 255 / width
            var r = u, g = v, b = 255 - (u + v) / 2
            if noisy[x / block] {
                let n = random.next()
                r = max(0, min(255, r + Int(n & 63) - 32))
                g = max(0, min(255, g + Int((n >> 8) & 63) - 32))
                b = max(0, min(255, b + Int((n >> 16) & 63) - 32))
            }
            canvas.set(x, y, (UInt8(r), UInt8(g), UInt8(b)))
        }
    }
    let c = canvas.context, w = CGFloat(width), h = CGFloat(height), unit = min(w, h)
    c.setFillColor(color(hue: 0.12))
    c.fillEllipse(in: CGRect(x: w * 0.08, y: h * 0.6, width: unit * 0.28, height: unit * 0.28))
    c.setFillColor(color(hue: 0.58))
    c.fill(CGRect(x: w * 0.72, y: h * 0.12, width: unit * 0.3, height: unit * 0.22))
    c.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
    c.setLineWidth(max(1, unit * 0.008))
    c.move(to: CGPoint(x: w * 0.1, y: h * 0.1))
    c.addLine(to: CGPoint(x: w * 0.9, y: h * 0.9))
    c.strokePath()
    drawLabel(label, on: canvas, size: unit * 0.1)
    return try canvas.image()
}

func solid(_ width: Int, _ height: Int, hue: Double, label: String) throws -> CGImage {
    let canvas = try Canvas(width, height)
    canvas.context.setFillColor(color(hue: hue))
    canvas.context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    drawLabel(label, on: canvas, size: CGFloat(min(width, height)) * 0.4)
    return try canvas.image()
}

func alphaImage() throws -> CGImage {
    let canvas = try Canvas(800, 600, alpha: true)
    let c = canvas.context
    // 四周完全透明；中間一個不透明的圓，右邊一個半透明的方塊。
    c.setFillColor(color(hue: 0.95))
    c.fillEllipse(in: CGRect(x: 200, y: 150, width: 300, height: 300))
    c.setFillColor(color(hue: 0.55).copy(alpha: 0.5)!)
    c.fill(CGRect(x: 450, y: 200, width: 250, height: 200))
    return try canvas.image()
}

func wideGamutImage() throws -> CGImage {
    let space = CGColorSpace.displayP3
    let canvas = try Canvas(600, 400, space: space)
    // 左到右是 P3 的純紅、純綠、純藍，都超出 sRGB 的範圍。
    let colors: [[CGFloat]] = [[1, 0, 0, 1], [0, 1, 0, 1], [0, 0, 1, 1]]
    for (i, components) in colors.enumerated() {
        canvas.context.setFillColor(CGColor(colorSpace: CGColorSpace(name: space)!, components: components)!)
        canvas.context.fill(CGRect(x: i * 200, y: 0, width: 200, height: 400))
    }
    return try canvas.image()
}

/// 左到右由黑到白、上到下再細分，用滿 16 位元的灰階。
func gray16Image() throws -> CGImage {
    let width = 512, height = 256
    var pixels = [UInt16](repeating: 0, count: width * height)
    for y in 0..<height {
        for x in 0..<width { pixels[y * width + x] = UInt16((x * height + y) * 65535 / (width * height - 1)) }
    }
    let data = pixels.withUnsafeBytes { Data($0) }
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue)
    guard let space = CGColorSpace(name: CGColorSpace.genericGrayGamma2_2),
          let provider = CGDataProvider(data: data as CFData),
          let image = CGImage(width: width, height: height, bitsPerComponent: 16, bitsPerPixel: 16,
                              bytesPerRow: width * 2, space: space, bitmapInfo: info, provider: provider,
                              decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else { throw SampleError(description: "無法建立 16 位元灰階圖") }
    return image
}

/// 儲存的像素先做反向轉換，套用 EXIF 方向之後才會是 300×200、左上紅、右上綠、左下藍、右下白。
func orientedImage(_ orientation: Int) throws -> CGImage {
    let W = 300, H = 200
    let canvas = orientation >= 5 ? try Canvas(H, W) : try Canvas(W, H)
    for y in 0..<canvas.height {
        for x in 0..<canvas.width {
            // 儲存的 (x, y) 顯示時會出現在 (dx, dy)。
            let (dx, dy): (Int, Int) = switch orientation {
            case 1: (x, y)
            case 2: (W - 1 - x, y)
            case 3: (W - 1 - x, H - 1 - y)
            case 4: (x, H - 1 - y)
            case 5: (y, x)
            case 6: (W - 1 - y, x)
            case 7: (W - 1 - y, H - 1 - x)
            default: (y, H - 1 - x)
            }
            let quadrant: (UInt8, UInt8, UInt8) = switch (dx < W / 2, dy < H / 2) {
            case (true, true): (255, 0, 0)
            case (false, true): (0, 255, 0)
            case (true, false): (0, 0, 255)
            case (false, false): (255, 255, 255)
            }
            canvas.set(x, y, quadrant)
        }
    }
    return try canvas.image()
}

// MARK: - 寫檔

/// 逆時針轉 90 度，存成方向 6 之後顯示的就是原本的樣子。
func rotatedLeft(_ image: CGImage) throws -> CGImage {
    let canvas = try Canvas(image.height, image.width), c = canvas.context
    c.translateBy(x: CGFloat(image.height), y: 0)
    c.rotate(by: .pi / 2)
    c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return try canvas.image()
}

func write(_ frames: [(image: CGImage, properties: [CFString: Any])], type: UTType, properties: [CFString: Any] = [:],
           to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, frames.count, nil)
    else { throw SampleError(description: "系統不能寫 \(type.identifier)") }
    if !properties.isEmpty { CGImageDestinationSetProperties(destination, properties as CFDictionary) }
    for frame in frames { CGImageDestinationAddImage(destination, frame.image, frame.properties as CFDictionary) }
    guard CGImageDestinationFinalize(destination) else { throw SampleError(description: "寫入失敗") }
}

func write(_ image: CGImage, _ type: UTType, quality: Double? = nil, orientation: Int? = nil, to url: URL) throws {
    var properties: [CFString: Any] = [:]
    if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
    if let orientation { properties[kCGImagePropertyOrientation] = orientation }
    try write([(image, properties)], type: type, to: url)
}

func animationFrames(_ count: Int, dictionary: CFString, delayKey: CFString,
                     delay: (Int) -> Double) throws -> [(image: CGImage, properties: [CFString: Any])] {
    try (0..<count).map { i in
        (try solid(240, 160, hue: Double(i) / Double(count), label: "\(i + 1)"), [dictionary: [delayKey: delay(i)]])
    }
}

// MARK: - 清單

@main
struct Generator {
    static func main() {
        let arguments = CommandLine.arguments.dropFirst()
        guard let path = arguments.first(where: { !$0.hasPrefix("--") }) else {
            print("用法：make-test-samples <輸出資料夾> [--force]")
            exit(2)
        }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        do {
            try generate(root: root, force: arguments.contains("--force"))
            print("測試圖已產生：\(root.path)")
        } catch {
            FileHandle.standardError.write(Data("產生測試圖失敗：\(error)\n".utf8))
            exit(1)
        }
    }

    static func generate(root: URL, force: Bool) throws {
        let manager = FileManager.default

        /// 先寫到暫存檔再改名，中途中斷時不會留下寫到一半、之後又被當成「已經存在」的檔案。
        func make(_ name: String, _ body: (URL) throws -> Void) throws {
            let url = root.appendingPathComponent(name)
            if !force, manager.fileExists(atPath: url.path) { return }
            let folder = url.deletingLastPathComponent()
            try manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let partial = root.appendingPathComponent("partial-\(ProcessInfo.processInfo.processIdentifier)")
            defer { try? manager.removeItem(at: partial) }
            do {
                try body(partial)
            } catch {
                throw SampleError(description: "\(name)：\(error)")
            }
            guard rename(partial.path, url.path) == 0 else {
                throw SampleError(description: "\(name)：無法改名（errno \(errno)）")
            }
            let size = (try manager.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            print("\(name)  \(size) bytes")
        }

        // basic/：一般格式
        try make("basic/photo_3000x2000.jpg") {
            try write(photo(3000, 2000, noise: 0.3, seed: 1, label: "3000 × 2000"), .jpeg, quality: 0.85, to: $0)
        }
        try make("basic/alpha_800x600.png") { try write(alphaImage(), .png, to: $0) }
        try make("basic/small_64x48.png") { try write(solid(64, 48, hue: 0.33, label: "S"), .png, to: $0) }
        try make("basic/wide_p3.png") { try write(wideGamutImage(), .png, to: $0) }
        try make("basic/gray_16bit.tiff") { try write(gray16Image(), .tiff, to: $0) }
        for (name, type) in [("photo.heic", UTType.heic), ("photo.avif", UTType("public.avif")!), ("photo.bmp", .bmp)] {
            try make("basic/" + name) {
                try write(photo(1200, 800, noise: 0.2, seed: 2, label: name), type, quality: 0.8, to: $0)
            }
        }

        // orientation/：EXIF 方向 1 到 8，套用方向後八張完全相同
        for orientation in 1...8 {
            try make("orientation/o\(orientation).jpg") {
                try write(orientedImage(orientation), .jpeg, quality: 0.95, orientation: orientation, to: $0)
            }
        }

        // portrait/：真正的直幅圖，和手機拍的一樣以橫的像素儲存、方向是 6。套用方向後是 2000×3000。
        // 自己一個資料夾，其他資料夾的張數與順序不變。
        try make("portrait/portrait_2000x3000.jpg") {
            try write(rotatedLeft(photo(2000, 3000, noise: 0.3, seed: 7, label: "2000 × 3000")), .jpeg, quality: 0.85, orientation: 6, to: $0)
        }

        // animated/
        let gifLoop: [CFString: Any] = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]]
        try make("animated/anim.gif") {
            try write(animationFrames(10, dictionary: kCGImagePropertyGIFDictionary,
                                      delayKey: kCGImagePropertyGIFDelayTime) { _ in 0.1 },
                      type: .gif, properties: gifLoop, to: $0)
        }
        // 奇數格與偶數格的延遲不同，用來確認播放時看的是每一格自己的延遲。
        try make("animated/anim.png") {
            try write(animationFrames(8, dictionary: kCGImagePropertyPNGDictionary,
                                      delayKey: kCGImagePropertyAPNGDelayTime) { $0.isMultiple(of: 2) ? 0.1 : 0.2 },
                      type: .png, properties: [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: 0]], to: $0)
        }
        try make("animated/still.gif") {
            try write(animationFrames(1, dictionary: kCGImagePropertyGIFDictionary,
                                      delayKey: kCGImagePropertyGIFDelayTime) { _ in 0.1 },
                      type: .gif, properties: gifLoop, to: $0)
        }

        // naming/：檔名排序與資料夾掃描
        for (i, name) in ["img1.png", "img2.png", "img10.png", "圖片 一.png", "a b.png", ".hidden.png", "nested/inner.png"].enumerated() {
            try make("naming/" + name) {
                let label = name.split(separator: "/").last!.replacingOccurrences(of: ".png", with: "")
                try write(solid(320, 200, hue: Double(i) / 7, label: String(label.suffix(3))), .png, to: $0)
            }
        }
        try make("naming/IMG_0003.JPG") { try write(solid(320, 200, hue: 0.9, label: "3"), .jpeg, quality: 0.9, to: $0) }
        try make("naming/._img1.png") {
            // AppleDouble 檔頭（magic、版本、16 個填充位元組、0 個項目）。
            try Data([0, 5, 0x16, 7, 0, 2, 0, 0] + [UInt8](repeating: 0x20, count: 16) + [0, 0]).write(to: $0)
        }
        try make("naming/notes.txt") { try Data("這不是圖片。\n".utf8).write(to: $0) }
        try make("naming/broken.jpg") {
            var random = FixedRandom(state: 99)
            try Data((0..<4096).map { _ in UInt8(truncatingIfNeeded: random.next() >> 24) }).write(to: $0)
        }
        try manager.createDirectory(at: root.appendingPathComponent("naming/album.jpg"), withIntermediateDirectories: true)

        // large/：解碼成本與超大尺寸
        try make("large/large_8000x6000.jpg") {
            try write(photo(8000, 6000, noise: 0.35, seed: 3, label: "8000 × 6000"), .jpeg, quality: 0.8, to: $0)
        }
        try make("large/large_6000x4000.heic") {
            try write(photo(6000, 4000, noise: 0.35, seed: 4, label: "6000 × 4000"), .heic, quality: 0.7, to: $0)
        }
        try make("large/large_5000x5000.png") {
            try write(photo(5000, 5000, noise: 0.2, seed: 5, label: "5000 × 5000"), .png, to: $0)
        }
        try make("large/huge_20000x1200.png") {
            try write(photo(20000, 1200, noise: 0.2, seed: 6, label: "20000 × 1200"), .png, to: $0)
        }
    }
}
