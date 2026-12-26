import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class ImageFormatTests: XCTestCase {
    func testSupportedNames() {
        for name in ["a.jpg", "a.JPG", "a.jpeg", "a.png", "a.PNG", "a.heic", "a.avif", "a.webp", "a.gif", "a.tif", "a.tiff",
                     "a.bmp", "a.psd", "a.cr2", "a.dng", "a.NEF", "圖片 一.png", "a.b.jpg"] {
            XCTAssertTrue(ImageFormat.canOpen(fileNamed: name), name)
        }
    }

    func testUnsupportedNames() {
        for name in ["a.svg", "a.SVG", "a.pdf", "a.txt", "a.mp4", "a.zzz", "README", "jpg", ".jpg", "a.", ""] {
            XCTAssertFalse(ImageFormat.canOpen(fileNamed: name), name)
        }
    }

    /// JPEG XL 這類較新的格式以系統為準：系統能解就能開，不能解就不能開。
    func testNewerFormatsFollowTheSystem() {
        let system = Set(CGImageSourceCopyTypeIdentifiers() as? [String] ?? [])
        XCTAssertEqual(ImageFormat.canOpen(fileNamed: "a.jxl"), system.contains("public.jpeg-xl"))
    }
}

final class ImageDecoderTests: TemporaryFolderTestCase {
    private func decode(_ path: String, _ limit: Int = ImageDecoder.maximumPixelSize) throws -> DecodedImage {
        try ImageDecoder.decode(path: TestSamples.url(path).path, maxPixelSize: limit)
    }

    private func assertQuadrants(_ image: CGImage, _ name: String, tolerance: Int = 12) throws {
        let pixels = try Pixels(image)
        let (w, h) = (image.width, image.height)
        assertClose(pixels[w / 4, h / 4], [255, 0, 0, 255], tolerance: tolerance, "\(name) 左上應為紅")
        assertClose(pixels[w * 3 / 4, h / 4], [0, 255, 0, 255], tolerance: tolerance, "\(name) 右上應為綠")
        assertClose(pixels[w / 4, h * 3 / 4], [0, 0, 255, 255], tolerance: tolerance, "\(name) 左下應為藍")
        assertClose(pixels[w * 3 / 4, h * 3 / 4], [255, 255, 255, 255], tolerance: tolerance, "\(name) 右下應為白")
    }

    // MARK: 方向與尺寸

    func testOrientationAtEveryLevel() throws {
        for orientation in 1...8 {
            for (limit, width, height) in [(160, 160, 107), (240, 240, 160), (1920, 300, 200), (16384, 300, 200)] {
                let name = "o\(orientation) 上限 \(limit)"
                let result = try decode("orientation/o\(orientation).jpg", limit)
                XCTAssertEqual(result.pixelSize, PixelSize(width: 300, height: 200), name)
                XCTAssertEqual(result.image.width, width, name)
                XCTAssertEqual(result.image.height, height, accuracy: 1, name)
                XCTAssertEqual(result.wasDownscaled, limit < 300, name)
                try assertQuadrants(result.image, name)
            }
        }
    }

    /// 水平與垂直 DPI 不同時，系統的縮圖功能會把圖拉寬或壓扁；規格以像素為準。
    func testUnequalDPIKeepsPixelProportions() throws {
        let upright = try decode("orientation/o1.jpg").image
        for orientation in 1...8 {
            // 儲存的像素：把正的圖反向轉回去，等同於 orientation/ 裡的測試圖。
            let stored = try XCTUnwrap(CGImageSourceCreateImageAtIndex(
                ImageDecoder.openSource(path: TestSamples.url("orientation/o\(orientation).jpg").path), 0, nil))
            let url = try writeImage([(stored, [kCGImagePropertyOrientation: orientation, kCGImagePropertyDPIWidth: 72,
                                                kCGImagePropertyDPIHeight: 144])], type: .tiff, to: "o\(orientation).tiff")
            for (limit, width, height) in [(150, 150, 100), (16384, upright.width, upright.height)] {
                let result = try ImageDecoder.decode(path: url.path, maxPixelSize: limit)
                let name = "方向 \(orientation) 上限 \(limit)"
                XCTAssertEqual([result.image.width, result.image.height], [width, height], name)
                XCTAssertEqual(result.pixelSize, PixelSize(width: 300, height: 200), name)
                try assertQuadrants(result.image, name)
            }
        }
    }

