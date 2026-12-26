import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// 圖檔裡儲存的數值，沒有經過預乘或色彩轉換。(0, 0) 在左上角。
private struct Samples: Equatable {
    var width: Int
    var height: Int
    /// 灰階 1、灰階加透明度 2、RGB 3、RGBA 4。
    var channels: Int
    var bits: Int
    var values: [UInt16]

    init(width: Int, height: Int, channels: Int, bits: Int = 8, _ value: (Int, Int, Int) -> Int) {
        (self.width, self.height, self.channels, self.bits) = (width, height, channels, bits)
        values = []
        values.reserveCapacity(width * height * channels)
        for y in 0..<height { for x in 0..<width { for c in 0..<channels { values.append(UInt16(value(x, y, c))) } } }
    }

    init(_ image: CGImage) throws {
        (width, height, bits) = (image.width, image.height, image.bitsPerComponent)
        let stride = image.bitsPerPixel / bits
        let hasAlpha = image.alphaInfo == .last
        XCTAssertTrue(hasAlpha || image.alphaInfo == .none || image.alphaInfo == .noneSkipLast, "\(image.alphaInfo.rawValue)")
        channels = (image.colorSpace?.model == .monochrome ? 1 : 3) + (hasAlpha ? 1 : 0)
        let data = try XCTUnwrap(image.dataProvider?.data as Data?)
        values = []
        values.reserveCapacity(width * height * channels)
        for y in 0..<height {
            for x in 0..<width {
                for c in 0..<channels {
                    let at = y * image.bytesPerRow + (x * stride + c) * bits / 8
                    values.append(bits == 16 ? UInt16(data[at]) | UInt16(data[at + 1]) << 8 : UInt16(data[at]))
                }
            }
        }
    }

    subscript(x: Int, y: Int) -> [Int] { (0..<channels).map { Int(values[(y * width + x) * channels + $0]) } }

    func image(_ space: CFString? = nil) throws -> CGImage {
        let name = space ?? (channels < 3 ? CGColorSpace.genericGrayGamma2_2 : CGColorSpace.sRGB)
        let alpha: CGImageAlphaInfo = channels.isMultiple(of: 2) ? .last : .none
        let data = bits == 16 ? Data(values.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] }) : Data(values.map { UInt8($0) })
        return try XCTUnwrap(CGImage(
            width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bits * channels,
            bytesPerRow: width * channels * bits / 8, space: XCTUnwrap(CGColorSpace(name: name)),
            bitmapInfo: CGBitmapInfo(rawValue: alpha.rawValue | (bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0)),
            provider: XCTUnwrap(CGDataProvider(data: data as CFData)), decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }

    /// 用最直接的方式裁切與旋轉，當成標準答案。
    func edited(_ rotation: Rotation, _ crop: CropRect?) -> Samples {
        var result = self
        for _ in 0..<rotation.quarterTurns {
            let old = result
            result = Samples(width: old.height, height: old.width, channels: channels, bits: bits) { x, y, c in old[y, old.height - 1 - x][c] }
        }
        guard let crop else { return result }
        let whole = result
        return Samples(width: crop.width, height: crop.height, channels: channels, bits: bits) { x, y, c in whole[crop.x + x, crop.y + y][c] }
    }
}

final class ImageExporterTests: TemporaryFolderTestCase {
    private var count = 0

    private func plan(_ url: URL, _ format: OutputFormat, rotation: Rotation = .none, crop: CropRect? = nil,
                      size: OutputSize = .original, quality: Int = 90) async throws -> ExportPlan {
        let source = try await ExportSource.load(path: url.path)
        var plan = ExportPlan(source: source, edit: nil, settings: ExportSettings(format: .format(format), quality: quality))
        plan.rotation = rotation
        plan.crop = crop
        plan.outputSize = size.applied(to: crop?.size ?? (rotation.swapsSides ? source.pixelSize.swapped : source.pixelSize))
        return plan
    }

