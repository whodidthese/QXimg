import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

/// 標記輸出成檔案的結果，逐點比對。每一條對應標記規格「輸出」與「馬賽克」的一項要求。
final class MarkupExportTests: TemporaryFolderTestCase {
    private var count = 0

    // MARK: 工具

    private func plan(_ url: URL, _ format: OutputFormat = .png, _ markups: [Markup], rotation: Rotation = .none, crop: CropRect? = nil,
                      size: OutputSize = .original) async throws -> ExportPlan {
        let source = try await ExportSource.load(path: url.path)
        var plan = ExportPlan(source: source, edit: nil, settings: ExportSettings(format: .format(format)))
        plan.rotation = rotation
        plan.crop = crop
        plan.markups = markups
        plan.outputSize = size.applied(to: crop?.size ?? (rotation.swapsSides ? source.pixelSize.swapped : source.pixelSize))
        return plan
    }

    private func export(_ url: URL, _ format: OutputFormat = .png, _ markups: [Markup], rotation: Rotation = .none, crop: CropRect? = nil,
                        size: OutputSize = .original, frame: Int? = nil) async throws -> CGImage {
        let plan = try await plan(url, format, markups, rotation: rotation, crop: crop, size: size)
        count += 1
        let output = file("out-\(count).\(format.defaultExtension)")
        try await ImageExporter.write(plan, from: url.path, frame: frame, to: output)
        return try image(output)
    }

    private func image(_ url: URL, frame: Int = 0) throws -> CGImage {
        try XCTUnwrap(CGImageSourceCreateImageAtIndex(ImageDecoder.openSource(path: url.path), frame, nil))
    }

    private func noise(_ width: Int, _ height: Int, _ channels: Int, bits: Int = 8) -> Samples {
        var random = SeededRandom(state: UInt64(width * 31 + channels * 7 + bits))
        return Samples(width: width, height: height, channels: channels, bits: bits) { _, _, _ in Int.random(in: 0..<(1 << bits), using: &random) }
    }

    private func save(_ samples: Samples, _ type: UTType = .png, space: CFString? = nil) throws -> URL {
        count += 1
        return try writeImage([(samples.image(space), [:])], type: type, to: "source-\(count).\(type.preferredFilenameExtension!)")
    }

    private func flat(_ width: Int, _ height: Int, _ color: [Int], bits: Int = 8) -> Samples {
        Samples(width: width, height: height, channels: color.count, bits: bits) { _, _, c in color[c] }
    }

    private func point(_ x: Double, _ y: Double) -> MarkupPoint { MarkupPoint(x: x, y: y) }

    private func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> MarkupRect {
        MarkupRect(CGRect(x: x, y: y, width: width, height: height))
    }

    /// 每一種工具都有。適合 640×560 左右的圖，跨過 512 像素的分塊邊界。
    private func everything(_ canvas: PixelSize) throws -> [Markup] {
        func style(_ color: MarkupColor, _ size: MarkupSize = .large) -> MarkupStyle { MarkupStyle(color: color, size: size) }
        return [
            Markup(shape: .arrow(from: point(30.3, 40.7), to: point(260.2, 150.1)), style: style(.red)),
            Markup(shape: .rectangle(rect(40.5, 200.25, 180, 90.5)), style: style(.blue)),
            Markup(shape: .ellipse(rect(300.1, 60.2, 230.3, 100.4)), style: style(.purple)),
            Markup(shape: .line(from: point(500, 540), to: point(530.5, 10.5)), style: style(.black, .small)),
            Markup(shape: .pen((0..<60).map { point(20 + Double($0) * 9, 400 + 60 * sin(Double($0) / 4)) }), style: style(.green)),
            Markup(shape: .highlighter([point(100, 100), point(400, 120), point(200, 220), point(300, 80)]), style: style(.yellow)),
            Markup(shape: .mosaic(CropRect(x: 201, y: 153, width: 203, height: 177))),
            try XCTUnwrap(Markup.text("Ag 標記\n😀 字", at: CGPoint(x: 330.4, y: 480.6), style: style(.orange), canvas: canvas)),
        ]
    }