    func testRespectsLimitWithoutEnlarging() throws {
        let photo = try decode("basic/photo_3000x2000.jpg", 1000)
        XCTAssertEqual(photo.image.width, 1000)
        XCTAssertEqual(photo.image.height, 667, accuracy: 1)
        XCTAssertEqual(photo.pixelSize, PixelSize(width: 3000, height: 2000))
        XCTAssertTrue(photo.wasDownscaled)

        let small = try decode("basic/small_64x48.png", 1000)
        XCTAssertEqual([small.image.width, small.image.height], [64, 48])
        XCTAssertFalse(small.wasDownscaled)
    }

    func testFullLevelStaysWithinTextureLimit() throws {
        let huge = try decode("large/huge_20000x1200.png", 100_000)
        XCTAssertEqual(huge.image.width, 16384)
        XCTAssertEqual(huge.image.height, 983, accuracy: 1)
        XCTAssertEqual(huge.pixelSize, PixelSize(width: 20000, height: 1200))
        XCTAssertTrue(huge.wasDownscaled)
    }

    // MARK: 顏色

    func testKeepsColorProfileBitDepthAndAlpha() throws {
        for limit in [160, 16384] {
            let wide = try decode("basic/wide_p3.png", limit).image
            XCTAssertEqual(wide.colorSpace?.name, CGColorSpace.displayP3, "\(limit)")

            let gray = try decode("basic/gray_16bit.tiff", limit).image
            XCTAssertEqual(gray.bitsPerComponent, 16, "\(limit)")
            XCTAssertEqual(gray.colorSpace?.model, .monochrome, "\(limit)")

            let alpha = try decode("basic/alpha_800x600.png", limit).image
            let pixels = try Pixels(alpha)
            let scale = Double(alpha.width) / 800
            XCTAssertEqual(pixels[2, 2][3], 0, "角落完全透明 \(limit)")
            XCTAssertEqual(pixels[Int(300 * scale), Int(300 * scale)][3], 255, "圓形不透明 \(limit)")
            XCTAssertEqual(pixels[Int(650 * scale), Int(300 * scale)][3], 128, accuracy: 3, "方塊半透明 \(limit)")
        }
    }

    // MARK: 格式

    func testDecodesCommonFormats() throws {
        for (path, width, height, animated) in [
            ("basic/photo.heic", 1200, 800, false), ("basic/photo.avif", 1200, 800, false),
            ("basic/photo.bmp", 1200, 800, false), ("basic/gray_16bit.tiff", 512, 256, false),
            ("animated/still.gif", 240, 160, false), ("animated/anim.gif", 240, 160, true),
            ("animated/anim.png", 240, 160, true),
        ] {
            let result = try decode(path)
            XCTAssertEqual([result.image.width, result.image.height], [width, height], path)
            XCTAssertEqual(result.isAnimated, animated, path)
        }
    }

    // MARK: 錯誤

    func testErrors() async throws {
        await assertThrows(ImageDecodeError.corrupted) { _ = try decode("naming/broken.jpg") }
        await assertThrows(ImageDecodeError.unsupportedFormat) { _ = try decode("naming/notes.txt") }
        await assertThrows(ImageDecodeError.fileNotFound) { _ = try decode("naming/不存在.jpg") }
        let empty = try write("", to: "empty.png")
        await assertThrows(ImageDecodeError.corrupted) { _ = try ImageDecoder.decode(path: empty.path, maxPixelSize: 100) }
        let locked = try write("x", to: "locked.png")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        await assertThrows(ImageDecodeError.notReadable) { _ = try ImageDecoder.decode(path: locked.path, maxPixelSize: 100) }
    }
}