    /// 輸出成新檔，並確認寬高和預告相同。
    private func export(_ url: URL, _ format: OutputFormat, rotation: Rotation = .none, crop: CropRect? = nil,
                        size: OutputSize = .original, quality: Int = 90, frame: Int? = nil) async throws -> URL {
        let plan = try await plan(url, format, rotation: rotation, crop: crop, size: size, quality: quality)
        count += 1
        let output = file("out-\(count).\(format.defaultExtension)")
        try await ImageExporter.write(plan, from: url.path, frame: frame, to: output)
        let source = try ImageDecoder.openSource(path: output.path)
        XCTAssertEqual(CGImageSourceGetType(source) as String?, format.typeIdentifier)
        XCTAssertEqual(CGImageSourceGetCount(source), 1)
        let properties = ImageDecoder.properties(of: source, at: 0)
        XCTAssertEqual(ImageDecoder.orientation(in: properties), 1)
        XCTAssertEqual(ImageDecoder.pixelSize(in: properties), plan.outputSize)
        return output
    }

    private func image(_ url: URL, frame: Int = 0) throws -> CGImage {
        try XCTUnwrap(CGImageSourceCreateImageAtIndex(ImageDecoder.openSource(path: url.path), frame, nil))
    }

    private func samples(_ url: URL) throws -> Samples { try Samples(image(url)) }

    /// 每一種組合的數值都出現過的亂數圖，透明度涵蓋 0 到最大。
    private func noise(_ width: Int, _ height: Int, _ channels: Int, bits: Int = 8) -> Samples {
        var random = SeededRandom(state: UInt64(width * 31 + channels * 7 + bits))
        return Samples(width: width, height: height, channels: channels, bits: bits) { _, _, _ in
            Int.random(in: 0..<(1 << bits), using: &random)
        }
    }

    // MARK: 像素完全相同

    func testLosslessEditsKeepEveryValue() async throws {
        let crop = CropRect(x: 5, y: 9, width: 23, height: 17)
        for (channels, bits) in [(4, 8), (3, 8), (2, 8), (1, 8), (4, 16), (3, 16), (2, 16), (1, 16)] {
            let original = noise(61, 47, channels, bits: bits)
            for type in [UTType.png, .tiff] {
                let url = try writeImage([(original.image(), [:])], type: type, to: "source-\(channels)-\(bits).\(type.preferredFilenameExtension!)")
                XCTAssertEqual(try samples(url), original, "測試圖本身")
                for format in [OutputFormat.png, .tiff] {
                    for rotation in Rotation.allCases {
                        for crop in [nil, crop] {
                            let output = try await export(url, format, rotation: rotation, crop: crop)
                            XCTAssertTrue(try samples(output) == original.edited(rotation, crop),
                                          "\(channels) 色版 \(bits) 位元 \(type) → \(format) \(rotation) \(crop as Any)")
                        }
                    }
                }
            }
        }
    }