    /// 馬賽克以外的標記畫在透明的背景上，alpha 是 0 的地方就是沒有蓋到。
    ///
    /// 用 16 位元：邊緣只蓋到千分之一的像素，在 8 位元裡會變成 0。
    private func coverage(_ markups: [Markup], _ canvas: PixelSize) throws -> [UInt16] {
        let context = try upright(canvas, .premultipliedLast, bits: 16)
        markups.draw(in: context, canvas: canvas)
        let values = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt16.self), stride = context.bytesPerRow / 2
        return (0..<canvas.width * canvas.height).map { values[$0 / canvas.width * stride + $0 % canvas.width * 4 + 3] }
    }

    /// 座標是「像素、左上角為原點、y 向下」的 sRGB `CGContext`。
    private func upright(_ size: PixelSize, _ alpha: CGImageAlphaInfo, bits: Int = 8) throws -> CGContext {
        let order = bits == 16 ? CGBitmapInfo.byteOrder16Little.rawValue : 0
        let context = try XCTUnwrap(CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: bits, bytesPerRow: 0,
                                              space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)), bitmapInfo: alpha.rawValue | order))
        context.translateBy(x: 0, y: Double(size.height))
        context.scaleBy(x: 1, y: -1)
        return context
    }

    /// 沒有蓋到、也沒有緊鄰筆畫的像素，值一定完全相同。
    ///
    /// 緊鄰筆畫的要另外看：同一條線畫在大小不同的 `CGContext` 裡，邊緣的覆蓋率可能是 0，也可能是 1/255（CoreGraphics 的捨入，
    /// macOS 27 實測，640×560 的圖約 1 個像素），所以遮罩和輸出在那裡可以不一致，但只能有幾個，而且只差最小的一級。
    private func assertUntouched(_ indices: [Int], _ covered: [UInt16], width: Int, difference: (Int) -> Int, step: Int,
                                 _ message: String = "", line: UInt = #line) {
        var wrong = 0, borderline = 0
        for pixel in indices where covered[pixel] == 0 {
            let x = pixel % width, neighbors = [pixel - width, pixel + width, x > 0 ? pixel - 1 : pixel, x < width - 1 ? pixel + 1 : pixel]
            let isAdjacent = neighbors.contains { covered.indices.contains($0) && covered[$0] > 0 }
            if isAdjacent, difference(pixel) <= step { borderline += 1 } else { wrong += 1 }
        }
        XCTAssertEqual(wrong, 0, message, line: line)
        XCTAssertLessThanOrEqual(borderline, 3, message, line: line)
    }

    private func isInside(_ rect: CropRect, _ x: Int, _ y: Int) -> Bool {
        x >= rect.x && y >= rect.y && x < rect.x + rect.width && y < rect.y + rect.height
    }

    // MARK: 沒有蓋到的像素

    func testUncoveredPixelsKeepEveryValue() async throws {
        let canvas = PixelSize(width: 640, height: 560), markups = try everything(canvas)
        let covered = try coverage(markups, canvas), mosaic = CropRect(x: 201, y: 153, width: 203, height: 177)
        XCTAssertGreaterThan(covered.count { $0 == 0 }, covered.count / 2)
        for (channels, bits) in [(4, 8), (3, 8), (4, 16), (3, 16)] {
            for (type, format) in [(UTType.png, OutputFormat.png), (.tiff, .tiff)] {
                let url = try save(noise(640, 560, channels, bits: bits), type)
                let plain = try await Samples(export(url, format, [])), marked = try await Samples(export(url, format, markups))
                XCTAssertEqual([marked.channels, marked.bits], [channels, bits])
                XCTAssertEqual(plain.values.count, marked.values.count)
                var changed: Set<Int> = []
                for i in plain.values.indices where plain.values[i] != marked.values[i] { changed.insert(i / channels) }
                // 不預乘的來源在很透明的地方，顏色會跟著標記大幅改變，所以只對不透明的圖看差多少。
                assertUntouched(changed.filter { !isInside(mosaic, $0 % 640, $0 / 640) }, covered, width: 640, difference: { pixel in
                    channels == 4 ? 0 : (0..<channels).map { abs(Int(plain.values[pixel * channels + $0]) - Int(marked.values[pixel * channels + $0])) }.max()!
                }, step: bits == 8 ? 1 : 257, "\(channels) 色版 \(bits) 位元 \(format)")
                XCTAssertGreaterThan(changed.count, 10000)
            }
        }
    }

    /// 儲存的就是預乘的來源。
    func testUncoveredPremultipliedPixels() async throws {
        let straight = noise(640, 560, 4)
        var bytes = straight.values.map { UInt8($0) }
        for i in 0..<640 * 560 { for c in 0..<3 { bytes[i * 4 + c] = UInt8(Int(bytes[i * 4 + c]) * Int(bytes[i * 4 + 3]) / 255) } }
        let source = try XCTUnwrap(CGImage(
            width: 640, height: 560, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 2560, space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData)), decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = try writeImage([(source, [:])], type: .tiff, to: "premultiplied.tiff")
        let canvas = PixelSize(width: 640, height: 560), markups = try everything(canvas), covered = try coverage(markups, canvas)
        let result = try await export(url, .tiff, markups)
        XCTAssertEqual(result.alphaInfo, .premultipliedLast)
        let data = try XCTUnwrap(result.dataProvider?.data as Data?), mosaic = CropRect(x: 201, y: 153, width: 203, height: 177)
        var changed: [Int] = [], invalid = 0
        func difference(_ i: Int) -> Int {
            let at = i / 640 * result.bytesPerRow + i % 640 * 4
            return (0..<4).map { abs(Int(data[at + $0]) - Int(bytes[i * 4 + $0])) }.max()!
        }
        for i in 0..<covered.count {
            let at = i / 640 * result.bytesPerRow + i % 640 * 4
            if max(data[at], data[at + 1], data[at + 2]) > data[at + 3] { invalid += 1 }
            if covered[i] == 0, !isInside(mosaic, i % 640, i / 640), difference(i) > 0 { changed.append(i) }
        }
        XCTAssertEqual(invalid, 0, "預乘的顏色不可以超過透明度")
        assertUntouched(changed, covered, width: 640, difference: difference, step: 1)
    }

    // MARK: 裁切、方向、縮小

    func testCroppingEqualsCuttingTheWholeOutput() async throws {
        let canvas = PixelSize(width: 640, height: 560)
        for (channels, bits) in [(4, 8), (3, 16)] {
            let url = try save(noise(640, 560, channels, bits: bits))
            for rotation in Rotation.allCases {
                let size = rotation.swapsSides ? canvas.swapped : canvas
                let markups = try everything(size)
                let whole = try await Samples(export(url, markups, rotation: rotation))
                for crop in [CropRect(x: 207, y: 161, width: 311, height: 333), CropRect(x: 300, y: 200, width: 16, height: 16), CropRect(x: 0, y: 505, width: 550, height: 20)] {
                    let part = try await Samples(export(url, markups, rotation: rotation, crop: crop))
                    XCTAssertTrue(part == whole.edited(.none, crop), "\(channels) \(bits) \(rotation) \(crop)")
                }
            }
        }
    }

    private func export(_ url: URL, _ markups: [Markup], rotation: Rotation = .none, crop: CropRect? = nil) async throws -> CGImage {
        try await export(url, .png, markups, rotation: rotation, crop: crop)
    }

    /// 儲存的方向與旋轉都不影響結果：和「先把像素轉正再加標記」逐點相同。
    func testOrientationsAndRotations() async throws {
        let upright = noise(97, 74, 4)
        for rotation in Rotation.allCases {
            let turned = upright.edited(rotation, nil), canvas = PixelSize(width: turned.width, height: turned.height)
            let markups = [
                Markup(shape: .mosaic(CropRect(x: 3, y: 5, width: 45, height: 30))),
                Markup(shape: .arrow(from: point(10.5, 60), to: point(60.2, 20.4))),
                Markup(shape: .highlighter([point(5, 50), point(70, 55)])),
                try XCTUnwrap(Markup.text("Fg", at: CGPoint(x: 40, y: 8), style: MarkupStyle(size: .large), canvas: canvas)),
            ]
            let expected = try await Samples(export(try save(turned), markups))
            for orientation in 1...8 {
                let transform = PixelTransform(orientation: orientation, rotation: .none)
                let stored = transform.rotation.swapsSides ? PixelSize(width: 74, height: 97) : PixelSize(width: 97, height: 74)
                let samples = Samples(width: stored.width, height: stored.height, channels: 4) { x, y, c in
                    let shown = transform.canvasRect(of: CropRect(x: x, y: y, width: 1, height: 1), stored: stored)
                    return upright[shown.x, shown.y][c]
                }
                let url = try writeImage([(samples.image(), [kCGImagePropertyOrientation: orientation])], type: .tiff, to: "o\(orientation)-\(rotation.rawValue).tiff")
                let plain = try await Samples(export(url, [], rotation: rotation))
                XCTAssertTrue(plain == turned, "測試圖本身 \(orientation) \(rotation)")
                let result = try await Samples(export(url, markups, rotation: rotation))
                XCTAssertTrue(result == expected, "方向 \(orientation) \(rotation)")
            }
        }
    }

    /// 位置與粗細：單色的框逐點檢查。
    func testExactPosition() async throws {
        let url = try save(flat(400, 300, [10, 20, 30]))
        // 長邊 400：中的粗細是 2，中心線在整數座標時剛好蓋住兩個像素。
        let result = try await Samples(export(url, [Markup(shape: .rectangle(rect(50, 60, 100, 40)), style: MarkupStyle(color: .blue))]))
        for y in 0..<300 {
            for x in 0..<400 {
                let outer = x >= 49 && x < 151 && y >= 59 && y < 101, inner = x >= 51 && x < 149 && y >= 61 && y < 99
                XCTAssertEqual(result[x, y], outer && !inner ? [0, 122, 255] : [10, 20, 30], "(\(x), \(y))")
            }
        }
    }

    func testScalingHappensAfterMarkup() async throws {
        let canvas = PixelSize(width: 640, height: 560), markups = try everything(canvas)
        let url = try save(noise(640, 560, 4))
        let whole = try await save(Samples(export(url, markups)))
        let direct = try await Samples(export(url, .png, markups, size: .percent(40)))
        let after = try await Samples(export(whole, .png, [], size: .percent(40)))
        XCTAssertTrue(direct == after)
        XCTAssertEqual([direct.width, direct.height], [256, 224])
    }

    // MARK: 畫面與輸出一致

    func testScreenMatchesOutput() async throws {
        let canvas = PixelSize(width: 640, height: 560), markups = try everything(canvas)
        let source = Samples(width: 640, height: 560, channels: 3) { x, y, c in [x * 255 / 640, y * 255 / 560, (x / 8 + y / 8) % 2 * 200][c] }
        let output = try await Samples(export(try save(source), markups))
        let context = try upright(canvas, .noneSkipLast), image = try source.image()
        context.saveGState()
        context.translateBy(x: 0, y: 560)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: 640, height: 560))
        context.restoreGState()
        var mosaics: [Markup.ID: MosaicPreview] = [:]
        for markup in markups {
            guard case .mosaic(let rect) = markup.shape else { continue }
            mosaics[markup.id] = await MosaicPreview.make(rect: rect, image: image, imageSize: canvas, rotation: .none)
        }
        XCTAssertEqual(mosaics.count, 1)
        markups.draw(in: context, canvas: canvas, mosaics: mosaics)
        let screen = try Samples(XCTUnwrap(context.makeImage()))
        let worst = zip(screen.values, output.values).map { abs(Int($0) - Int($1)) }.max()!
        XCTAssertLessThanOrEqual(worst, 2)
    }

    // MARK: 馬賽克

    /// 直接照定義算：每一格的預乘平均。
    private func pixelated(_ source: Samples, _ rects: [CropRect], cell: Int) -> Samples {
        var result = source
        let channels = source.channels, hasAlpha = channels.isMultiple(of: 2)
        for rect in rects {
            for top in stride(from: rect.y, to: rect.y + rect.height, by: cell) {
                for left in stride(from: rect.x, to: rect.x + rect.width, by: cell) {
                    let xs = left..<min(left + cell, rect.x + rect.width), ys = top..<min(top + cell, rect.y + rect.height)
                    var sums = [Double](repeating: 0, count: channels)
                    for y in ys { for x in xs {
                        let pixel = source[x, y], opacity = hasAlpha ? Double(pixel[channels - 1]) : 1
                        for c in 0..<channels { sums[c] += hasAlpha && c == channels - 1 ? opacity : Double(pixel[c]) * opacity }
                    } }
                    let area = Double(xs.count * ys.count), opacity = hasAlpha ? sums[channels - 1] : area
                    for y in ys { for x in xs { for c in 0..<channels {
                        let value = hasAlpha && c == channels - 1 ? sums[c] / area : opacity == 0 ? 0 : sums[c] / opacity
                        result.values[(y * source.width + x) * channels + c] = UInt16(value.rounded())
                    } } }
                }
            }
        }
        return result
    }

    func testMosaicCells() async throws {
        // 長邊 640 的格子是 10；兩個範圍重疊，寬高都不是格子的整數倍。
        let rects = [CropRect(x: 13, y: 7, width: 104, height: 55), CropRect(x: 90, y: 40, width: 37, height: 80)]
        let markups = rects.map { Markup(shape: .mosaic($0)) }
        for (channels, bits) in [(4, 8), (3, 8), (2, 8), (1, 8), (4, 16), (3, 16), (2, 16), (1, 16)] {
            let source = noise(640, 130, channels, bits: bits)
            let result = try await Samples(export(try save(source), markups))
            XCTAssertEqual([result.channels, result.bits], [channels, bits], "灰階維持灰階")
            let expected = pixelated(source, rects, cell: 10)
            // 剛好在一半時，浮點數的捨入可能差 1。
            let worst = zip(result.values, expected.values).map { abs(Int($0) - Int($1)) }.max()!
            XCTAssertLessThanOrEqual(worst, bits == 8 ? 0 : 1, "\(channels) 色版 \(bits) 位元")
        }
    }

    /// 完全透明的像素不會把自己的顏色混進來；單色的圖打上馬賽克還是同一個顏色。
    func testMosaicWithTransparency() async throws {
        let source = Samples(width: 640, height: 40, channels: 4) { x, _, c in x % 2 == 0 ? [200, 100, 50, 255][c] : [0, 255, 0, 0][c] }
        let result = try await Samples(export(try save(source), [Markup(shape: .mosaic(CropRect(x: 0, y: 0, width: 640, height: 40)))]))
        XCTAssertEqual(Set((0..<640).map { result[$0, 20] }), [[200, 100, 50, 128]])
    }

    /// 被裁切框切到的格子仍然是整格的平均；裁切框外的馬賽克沒有影響。
    func testMosaicCutByCrop() async throws {
        let source = noise(640, 200, 3), rect = CropRect(x: 50, y: 50, width: 95, height: 95)
        let markups = [Markup(shape: .mosaic(rect)), Markup(shape: .mosaic(CropRect(x: 400, y: 0, width: 50, height: 50)))]
        let crop = CropRect(x: 57, y: 63, width: 100, height: 71)
        let result = try await Samples(export(try save(source), markups, crop: crop))
        XCTAssertTrue(result == pixelated(source, [rect], cell: 10).edited(.none, crop))
    }

    // MARK: 顏色與透明度

    func testHighlighterDarkensOnlyAcrossStrokes() async throws {
        let url = try save(flat(400, 300, [255, 255, 255]))
        let style = MarkupStyle(color: .yellow, size: .large)  // 粗細 16
        // 每 10 像素一個點，和真的拖曳一樣；點很稀疏時曲線會彎出去。
        let corners = [(50, 100), (300, 100), (300, 200), (200, 200), (200, 30)]
        let track = zip(corners, corners.dropFirst()).flatMap { a, b in
            let steps = max(abs(a.0 - b.0), abs(a.1 - b.1)) / 10
            return (0..<steps).map { point(Double(a.0 + (b.0 - a.0) * $0 / steps), Double(a.1 + (b.1 - a.1) * $0 / steps)) }
        }
        let loop = Markup(shape: .highlighter(track), style: style)
        let line = Markup(shape: .highlighter([point(100, 30), point(100, 200)]), style: style)
        let result = try await Samples(export(url, [loop, line]))
        func over(_ below: [Int]) -> [Int] { zip([255, 204, 0], below).map { Int((Double($0) * 0.4 + Double($1) * 0.6).rounded()) } }
        let once = over([255, 255, 255])
        assertClose(result[150, 100], once, tolerance: 1, "一層")
        assertClose(result[200, 100], once, tolerance: 1, "同一筆交叉的地方")
        assertClose(result[100, 100], over(once), tolerance: 1, "兩筆重疊的地方")
        XCTAssertEqual(result[150, 150], [255, 255, 255])
    }

    func testColorIsConvertedToImageSpace() async throws {
        let markup = Markup(shape: .line(from: point(100, 100), to: point(300, 100)), style: MarkupStyle(size: .large))
        let wide = try await export(try save(flat(400, 200, [0, 0, 0]), space: CGColorSpace.displayP3), [markup])
        XCTAssertEqual(wide.colorSpace?.name, CGColorSpace.displayP3)
        let stored = try Samples(wide)[200, 100]
        let red = try XCTUnwrap(MarkupColor.red.cgColor().converted(to: XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3)), intent: .defaultIntent, options: nil))
        assertClose(stored, try XCTUnwrap(red.components).prefix(3).map { Int(($0 * 255).rounded()) }, tolerance: 1, "P3 的數值")
        XCTAssertNotEqual(stored, [255, 59, 48])
        try assertClose(Array(Pixels(wide)[200, 100].prefix(3)), [255, 59, 48], tolerance: 2, "換回 sRGB 是同一個顏色")
        for color in MarkupColor.allCases {
            let result = try await Samples(export(try save(flat(400, 200, [90, 90, 90], bits: 8)), [markup.with(color: color)]))
            XCTAssertEqual(result[200, 100], [color.hex >> 16, color.hex >> 8 & 255, color.hex & 255], "\(color)")
        }
    }

    func testGrayBecomesSRGBOnlyWhenNeeded() async throws {
        let mosaic = Markup(shape: .mosaic(CropRect(x: 10, y: 10, width: 50, height: 50)))
        let line = Markup(shape: .line(from: point(100, 30), to: point(200, 30)), style: MarkupStyle(size: .large))
        for (channels, bits) in [(1, 8), (2, 8), (1, 16), (2, 16)] {
            let most = (1 << bits) - 1
            let url = try save(Samples(width: 400, height: 60, channels: channels, bits: bits) { x, _, c in c == 1 ? most : x * most / 400 })
            for format in OutputFormat.writable {
                let asGray = !(channels == 2 && format.hasQuality && format.supportsAlpha)
                for markups in [[], [mosaic]] {
                    let model = try await export(url, format, markups).colorSpace?.model
                    XCTAssertEqual(model, asGray ? .monochrome : .rgb, "\(format) \(markups.count)")
                }
                let colored = try await export(url, format, [mosaic, line])
                XCTAssertEqual(colored.colorSpace?.name, CGColorSpace.sRGB, "\(format)")
                try assertClose(Array(Pixels(colored)[150, 30].prefix(3)), [255, 59, 48], tolerance: format.hasQuality ? 12 : 1, "\(format)")
            }
            // 沒有蓋到的地方看起來相同。
            let plain = try await Pixels(export(url, [])), colored = try await Pixels(export(url, [line]))
            for x in stride(from: 5, to: 400, by: 13) { assertClose(colored[x, 5], plain[x, 5], tolerance: 1, "\(channels) \(bits) \(x)") }
        }
    }

    func testMarkupOverTransparency() async throws {
        let style = MarkupStyle(color: .green, size: .large)
        let line = Markup(shape: .line(from: point(50, 50), to: point(350, 50)), style: style)
        let highlighter = Markup(shape: .highlighter([point(50, 100), point(350, 100)]), style: style)
        // 左半透明（底下藏著顏色），右半半透明。
        let source = Samples(width: 400, height: 150, channels: 4) { x, _, c in [200, 10, 90, x < 200 ? 0 : 128][c] }
        let url = try save(source)
        for format in OutputFormat.writable {
            let result = try await Samples(export(url, format, [line, highlighter])), loose = format.hasQuality ? 12 : 1
            if format.supportsAlpha {
                assertClose(result[100, 50], [52, 199, 89, 255], tolerance: loose, "\(format)")
                assertClose(result[300, 50], [52, 199, 89, 255], tolerance: loose, "\(format)")
                assertClose(result[100, 100], [52, 199, 89, 102], tolerance: loose, "\(format)")
                // 0.4 + 0.5 × 0.6 = 0.7
                XCTAssertEqual(result[300, 100][3], 179, accuracy: loose, "\(format)")
                assertClose(result[300, 100], [115, 118, 89, 179], tolerance: loose, "\(format)")
            } else {
                assertClose(result[100, 50], [52, 199, 89], tolerance: loose, "\(format)")
                assertClose(result[100, 10], [255, 255, 255], tolerance: loose, "\(format)")
                assertClose(result[100, 100], [174, 233, 189], tolerance: loose, "\(format)")
            }
        }
    }

    // MARK: 動畫、資料、錯誤

    func testAnimationFrame() async throws {
        let url = TestSamples.url("animated/anim.gif")
        let size = try await ExportSource.load(path: url.path).pixelSize
        let line = Markup(shape: .line(from: point(20, 8), to: point(60, 8)), style: MarkupStyle(size: .large))
        for frame in [0, 5] {
            let plain = try await Samples(export(url, .png, [], frame: frame)), marked = try await Samples(export(url, .png, [line], frame: frame))
            assertClose(Array(marked[40, 8].prefix(3)), [255, 59, 48], tolerance: 1)
            let covered = try coverage([line], size)
            for i in 0..<covered.count where covered[i] == 0 { XCTAssertEqual(plain[i % size.width, i / size.width], marked[i % size.width, i / size.width]) }
        }
    }

    func testDataEqualsFile() async throws {
        let canvas = PixelSize(width: 640, height: 560), url = try save(noise(640, 560, 4)), crop = CropRect(x: 100, y: 90, width: 400, height: 300)
        var plan = try await plan(url, .png, everything(canvas), crop: crop, size: .percent(70))
        let written = file("written.png")
        try await ImageExporter.write(plan, from: url.path, to: written)
        plan.format = .jpeg
        let data = try await ImageExporter.pngData(plan, from: url.path)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, "public.png")
        XCTAssertTrue(try Samples(XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))) == Samples(image(written)))
        await assertThrows(ExportError.sourceMissing) { _ = try await ImageExporter.pngData(plan, from: "/gone/a.png") }
        let cancelled = Task { [plan] in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ImageExporter.pngData(plan, from: url.path)
        }
        await assertCancelled { _ = try await cancelled.value }
    }

    func testErrorsLeaveNoFile() async throws {
        let photo = TestSamples.url("large/large_8000x6000.jpg"), output = file("out.png")
        let markups = [Markup(shape: .line(from: point(0, 0), to: point(8000, 6000))), Markup(shape: .mosaic(CropRect(x: 0, y: 0, width: 4000, height: 4000)))]
        let plan = try await plan(photo, .png, markups)
        await assertThrows(ExportError.sourceMissing) { try await ImageExporter.write(plan, from: file("gone.jpg").path, to: output) }
        await assertThrows(FileOperationError.sourceChanged) {
            try await ImageExporter.write(plan, from: TestSamples.url("basic/alpha_800x600.png").path, to: output)
        }
        let halfway = Task { try await ImageExporter.write(plan, from: photo.path, to: output) }
        await Task.yield()
        halfway.cancel()
        await assertCancelled { try await halfway.value }
        XCTAssertEqual(try names(), [])
    }

    // MARK: 馬賽克的預覽

    func testMosaicPreview() async throws {
        let size = PixelSize(width: 640, height: 400)
        // 平滑的圖加上細節，縮小後的平均才有得比。
        let source = Samples(width: 640, height: 400, channels: 3) { x, y, c in [x * 200 / 640 + (x + y) % 2 * 40, y * 255 / 400, (x + y) * 255 / 1040][c] }
        let url = try save(source), full = try source.image()
        let half = try ImageDecoder.decode(path: url.path, maxPixelSize: 320).image
        XCTAssertEqual(half.width, 320)
        for rotation in Rotation.allCases {
            let rect = CropRect(x: 33, y: 41, width: 204, height: 95), markup = Markup(shape: .mosaic(rect))
            let output = try await Samples(export(url, [markup], rotation: rotation))
            for (image, tolerance) in [(full, 1), (half, 8)] {
                let made = await MosaicPreview.make(rect: rect, image: image, imageSize: size, rotation: rotation)
                let preview = try XCTUnwrap(made)
                XCTAssertEqual([preview.image.width, preview.image.height], [21, 10])
                XCTAssertEqual(preview.frame, CGRect(x: 33, y: 41, width: 210, height: 100))
                XCTAssertEqual(preview.clip, rect.cgRect)
                let colors = try Pixels(preview.image)
                for row in 0..<10 { for column in 0..<21 {
                    assertClose(Array(colors[column, row].prefix(3)), output[33 + column * 10, 41 + row * 10], tolerance: tolerance, "\(rotation) \(image.width) (\(column), \(row))")
                } }
            }
        }
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await MosaicPreview.make(rect: CropRect(x: 0, y: 0, width: 9, height: 9), image: full, imageSize: size, rotation: .none)
        }
        let result = await cancelled.value
        XCTAssertNil(result)
    }

    /// 解出來的尺寸和檔頭差幾個像素時（部分 RAW），標記照比例換算。沒有這種測試檔，只驗證計算。
    func testScaledMarkup() {
        let line = Markup(shape: .line(from: point(0, 0), to: point(4000, 3000))).scaled(x: 4008.0 / 4000, y: 3006.0 / 3000)
        XCTAssertEqual(line.shape, .line(from: point(0, 0), to: point(4008, 3006)))
        XCTAssertEqual(Markup(shape: .mosaic(CropRect(x: 2000, y: 0, width: 2000, height: 3000))).scaled(x: 4008.0 / 4000, y: 1).shape,
                       .mosaic(CropRect(x: 2004, y: 0, width: 2004, height: 3000)))
    }
}