final class ImageInfoTests: TemporaryFolderTestCase {
    func testPixelSizeAppliesOrientation() async throws {
        for orientation in 1...8 {
            let info = try await ImageInfo.load(path: TestSamples.url("orientation/o\(orientation).jpg").path)
            XCTAssertEqual(info.pixelSize, PixelSize(width: 300, height: 200), "o\(orientation)")
        }
    }

    func testCaptureAndLocation() async throws {
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: 6, kCGImagePropertyDPIWidth: 300, kCGImagePropertyDPIHeight: 300,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "Canon", kCGImagePropertyTIFFModel: "Canon EOS R5"],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: "RF50mm F1.8 STM", kCGImagePropertyExifFocalLength: 50.0,
                kCGImagePropertyExifFNumber: 1.8, kCGImagePropertyExifExposureTime: 0.004,
                kCGImagePropertyExifISOSpeedRatings: [400], kCGImagePropertyExifDateTimeOriginal: "2024:05:06 07:08:09",
            ] as [CFString: Any],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 25.0337, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 121.5645, kCGImagePropertyGPSLongitudeRef: "E",
            ] as [CFString: Any],
        ]
        let url = try writeImage([(solidImage(), properties)], type: .jpeg, to: "exif.jpg")
        let info = try await ImageInfo.load(path: url.path)
        XCTAssertEqual(info.pixelSize, PixelSize(width: 20, height: 40))
        XCTAssertEqual(info.resolution, .init(horizontal: 300, vertical: 300))
        XCTAssertEqual(info.capture.camera, "Canon EOS R5", "型號已含廠牌時不重複")
        XCTAssertEqual(info.capture.lens, "RF50mm F1.8 STM")
        XCTAssertEqual(info.capture.focalLength, 50)
        XCTAssertEqual(try XCTUnwrap(info.capture.aperture), 1.8, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(info.capture.exposureTime), 0.004, accuracy: 0.00001)
        XCTAssertEqual(info.capture.iso, 400)
        XCTAssertEqual(info.capture.date, DateComponents(year: 2024, month: 5, day: 6, hour: 7, minute: 8, second: 9))
        XCTAssertTrue(info.hasLocation)

        var text = ""
        dump(info, to: &text)
        for coordinate in ["25.03", "121.56"] { XCTAssertFalse(text.contains(coordinate), "座標不能留在結構裡") }
    }

    func testBasicFields() async throws {
        let url = TestSamples.url("basic/wide_p3.png")
        let info = try await ImageInfo.load(path: url.path)
        XCTAssertEqual(info.typeIdentifier, "public.png")
        XCTAssertFalse(try XCTUnwrap(info.kind).isEmpty)
        XCTAssertEqual(info.colorProfile, "Display P3")
        XCTAssertEqual(info.colorModel, "RGB")
        XCTAssertEqual(info.bitsPerComponent, 8)
        XCTAssertEqual(info.fileSize, try url.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertNotNil(info.creationDate)
        XCTAssertNotNil(info.modificationDate)
        XCTAssertEqual(info.capture, ImageInfo.Capture())
        XCTAssertFalse(info.hasLocation)
        XCTAssertEqual(info.frameCount, 1)
        XCTAssertNil(info.duration)

        let animated = try await ImageInfo.load(path: TestSamples.url("animated/anim.png").path)
        XCTAssertEqual(animated.frameCount, 8)
        XCTAssertEqual(try XCTUnwrap(animated.duration), 1.2, accuracy: 0.001)
        await assertThrows(ImageDecodeError.corrupted) {
            _ = try await ImageInfo.load(path: TestSamples.url("naming/broken.jpg").path)
        }
    }

    func testDateParsing() {
        XCTAssertNil(ImageInfo.dateComponents("0000:00:00 00:00:00"))
        XCTAssertNil(ImageInfo.dateComponents("    :  :     :  :  "))
        XCTAssertNil(ImageInfo.dateComponents("2024"))
    }
}
