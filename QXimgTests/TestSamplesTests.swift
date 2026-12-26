import CoreGraphics
import ImageIO
import XCTest

/// `Scripts/make-test-samples.sh` 產生的測試圖。`Scripts/build.sh test` 會先產生好，並用環境變數告訴測試放在哪裡；
/// 從 Xcode 執行時沒有這個變數，改用專案裡的 `build/test-samples`。
enum TestSamples {
    static let root = ProcessInfo.processInfo.environment["QXIMG_TEST_SAMPLES"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
    } ?? URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("build/test-samples", isDirectory: true)

    static func url(_ path: String) -> URL { root.appendingPathComponent(path) }
}

/// 確認測試圖本身是對的，其他測試才能放心拿來當標準答案。
final class TestSamplesTests: XCTestCase {
    private func source(_ path: String) throws -> CGImageSource {
        let url = TestSamples.url(path)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw NSError(domain: "TestSamples", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "沒有 \(path)，請先執行 Scripts/make-test-samples.sh"])
        }
        return try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil), path)
    }

    private func properties(_ source: CGImageSource, at index: Int = 0) -> [CFString: Any] {
        CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
    }

    private func image(_ path: String) throws -> CGImage {
        try XCTUnwrap(CGImageSourceCreateImageAtIndex(source(path), 0, nil), path)
    }

    /// 轉成 sRGB 的 RGBA（預乘 alpha），(0, 0) 在左上角。
    private func pixels(_ image: CGImage) throws -> (Int, Int) -> [Int] {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try XCTUnwrap(CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return { [bytes] x, y in (0..<4).map { Int(bytes[(y * width + x) * 4 + $0]) } }
    }

    private func assertClose(_ actual: [Int], _ expected: [Int], tolerance: Int = 12, _ message: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(zip(actual, expected).allSatisfy { abs($0 - $1) <= tolerance },
                      "\(message)：\(actual) 應為 \(expected)", file: file, line: line)
    }

    // MARK: 方向

    func testPortraitSample() throws {
        let source = try source("portrait/portrait_2000x3000.jpg"), info = properties(source)
        XCTAssertEqual(info[kCGImagePropertyOrientation] as? Int, 6)
        XCTAssertEqual([info[kCGImagePropertyPixelWidth] as? Int, info[kCGImagePropertyPixelHeight] as? Int], [3000, 2000])
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 300] as CFDictionary
        let shown = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, options))
        XCTAssertEqual([shown.width, shown.height], [200, 300])
        // 漸層的藍色在左上最多、右下最少。
        let pixel = try pixels(shown)
        XCTAssertGreaterThan(pixel(5, 5)[2], 200)
        XCTAssertLessThan(pixel(195, 295)[2], 60)
        XCTAssertGreaterThan(pixel(195, 5)[0], 200)
    }

    func testOrientationSamplesLookIdenticalOnceApplied() throws {
        for orientation in 1...8 {
            let name = "o\(orientation).jpg"
            let source = try source("orientation/" + name)
            let info = properties(source)
            XCTAssertEqual(info[kCGImagePropertyOrientation] as? Int, orientation, name)
            // 儲存的像素沒有先轉好：方向 5 到 8 是直的。
            let stored = orientation >= 5 ? [200, 300] : [300, 200]
            XCTAssertEqual([info[kCGImagePropertyPixelWidth] as? Int, info[kCGImagePropertyPixelHeight] as? Int], stored, name)

            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: 300] as CFDictionary
            let shown = try XCTUnwrap(CGImageSourceCreateThumbnailAtIndex(source, 0, options), name)
            XCTAssertEqual([shown.width, shown.height], [300, 200], name)
            let pixel = try pixels(shown)
            assertClose(pixel(75, 50), [255, 0, 0, 255], "\(name) 左上應為紅")
            assertClose(pixel(225, 50), [0, 255, 0, 255], "\(name) 右上應為綠")
            assertClose(pixel(75, 150), [0, 0, 255, 255], "\(name) 左下應為藍")
            assertClose(pixel(225, 150), [255, 255, 255, 255], "\(name) 右下應為白")
        }
    }

    // MARK: 動畫

    func testAnimatedGIF() throws {
        let source = try source("animated/anim.gif")
        XCTAssertEqual(CGImageSourceGetCount(source), 10)
        let container = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let gif = container?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        XCTAssertEqual(gif?[kCGImagePropertyGIFLoopCount] as? Int, 0, "無限循環")
        for index in 0..<10 {
            let frame = properties(source, at: index)[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            XCTAssertEqual(try XCTUnwrap(frame?[kCGImagePropertyGIFUnclampedDelayTime] as? Double), 0.1, accuracy: 0.001)
        }
        try assertFramesDiffer(source)
    }

    func testAnimatedPNG() throws {
        let source = try source("animated/anim.png")
        XCTAssertEqual(CGImageSourceGetCount(source), 8)
        for index in 0..<8 {
            let frame = properties(source, at: index)[kCGImagePropertyPNGDictionary] as? [CFString: Any]
            XCTAssertEqual(try XCTUnwrap(frame?[kCGImagePropertyAPNGUnclampedDelayTime] as? Double),
                           index.isMultiple(of: 2) ? 0.1 : 0.2, accuracy: 0.001)
        }
        try assertFramesDiffer(source)
    }

    func testStillGIFHasOneFrame() throws {
        XCTAssertEqual(CGImageSourceGetCount(try source("animated/still.gif")), 1)
    }

    /// 每一格角落的底色都要和前一格明顯不同。
    private func assertFramesDiffer(_ source: CGImageSource) throws {
        var previous: [Int]?
        for index in 0..<CGImageSourceGetCount(source) {
            let color = try pixels(XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil)))(5, 5)
            if let previous {
                XCTAssertGreaterThan(zip(color, previous).map { abs($0 - $1) }.max() ?? 0, 40, "第 \(index) 格和前一格太像")
            }
            previous = color
        }
    }

    // MARK: 一般格式

    func testBasicFormatsAndSizes() throws {
        let expected: [(String, String, Int, Int)] = [
            ("photo_3000x2000.jpg", "public.jpeg", 3000, 2000), ("alpha_800x600.png", "public.png", 800, 600),
            ("small_64x48.png", "public.png", 64, 48), ("wide_p3.png", "public.png", 600, 400),
            ("gray_16bit.tiff", "public.tiff", 512, 256), ("photo.heic", "public.heic", 1200, 800),
            ("photo.avif", "public.avif", 1200, 800), ("photo.bmp", "com.microsoft.bmp", 1200, 800),
        ]
        for (name, type, width, height) in expected {
            let source = try source("basic/" + name)
            XCTAssertEqual(CGImageSourceGetType(source) as String?, type, name)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil), name)
            XCTAssertEqual([image.width, image.height], [width, height], name)
        }
    }

    func testAlphaSample() throws {
        let pixel = try pixels(image("basic/alpha_800x600.png"))
        XCTAssertEqual(pixel(5, 5)[3], 0, "角落完全透明")
        XCTAssertEqual(pixel(300, 300)[3], 255, "圓形不透明")
        XCTAssertEqual(pixel(650, 300)[3], 128, accuracy: 2, "方塊半透明")
    }

    func testWideGamutSample() throws {
        let image = try image("basic/wide_p3.png")
        XCTAssertEqual(image.colorSpace?.isWideGamutRGB, true)
        XCTAssertEqual(properties(try source("basic/wide_p3.png"))[kCGImagePropertyProfileName] as? String, "Display P3")
    }

    func testGray16Sample() throws {
        let image = try image("basic/gray_16bit.tiff")
        XCTAssertEqual(image.bitsPerComponent, 16)
        XCTAssertEqual(image.colorSpace?.model, .monochrome)
    }

    // MARK: 檔名與大圖

    func testNamingFolder() throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: TestSamples.url("naming").path)
        XCTAssertEqual(Set(names), ["img1.png", "img2.png", "img10.png", "IMG_0003.JPG", "圖片 一.png", "a b.png",
                                    ".hidden.png", "notes.txt", "broken.jpg", "album.jpg", "nested"],
                       "FileManager 列資料夾時會自己略過「._」開頭的檔案")
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: TestSamples.url("naming/album.jpg").path, isDirectory: &isDirectory)
                      && isDirectory.boolValue)
        for name in ["broken.jpg", "._img1.png", "notes.txt"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: TestSamples.url("naming/" + name).path), name)
            let source = CGImageSourceCreateWithURL(TestSamples.url("naming/" + name) as CFURL, nil)
            XCTAssertNil(source.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }, "\(name) 不能當成圖片")
        }
    }

    func testLargeSamples() throws {
        for (name, width, height) in [("large_8000x6000.jpg", 8000, 6000), ("large_6000x4000.heic", 6000, 4000),
                                      ("large_5000x5000.png", 5000, 5000), ("huge_20000x1200.png", 20000, 1200)] {
            let info = properties(try source("large/" + name))
            XCTAssertEqual([info[kCGImagePropertyPixelWidth] as? Int, info[kCGImagePropertyPixelHeight] as? Int],
                           [width, height], name)
            let size = try XCTUnwrap(TestSamples.url("large/" + name).resourceValues(forKeys: [.fileSizeKey]).fileSize)
            XCTAssertLessThan(size, 20_000_000, name)
        }
    }
}