    /// 儲存的就是預乘的 TIFF，原樣輸出。
    func testPremultipliedSourceStaysAsStored() async throws {
        let values: [UInt8] = (0..<256).flatMap { (alpha: Int) -> [UInt8] in [UInt8(alpha / 2), UInt8(alpha / 3), 0, UInt8(alpha)] }
        let image = try XCTUnwrap(CGImage(
            width: 16, height: 16, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 64, space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: XCTUnwrap(CGDataProvider(data: Data(values) as CFData)), decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = try writeImage([(image, [:])], type: .tiff, to: "premultiplied.tiff")
        let result = try self.image(await export(url, .tiff))
        XCTAssertEqual(result.alphaInfo, CGImageAlphaInfo.premultipliedLast)
        XCTAssertEqual(result.dataProvider?.data as Data?, Data(values))
    }

    func testLossyFormatsAre8Bit() async throws {
        let url = try writeImage([(noise(40, 40, 3, bits: 16).image(), [:])], type: .png, to: "deep.png")
        for format in OutputFormat.writable {
            let bits = try await image(export(url, format)).bitsPerComponent
            XCTAssertEqual(bits, format.keeps16Bits ? 16 : 8, "\(format)")
        }
    }

    /// 10 位元的 HEIC：vImage 不認得解出來的排列。
    func testTenBitSource() async throws {
        let gradient = Samples(width: 64, height: 64, channels: 3, bits: 16) { x, y, c in [x * 1000, y * 1000, 30000][c] }
        let url = try writeImage([(gradient.image(), [kCGImageDestinationLossyCompressionQuality: 1.0])], type: .heic, to: "ten.heic")
        XCTAssertGreaterThan(try image(url).bitsPerComponent, 8)
        let result = try await samples(export(url, .png))
        XCTAssertEqual(result.bits, 16)
        for (x, y) in [(5, 5), (60, 10), (20, 50)] {
            for c in 0..<3 { XCTAssertEqual(Double(result[x, y][c]), Double(gradient[x, y][c]), accuracy: 1500, "\(x) \(y) \(c)") }
        }
        let jpeg = try await samples(export(url, .jpeg))
        XCTAssertEqual(Double(jpeg[60, 10][0]), 60000 / 257, accuracy: 10)
    }

    // MARK: 方向

    func testOrientations() async throws {
        let first = try await samples(export(TestSamples.url("orientation/o1.jpg"), .png))
        XCTAssertEqual([first.width, first.height], [300, 200])
        let crop = CropRect(x: 40, y: 30, width: 90, height: 120)
        for orientation in 1...8 {
            // 用同一張圖反向轉回去存成不失真的檔案，結果才能逐點比對。
            let upright = noise(31, 22, 4)
            let transform = PixelTransform(orientation: orientation, rotation: .none)
            let stored = transform.rotation.swapsSides ? upright.size.swapped : upright.size
            let samples = Samples(width: stored.width, height: stored.height, channels: 4) { x, y, c in
                let (u, v) = Self.displayed(x, y, orientation, stored)
                return upright[u, v][c]
            }
            let url = try writeImage([(samples.image(), [kCGImagePropertyOrientation: orientation])], type: .tiff, to: "o\(orientation).tiff")
            for rotation in Rotation.allCases {
                for crop in [nil, CropRect(x: 3, y: 6, width: 8, height: 11)] {
                    let output = try await self.samples(export(url, .png, rotation: rotation, crop: crop))
                    XCTAssertTrue(output == upright.edited(rotation, crop), "方向 \(orientation) \(rotation) \(crop as Any)")
                }
            }

            // 真的 JPEG：八張的結果相同。壓縮的區塊邊界不同，容許色階差一點。
            let jpeg = TestSamples.url("orientation/o\(orientation).jpg")
            let plain = try await self.samples(export(jpeg, .png))
            XCTAssertEqual([plain.width, plain.height], [300, 200])
            XCTAssertLessThanOrEqual(zip(plain.values, first.values).map { abs(Int($0) - Int($1)) }.max()!, 12, "o\(orientation)")
            let edited = try await self.samples(export(jpeg, .png, rotation: .right90, crop: crop))
            XCTAssertTrue(edited == plain.edited(.right90, crop), "o\(orientation)")
        }
    }

    /// EXIF 方向的定義：儲存的第 (x, y) 個像素顯示在哪裡。
    private static func displayed(_ x: Int, _ y: Int, _ orientation: Int, _ stored: PixelSize) -> (Int, Int) {
        let right = stored.width - 1 - x, bottom = stored.height - 1 - y
        return switch orientation {
        case 2: (right, y)
        case 3: (right, bottom)
        case 4: (x, bottom)
        case 5: (y, x)
        case 6: (bottom, x)
        case 7: (bottom, right)
        case 8: (y, right)
        default: (x, y)
        }
    }

    // MARK: 中繼資料

    func testMetadataIsRemovedAndResolutionKept() async throws {
        let secrets = ["ZQMAKER", "ZQMODEL", "ZQLENS", "2019:03:04 05:06:07", "ZQRIGHTS", "ZQBYLINE", "ZQCAPTION", "ZQKEYWORD", "ZQSOFT",
                       "ZQCOMMENT", "ZQTITLE", "ZQSERIAL"]
        let metadata = CGImageMetadataCreateMutable()
        XCTAssertTrue(CGImageMetadataSetValueWithPath(metadata, nil, "dc:title" as CFString, "ZQTITLE" as CFString))
        let properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 300, kCGImagePropertyDPIHeight: 200,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "ZQMAKER", kCGImagePropertyTIFFModel: "ZQMODEL",
                kCGImagePropertyTIFFCopyright: "ZQRIGHTS", kCGImagePropertyTIFFSoftware: "ZQSOFT"],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: "ZQLENS", kCGImagePropertyExifDateTimeOriginal: "2019:03:04 05:06:07",
                kCGImagePropertyExifUserComment: "ZQCOMMENT", kCGImagePropertyExifBodySerialNumber: "ZQSERIAL"],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 25.0337, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 121.5645, kCGImagePropertyGPSLongitudeRef: "E"] as [CFString: Any],
            kCGImagePropertyIPTCDictionary: [
                kCGImagePropertyIPTCByline: ["ZQBYLINE"], kCGImagePropertyIPTCCaptionAbstract: "ZQCAPTION",
                kCGImagePropertyIPTCKeywords: ["ZQKEYWORD"]] as [CFString: Any],
        ]
        let plain = try writeImage([(noise(80, 60, 3).image(), properties)], type: .jpeg, to: "plain.jpg")
        // 再加上 XMP。
        let url = file("private.jpg")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let merged = [kCGImageDestinationMetadata: metadata, kCGImageDestinationMergeMetadata: true] as CFDictionary
        XCTAssertTrue(CGImageDestinationCopyImageSource(destination, try ImageDecoder.openSource(path: plain.path), merged, nil))
        let source = try Data(contentsOf: url)
        for secret in secrets { XCTAssertNotNil(source.range(of: Data(secret.utf8)), "測試圖裡要有 \(secret)") }
        let original = ImageDecoder.properties(of: try ImageDecoder.openSource(path: url.path), at: 0)
        XCTAssertNotNil(original[kCGImagePropertyGPSDictionary])

        for format in OutputFormat.writable {
            for rotation in [Rotation.none, .left90] {
                let output = try await export(url, format, rotation: rotation)
                let data = try Data(contentsOf: output)
                for secret in secrets {
                    XCTAssertNil(data.range(of: Data(secret.utf8)), "\(format) 裡還有 \(secret)")
                    XCTAssertNil(data.range(of: Data(secret.utf16.flatMap { [UInt8($0 & 255), UInt8($0 >> 8)] })), "\(format) \(secret)")
                }
                let result = ImageDecoder.properties(of: try ImageDecoder.openSource(path: output.path), at: 0)
                for key in [kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary, kCGImagePropertyMakerAppleDictionary] {
                    XCTAssertNil(result[key], "\(format) \(key)")
                }
                // ImageIO 自己會寫的只有尺寸、色彩空間與解析度。
                let exif = Set((result[kCGImagePropertyExifDictionary] as? [String: Any] ?? [:]).keys)
                XCTAssertTrue(exif.isSubset(of: ["ColorSpace", "PixelXDimension", "PixelYDimension"]), "\(format) \(exif)")
                let tiff = Set((result[kCGImagePropertyTIFFDictionary] as? [String: Any] ?? [:]).keys)
                XCTAssertTrue(tiff.isSubset(of: ["Compression", "Orientation", "PhotometricInterpretation", "ResolutionUnit", "TileLength",
                                                 "TileWidth", "XResolution", "YResolution"]), "\(format) \(tiff)")
                let expected = rotation == .none ? [300.0, 200] : [200.0, 300]
                XCTAssertEqual(try XCTUnwrap(result[kCGImagePropertyDPIWidth] as? Double), expected[0], accuracy: 0.5, "\(format)")
                XCTAssertEqual(try XCTUnwrap(result[kCGImagePropertyDPIHeight] as? Double), expected[1], accuracy: 0.5, "\(format)")
                if format == .tiff {
                    XCTAssertEqual((result[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFCompression] as? Int, 5, "LZW")
                }
            }
        }
    }

    // MARK: 色彩

    func testKeepsColorProfiles() async throws {
        let wide = TestSamples.url("basic/wide_p3.png")
        let original = try samples(wide)
        for format in OutputFormat.writable {
            let output = try await export(wide, format)
            XCTAssertEqual(try image(output).colorSpace?.name, CGColorSpace.displayP3, "\(format)")
            let result = try samples(output)
            if format.hasQuality {
                for x in [100, 300, 500] { assertClose(result[x, 200], original[x, 200], tolerance: 6, "\(format) \(x)") }
            } else {
                XCTAssertTrue(result == original, "\(format)")
            }
        }
        // 灰階維持灰階。
        let gray = Samples(width: 64, height: 32, channels: 1) { x, _, _ in x * 4 }
        let url = try writeImage([(gray.image(), [:])], type: .png, to: "gray.png")
        for format in OutputFormat.writable {
            let result = try await samples(export(url, format))
            XCTAssertEqual(result.channels, 1, "\(format)")
            assertClose(result[40, 16], [160], tolerance: 4, "\(format)")
        }
    }

    /// 沒有描述檔的視為 sRGB；索引色轉成 sRGB。用手寫的 PNG，ImageIO 自己寫的一定帶描述檔。
    func testUntaggedAndIndexedImages() async throws {
        let rows: [[UInt8]] = (0..<16).map { (y: Int) -> [UInt8] in (0..<16).flatMap { (x: Int) -> [UInt8] in [UInt8(x * 16), UInt8(y * 16), 77] } }
        let indexes = [[UInt8]](repeating: (0..<16).map { UInt8($0 % 4) }, count: 16)
        let untagged = try writePNG(width: 16, height: 16, colorType: 2, rows: rows, to: "untagged.png")
        XCTAssertNil(ImageDecoder.properties(of: try ImageDecoder.openSource(path: untagged.path), at: 0)[kCGImagePropertyProfileName])
        let palette: [UInt8] = [255, 0, 0, 0, 200, 0, 10, 20, 30, 200, 100, 50]
        let indexed = try writePNG(width: 16, height: 16, colorType: 3, rows: indexes, palette: palette, to: "indexed.png")
        for format in [OutputFormat.png, .tiff] {
            let output = try await export(untagged, format)
            XCTAssertEqual(try image(output).colorSpace?.name, CGColorSpace.sRGB)
            XCTAssertEqual(try samples(output).values.map { UInt8($0) }, rows.flatMap { $0 })
            let colors = try await export(indexed, format)
            XCTAssertEqual(try image(colors).colorSpace?.name, CGColorSpace.sRGB)
            let result = try samples(colors)
            for x in 0..<4 { XCTAssertEqual(result[x, 3], palette[(x * 3)..<(x * 3 + 3)].map { Int($0) }) }
        }
    }

    private func writePNG(width: Int, height: Int, colorType: UInt8, rows: [[UInt8]], palette: [UInt8] = [], to name: String) throws -> URL {
        func big(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }
        func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
            let content = Array(type.utf8) + body
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in content {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = crc & 1 == 1 ? crc >> 1 ^ 0xEDB8_8320 : crc >> 1 }
            }
            return big(UInt32(body.count)) + content + big(~crc)
        }
        let raw: [UInt8] = rows.flatMap { [0] + $0 }
        var (a, b): (UInt32, UInt32) = (1, 0)
        for byte in raw { a = (a + UInt32(byte)) % 65521; b = (b + a) % 65521 }
        let deflated = try [UInt8]((Data(raw) as NSData).compressed(using: .zlib) as Data)
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        bytes += chunk("IHDR", big(UInt32(width)) + big(UInt32(height)) + [8, colorType, 0, 0, 0])
        if !palette.isEmpty { bytes += chunk("PLTE", palette) }
        bytes += chunk("IDAT", [0x78, 0x9C] + deflated + big(b << 16 | a)) + chunk("IEND", [])
        try Data(bytes).write(to: file(name))
        return file(name)
    }

    func testCMYKBecomesSRGB() async throws {
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.genericCMYK))
        let context = try XCTUnwrap(CGContext(data: nil, width: 90, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                              bitmapInfo: CGImageAlphaInfo.none.rawValue))
        for (index, ink) in [[0, 1, 1, 0], [0, 0, 0, 0], [0, 0, 0, 1]].enumerated() as EnumeratedSequence<[[CGFloat]]> {
            context.setFillColor(try XCTUnwrap(CGColor(colorSpace: space, components: ink + [1])))
            context.fill(CGRect(x: index * 30, y: 0, width: 30, height: 30))
        }
        let url = try writeImage([(try XCTUnwrap(context.makeImage()), [kCGImageDestinationLossyCompressionQuality: 1.0])], type: .jpeg, to: "cmyk.jpg")
        XCTAssertEqual(try image(url).colorSpace?.model, .cmyk)
        for format in OutputFormat.writable {
            let output = try await export(url, format)
            XCTAssertEqual(try image(output).colorSpace?.name, CGColorSpace.sRGB, "\(format)")
            let result = try samples(output)
            let red = result[15, 15], white = result[45, 15], black = result[75, 15]
            XCTAssertTrue(red[0] > 190 && red[1] < 90 && red[2] < 90, "\(format) 紅 \(red)")
            assertClose(white, [255, 255, 255], tolerance: 6, "\(format) 白")
            XCTAssertTrue(black.allSatisfy { $0 < 70 }, "\(format) 黑 \(black)")
        }
    }

    // MARK: 透明度

    func testAlphaIsKeptOrFlattenedOntoWhite() async throws {
        // 左到右越來越不透明；顏色固定，半透明的地方也要保留原本的顏色。
        for (channels, color) in [(4, [200, 40, 90]), (2, [60])] {
            let original = Samples(width: 256, height: 64, channels: channels) { x, _, c in c < channels - 1 ? color[c] : x / 16 * 17 }
            let url = try writeImage([(original.image(), [:])], type: .png, to: "alpha-\(channels).png")
            // 這兩種格式存成灰階加透明度會讀不回來，所以存成 RGB。
            func asRGB(_ format: OutputFormat) -> Bool { channels == 2 && format.hasQuality && format.supportsAlpha }
            let loaded = try await ExportSource.load(path: url.path)
            XCTAssertTrue(loaded.hasAlpha)
            for format in OutputFormat.writable {
                let result = try await samples(export(url, format))
                XCTAssertEqual(result.channels, asRGB(format) ? 4 : format.supportsAlpha ? channels : channels - 1, "\(format)")
                let color = asRGB(format) ? [color[0], color[0], color[0]] : color
                for x in stride(from: 8, to: 256, by: 16) {
                    let alpha = original[x, 32].last!
                    if !format.supportsAlpha {
                        let expected = color.map { Int((Double($0 * alpha + 255 * (255 - alpha)) / 255).rounded()) }
                        assertClose(result[x, 32], expected, tolerance: 6, "\(format) \(alpha)")
                    } else {
                        XCTAssertEqual(result[x, 32].last!, alpha, accuracy: format.hasQuality ? 4 : 0, "\(format)")
                        if alpha > 60 { assertClose(Array(result[x, 32].dropLast()), color, tolerance: format.hasQuality ? 10 : 0, "\(format) \(alpha)") }
                    }
                }
            }
        }
    }

    // MARK: 品質與縮小

    func testQuality() async throws {
        let photo = TestSamples.url("basic/photo_3000x2000.jpg")
        for format in OutputFormat.writable {
            var sizes: [Int] = []
            for quality in [30, 90] {
                let output = try await export(photo, format, crop: CropRect(x: 100, y: 100, width: 600, height: 400), quality: quality)
                sizes.append(try Data(contentsOf: output).count)
            }
            if format.hasQuality {
                XCTAssertLessThan(Double(sizes[0]), Double(sizes[1]) * 0.7, "\(format)")
            } else {
                XCTAssertEqual(sizes[0], sizes[1], "\(format)")
            }
        }
    }

    func testDownscaling() async throws {
        let photo = TestSamples.url("basic/photo_3000x2000.jpg")
        // 寬高由 export 檢查。
        _ = try await export(photo, .jpeg, size: .longSide(1001))
        _ = try await export(photo, .png, rotation: .right90, crop: CropRect(x: 11, y: 13, width: 777, height: 1999), size: .percent(33))

        for (channels, bits) in [(1, 8), (2, 8), (3, 8), (4, 8), (1, 16), (2, 16), (3, 16), (4, 16)] {
            let most = (1 << bits) - 1
            let hasAlpha = channels.isMultiple(of: 2)
            // 一像素寬的黑白棋盤，縮到一半要接近中灰，邊緣也是。
            let board = Samples(width: 80, height: 60, channels: channels, bits: bits) { x, y, c in
                hasAlpha && c == channels - 1 || (x + y).isMultiple(of: 2) ? most : 0
            }
            let url = try writeImage([(board.image(), [:])], type: .png, to: "board-\(channels)-\(bits).png")
            let result = try await samples(export(url, .png, size: .percent(50)))
            XCTAssertEqual([result.bits, result.channels], [bits, channels])
            for y in 0..<30 {
                for x in 0..<40 {
                    let pixel = result[x, y]
                    for c in 0..<(hasAlpha ? channels - 1 : channels) {
                        XCTAssertEqual(Double(pixel[c]) / Double(most), 0.5, accuracy: 0.1, "\(channels) \(bits) (\(x), \(y))")
                    }
                    if hasAlpha { XCTAssertEqual(pixel[channels - 1], most) }
                }
            }
        }
    }

    /// 完全透明的像素不可以把自己的顏色混進旁邊；單色的圖縮小後還是單色。
    func testDownscalingTransparentEdges() async throws {
        for bits in [8, 16] {
            let most = (1 << bits) - 1
            for channels in [2, 4] {
                let edge = Samples(width: 90, height: 60, channels: channels, bits: bits) { x, _, c in
                    c == channels - 1 ? (x < 45 ? most : 0) : (x < 45 ? most * 3 / 4 : 0)
                }
                let url = try writeImage([(edge.image(), [:])], type: .png, to: "edge-\(channels)-\(bits).png")
                let result = try await samples(export(url, .png, size: .longSide(31)))
                for x in 0..<31 where result[x, 10].last! > most / 8 {
                    XCTAssertEqual(Double(result[x, 10][0]) / Double(most), 0.75, accuracy: 0.03, "\(channels) \(bits) \(x)")
                }
                XCTAssertEqual(result[30, 10].last, 0)
            }
        }
    }

    // MARK: 動畫

    func testAnimationFrames() async throws {
        for name in ["anim.gif", "anim.png"] {
            let url = TestSamples.url("animated/" + name)
            let decoder = try await AnimationDecoder.open(path: url.path)
            for frame in [0, 1, 5, 7] {
                let expected = try await Pixels(decoder.frame(at: frame))
                let result = try await Pixels(image(export(url, .png, frame: frame)))
                for (x, y) in [(5, 5), (120, 80), (110, 70), (235, 155)] { XCTAssertEqual(result[x, y], expected[x, y], "\(name) 第 \(frame) 格") }
            }
            let plan = try await plan(url, .png)
            await assertThrows(ExportError.cannotDecode) {
                try await ImageExporter.write(plan, from: url.path, frame: 99, to: file("no.png"))
            }
        }
    }

    /// 只畫一部分、要和前面的格合成的 APNG。每一格都和播放時看到的相同（容許預乘的捨入差），而且半透明的像素沒有失真。
    func testPartialAnimationFrames() async throws {
        let first = noise(20, 20, 4), second = noise(20, 20, 4, bits: 8)
        let properties = [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: 0.1]] as [CFString: Any]
        // ImageIO 寫 APNG 時會自己找出有變動的範圍。
        var changed = first
        for y in 5..<9 { for x in 3..<11 { for c in 0..<4 { changed.values[(y * 20 + x) * 4 + c] = second.values[(y * 20 + x) * 4 + c] / 2 + 100 } } }
        let url = try writeImage([(first.image(), properties), (changed.image(), properties)], type: .png, to: "partial.png")
        let decoder = try await AnimationDecoder.open(path: url.path)
        XCTAssertEqual(decoder.info.frameCount, 2)
        for (frame, expected) in [first, changed].enumerated() {
            let output = try await export(url, .png, frame: frame)
            XCTAssertTrue(try samples(output) == expected, "第 \(frame) 格")
            let shown = try await Pixels(decoder.frame(at: frame)), result = try Pixels(image(output))
            for y in 0..<20 { for x in 0..<20 { assertClose(result[x, y], shown[x, y], tolerance: 2, "第 \(frame) 格 (\(x), \(y))") } }
        }
    }

    // MARK: 錯誤

    func testErrorsLeaveNoFile() async throws {
        let photo = TestSamples.url("basic/small_64x48.png"), output = file("out.png")
        var plan = try await plan(photo, .png)
        func attempt(_ plan: ExportPlan, _ url: URL) async throws { try await ImageExporter.write(plan, from: url.path, to: output) }

        await assertThrows(ExportError.sourceMissing) { try await attempt(plan, file("gone.png")) }
        await assertThrows(ExportError.cannotDecode) { try await attempt(plan, TestSamples.url("naming/broken.jpg")) }
        await assertThrows(ExportError.cannotDecode) { _ = try await ExportSource.load(path: TestSamples.url("naming/broken.jpg").path) }
        await assertThrows(ExportError.sourceMissing) { _ = try await ExportSource.load(path: file("gone.png").path) }
        let locked = try write("x", to: "locked.png")
        XCTAssertEqual(chmod(locked.path, 0), 0)
        await assertThrows(ExportError.sourceNotReadable) { try await attempt(plan, locked) }
        // 顯示之後被換成另一種尺寸的圖。
        await assertThrows(FileOperationError.sourceChanged) { try await attempt(plan, TestSamples.url("basic/alpha_800x600.png")) }

        var huge = plan
        huge.imageSize = PixelSize(width: 20000, height: 20000)
        await assertThrows(ExportError.tooManyPixels) { try await attempt(huge, photo) }
        XCTAssertEqual(try names(), ["locked.png"])

        await assertThrows(FileOperationError.destinationFolderMissing) {
            try await ImageExporter.write(plan, from: photo.path, to: file("gone/out.png"))
        }
        try write("x", to: "taken.png")
        await assertThrows(FileOperationError.destinationExists) { try await ImageExporter.write(plan, from: photo.path, to: file("taken.png")) }
        XCTAssertEqual(contents("taken.png"), "x")
        plan.format = .jpeg
        plan.fileName = "a.jpg"
        plan.outputSize = PixelSize(width: 70000, height: 10)
        await assertThrows(ExportError.tooLargeForFormat(.jpeg, maximumSide: 65535)) { try await attempt(plan, photo) }
        XCTAssertEqual(try names(), ["locked.png", "taken.png"])
    }

    /// 各格式的單邊上限是實測的：剛好到上限寫得出來也讀得回來。
    func testLongestSides() async throws {
        for format in OutputFormat.writable {
            let side = format.maximumSide
            let strip = Samples(width: side, height: 16, channels: 1) { x, _, _ in x % 200 }
            let url = try writeImage([(strip.image(), [:])], type: .png, to: "strip-\(format).png")
            let result = try await samples(export(url, format))
            XCTAssertEqual([result.width, result.height], [side, 16], "\(format)")
        }
    }

    func testCancellation() async throws {
        let photo = TestSamples.url("large/large_8000x6000.jpg"), output = file("out.png")
        let plan = try await plan(photo, .png)
        let immediately = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await ImageExporter.write(plan, from: photo.path, to: output)
        }
        await assertCancelled { try await immediately.value }
        // 做到一半。取消的時間點不固定，但不論停在哪裡都不留檔案。
        let halfway = Task { try await ImageExporter.write(plan, from: photo.path, to: output) }
        await Task.yield()
        halfway.cancel()
        await assertCancelled { try await halfway.value }
        XCTAssertEqual(try names(), [])
    }

    /// 連續匯出不可以越用越多記憶體。輸出的緩衝區邊寫邊長大時，放掉的舊區塊系統不會馬上收回，每一張會多留一份輸出檔的大小。
    func testRepeatedExportsDoNotPileUpMemory() async throws {
        // 雜訊壓不小，輸出檔和原始像素差不多大（約 8 MB）。
        let url = try writeImage([(noise(1600, 1200, 4).image(), [:])], type: .png, to: "noise.png")
        let plan = try await plan(url, .tiff)
        var footprints: [Double] = []
        for index in 0..<9 {
            let output = file("repeat-\(index).tiff")
            try await ImageExporter.write(plan, from: url.path, to: output)
            try FileManager.default.removeItem(at: output)
            footprints.append(Self.footprint())
        }
        // 前幾次有一次性的配置，從第 4 次之後比。緩衝區沒有先留容量時，這裡會多出 40 MB 左右。
        XCTAssertLessThan(footprints[8] - footprints[3], 15, "每次匯出後的記憶體（MB）：\(footprints.map { Int($0) })")
    }

    /// 這個程序目前佔用的記憶體（MB），和「活動監視器」看到的相同。
    private static func footprint() -> Double {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? Double(usage.ri_phys_footprint) / 1_048_576 : 0
    }

    /// 和檔案層接起來，就是匯出的流程。
    func testExportIntoFolder() async throws {
        let photo = TestSamples.url("orientation/o6.jpg"), folder = try XCTUnwrap(directory)
        let source = try await ExportSource.load(path: photo.path)
        XCTAssertEqual(source, ExportSource(fileName: "o6.jpg", pixelSize: PixelSize(width: 300, height: 200), typeIdentifier: "public.jpeg", hasAlpha: false))
        let edit = EditState(imageSize: source.pixelSize, ratio: .square).rotatedRight()
        let plan = ExportPlan(source: source, edit: edit, settings: ExportSettings(size: .percent(50)))
        for name in ["o6.jpg", "o6-2.jpg"] {
            let result = try await NewFile.create(named: plan.fileName, in: folder) { try await ImageExporter.write(plan, from: photo.path, to: $0) }
            XCTAssertEqual(result.lastPathComponent, name)
            XCTAssertEqual([try image(result).width, try image(result).height], [100, 100])
        }
        await assertThrows(ExportError.sourceMissing) {
            _ = try await NewFile.create(named: plan.fileName, in: folder) { try await ImageExporter.write(plan, from: "/gone/a.jpg", to: $0) }
        }
        XCTAssertEqual(try names(), ["o6.jpg", "o6-2.jpg"])
    }
}

private extension Samples {
    var size: PixelSize { PixelSize(width: width, height: height) }
}
