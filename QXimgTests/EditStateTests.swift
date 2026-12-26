import CoreGraphics
import ImageIO
import XCTest

/// 固定種子的亂數，每次執行的內容都相同。
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state ^= state << 13; state ^= state >> 7; state ^= state << 17
        return state
    }
}

final class EditStateTests: XCTestCase {
    private let sizes = [(1, 1), (1, 9), (7, 5), (15, 15), (16, 16), (17, 33), (31, 8), (101, 67), (640, 480), (1921, 1081),
                         (4000, 3000), (3000, 4001), (20000, 40), (13, 9000), (30000, 3)]
        .map { PixelSize(width: $0.0, height: $0.1) }

    private func size(_ width: Int, _ height: Int) -> PixelSize { PixelSize(width: width, height: height) }
    private func rect(_ x: Int, _ y: Int, _ width: Int, _ height: Int) -> CropRect { CropRect(x: x, y: y, width: width, height: height) }

    /// 規則以測試自己的算法檢查，不使用 `CropSizes`。
    private func assertValid(_ state: EditState, _ message: @autoclosure () -> String, file: StaticString = #filePath, line: UInt = #line) {
        let crop = state.crop, canvas = state.canvasSize
        XCTAssertTrue(crop.x >= 0 && crop.y >= 0 && crop.width >= 1 && crop.height >= 1
            && crop.x + crop.width <= canvas.width && crop.y + crop.height <= canvas.height,
            "超出圖片 \(crop) \(canvas) \(message())", file: file, line: line)
        let isLargeEnough = crop.width >= min(16, canvas.width) && crop.height >= min(16, canvas.height)
        if let units = state.ratio.units {
            let most = min(canvas.width / units.width, canvas.height / units.height)
            if most >= 1 {
                XCTAssertTrue(crop.width % units.width == 0 && crop.width / units.width * units.height == crop.height,
                              "不是整數倍 \(crop) \(state.ratio) \(message())", file: file, line: line)
                // 圖片放不下 16 像素的框時，要是放得下的最大那一個。
                XCTAssertTrue((crop.width >= 16 && crop.height >= 16) || crop.width / units.width == most,
                              "太小 \(crop) \(canvas) \(message())", file: file, line: line)
            } else {
                XCTAssertTrue(crop.width == canvas.width || crop.height == canvas.height, "\(crop) \(message())", file: file, line: line)
            }
        } else {
            XCTAssertTrue(isLargeEnough, "太小 \(crop) \(canvas) \(message())", file: file, line: line)
            if state.ratio == .original {
                // 誤差不超過一個像素。
                let exact = Double(crop.width) * Double(canvas.height) / Double(canvas.width)
                let other = Double(crop.height) * Double(canvas.width) / Double(canvas.height)
                XCTAssertTrue(abs(Double(crop.height) - exact) <= 1 || abs(Double(crop.width) - other) <= 1,
                              "比例不對 \(crop) \(canvas) \(message())", file: file, line: line)
            }
        }
    }

    // MARK: 拖曳

    func testRandomDragsKeepEveryRule() {
        var random = SeededRandom(state: 20261225)
        for imageSize in sizes {
            for ratio in CropRatio.allCases {
                var state = EditState(imageSize: imageSize, ratio: ratio)
                assertValid(state, "開始")
                for round in 0..<60 {
                    if round % 13 == 12 { state = state.rotatedRight() }
                    if round % 20 == 19 { state = state.reset() }
                    for drag in [CropDrag.move] + CropHandle.allCases.map(CropDrag.resize) {
                        let reach = Double(state.canvasSize.longSide) * [0.02, 0.4, 3][Int.random(in: 0...2, using: &random)]
                        let translation = CGSize(width: .random(in: -reach...reach, using: &random),
                                                 height: .random(in: -reach...reach, using: &random))
                        let new = state.dragging(drag, by: translation)
                        let message = "\(imageSize) \(ratio) \(drag) \(translation) 從 \(state.crop)"
                        assertValid(new, message)
                        assertAnchored(state, new, drag, message)
                        XCTAssertEqual(new.rotation, state.rotation)
                        XCTAssertEqual(new.ratio, state.ratio)
                        state = new
                    }
                }
            }
        }
    }

    /// 該不動的角或邊沒有動；固定比例拖邊時，另一個方向以中心對稱（誤差不超過一個像素）。
    private func assertAnchored(_ old: EditState, _ new: EditState, _ drag: CropDrag, _ message: String) {
        let a = old.crop, b = new.crop
        guard case .resize(let handle) = drag else { return XCTAssertEqual(a.size, b.size, message) }
        func check(_ side: Int, _ start: (Int, Int), _ length: (Int, Int)) {
            switch side {
            case 1: XCTAssertEqual(start.0, start.1, message)
            case -1: XCTAssertEqual(start.0 + length.0, start.1 + length.1, message)
            default:
                if old.ratio == .free {
                    XCTAssertTrue(start.0 == start.1 && length.0 == length.1, message)
                } else {
                    XCTAssertLessThanOrEqual(abs(2 * start.0 + length.0 - 2 * start.1 - length.1), 2, message)
                }
            }
        }
        check(handle.horizontal, (a.x, b.x), (a.width, b.width))
        check(handle.vertical, (a.y, b.y), (a.height, b.height))
    }

    func testDragExamples() {
        let free = EditState(imageSize: size(1000, 800)).dragging(.resize(.topLeft), by: CGSize(width: 100.4, height: 49.6))
        XCTAssertEqual(free.crop, rect(100, 50, 900, 750))
        XCTAssertEqual(free.dragging(.resize(.right), by: CGSize(width: -300, height: 77)).crop, rect(100, 50, 600, 750))
        XCTAssertEqual(free.dragging(.move, by: CGSize(width: -30, height: 40)).crop, rect(70, 50, 900, 750), "碰到下緣就停")
        // 拖過對面的邊時停在最小值，不會翻過去。
        XCTAssertEqual(free.dragging(.resize(.bottomRight), by: CGSize(width: -5000, height: -5000)).crop, rect(100, 50, 16, 16))
        XCTAssertEqual(free.dragging(.resize(.topLeft), by: CGSize(width: 5000, height: 5000)).crop, rect(984, 784, 16, 16))
        XCTAssertEqual(free.dragging(.move, by: .zero), free)
        XCTAssertEqual(free.dragging(.move, by: CGSize(width: CGFloat.nan, height: .infinity)).crop, rect(0, 50, 900, 750), "不正常的數值不會當掉")

        // 1600×900 裡的 16:9。
        let wide = EditState(imageSize: size(1600, 900), ratio: .landscape16x9)
        XCTAssertEqual(wide.crop, rect(0, 0, 1600, 900))
        let corner = wide.dragging(.resize(.bottomRight), by: CGSize(width: -800, height: -450))
        XCTAssertEqual(corner.crop, rect(0, 0, 800, 450))
        let moved = corner.dragging(.move, by: CGSize(width: 400, height: 225))
        // 拖右邊：左邊不動，上下對稱。
        XCTAssertEqual(moved.dragging(.resize(.right), by: CGSize(width: 160, height: 999)).crop, rect(400, 180, 960, 540))
        XCTAssertEqual(moved.dragging(.resize(.top), by: CGSize(width: 0, height: 90)).crop, rect(480, 315, 640, 360))
        // 右邊只剩 400 像素。
        XCTAssertEqual(moved.dragging(.resize(.right), by: CGSize(width: 5000, height: 0)).crop, rect(400, 112, 1200, 675))
        XCTAssertEqual(moved.dragging(.resize(.left), by: CGSize(width: 5000, height: 0)).crop.size, size(32, 18), "最小是兩倍")
    }

    // MARK: 比例

    func testWholeImageToRatioIsLargestAndCentered() {
        for imageSize in sizes {
            for ratio in CropRatio.allCases {
                let state = EditState(imageSize: imageSize).with(ratio: ratio)
                assertValid(state, "\(imageSize) \(ratio)")
                XCTAssertEqual(state, EditState(imageSize: imageSize, ratio: ratio), "\(imageSize) \(ratio)")
                XCTAssertEqual(state.reset(), state)
                XCTAssertLessThanOrEqual(abs(imageSize.width - state.crop.width - 2 * state.crop.x), 1)
                XCTAssertLessThanOrEqual(abs(imageSize.height - state.crop.height - 2 * state.crop.y), 1)
                if let units = ratio.units {
                    let most = min(imageSize.width / units.width, imageSize.height / units.height)
                    if most > 0 { XCTAssertEqual(state.crop.size, size(units.width * most, units.height * most)) }
                } else {
                    XCTAssertFalse(state.isCropped)
                }
            }
        }
        XCTAssertEqual(EditState(imageSize: size(1921, 1081), ratio: .landscape16x9).crop, rect(0, 0, 1920, 1080))
        XCTAssertEqual(EditState(imageSize: size(3000, 2000), ratio: .square).crop, rect(500, 0, 2000, 2000))
        XCTAssertEqual(EditState(imageSize: size(3000, 2000), ratio: .portrait3x4).crop, rect(750, 0, 1500, 2000))
        // 連一個單位都放不下：最接近比例的整數框。
        XCTAssertEqual(EditState(imageSize: size(10, 5), ratio: .landscape16x9).crop, rect(0, 0, 9, 5))
        XCTAssertEqual(EditState(imageSize: size(5, 10), ratio: .portrait9x16).crop, rect(0, 0, 5, 9))
        XCTAssertEqual(EditState(imageSize: size(3, 3), ratio: .landscape4x3).crop, rect(0, 0, 3, 2))
    }

    func testChangingRatioKeepsCenterAndArea() {
        var state = EditState(imageSize: size(4000, 3000))
        state = state.dragging(.resize(.topLeft), by: CGSize(width: 1000, height: 800))
            .dragging(.resize(.bottomRight), by: CGSize(width: -1800, height: -1300))
        XCTAssertEqual(state.crop, rect(1000, 800, 1200, 900))
        for ratio in CropRatio.allCases {
            let new = state.with(ratio: ratio)
            assertValid(new, "\(ratio)")
            XCTAssertLessThanOrEqual(abs(2 * new.crop.x + new.crop.width - 3200), 1, "\(ratio)")
            XCTAssertLessThanOrEqual(abs(2 * new.crop.y + new.crop.height - 2500), 1, "\(ratio)")
            XCTAssertEqual(Double(new.crop.width * new.crop.height), 1_080_000, accuracy: 25000, "\(ratio)")
        }
        XCTAssertEqual(state.with(ratio: .free).crop, state.crop)
        XCTAssertEqual(state.with(ratio: .original).crop, state.crop)

        // 靠邊而且放不下時，縮小並推回圖片內。
        let strip = EditState(imageSize: size(4000, 3000)).dragging(.resize(.bottom), by: CGSize(width: 0, height: -2900))
        XCTAssertEqual(strip.crop, rect(0, 0, 4000, 100))
        XCTAssertEqual(strip.with(ratio: .square).crop, rect(1684, 0, 632, 632))
        // 再選一次同樣的比例不改變框。
        let square = strip.with(ratio: .square).dragging(.resize(.right), by: CGSize(width: -10, height: 0))
        XCTAssertEqual(square.with(ratio: .square), square)
        // 換成自由之後，框不可以小於最小值。
        let narrow = EditState(imageSize: size(3000, 17), ratio: .landscape16x9)
        XCTAssertEqual(narrow.crop.size, size(16, 9))
        assertValid(narrow.with(ratio: .free), "窄圖")
    }

    // MARK: 旋轉

    func testRotation() {
        let state = EditState(imageSize: size(1000, 600)).dragging(.resize(.topLeft), by: CGSize(width: 100, height: 50))
            .dragging(.resize(.bottomRight), by: CGSize(width: -500, height: -350))
        XCTAssertEqual(state.crop, rect(100, 50, 400, 200))
        let right = state.rotatedRight()
        XCTAssertEqual(right.rotation, .right90)
        XCTAssertEqual(right.canvasSize, size(600, 1000))
        XCTAssertEqual(right.crop, rect(350, 100, 200, 400))
        let left = state.rotatedLeft()
        XCTAssertEqual(left.rotation, .left90)
        XCTAssertEqual(left.crop, rect(50, 500, 200, 400))
        XCTAssertEqual(right.rotatedRight().crop, rect(500, 350, 400, 200))
        XCTAssertEqual(right.rotatedRight(), left.rotatedLeft())
        XCTAssertEqual(EditState(imageSize: size(400, 300), ratio: .landscape4x3).rotatedLeft().ratio, .portrait3x4)
        XCTAssertEqual(EditState(imageSize: size(400, 300), ratio: .portrait9x16).rotatedRight().ratio, .landscape16x9)
    }

    func testRotatingBackIsIdentical() {
        var random = SeededRandom(state: 7)
        for imageSize in sizes {
            for ratio in CropRatio.allCases {
                var state = EditState(imageSize: imageSize, ratio: ratio)
                for handle in CropHandle.allCases {
                    let reach = Double(state.canvasSize.longSide) / 3
                    state = state.dragging(.resize(handle), by: CGSize(width: .random(in: -reach...reach, using: &random),
                                                                       height: .random(in: -reach...reach, using: &random)))
                }
                XCTAssertEqual(state.rotatedLeft().rotatedRight(), state)
                XCTAssertEqual(state.rotatedRight().rotatedLeft(), state)
                var turned = state
                for _ in 0..<4 {
                    turned = turned.rotatedRight()
                    assertValid(turned, "\(imageSize) \(ratio)")
                    // 轉過的框仍然是這個比例的大小之一：沒有位移的拖曳不改變它。
                    XCTAssertEqual(turned.dragging(.resize(.bottomRight), by: .zero), turned, "\(imageSize) \(ratio)")
                }
                XCTAssertEqual(turned, state)
                for _ in 0..<4 { turned = turned.rotatedLeft() }
                XCTAssertEqual(turned, state)
            }
        }
    }

    // MARK: 點擊

    func testHitTesting() {
        let crop = rect(1000, 500, 2000, 1000)
        for scale in [0.1, 1, 8.0] {
            func hit(_ x: Double, _ y: Double, _ dx: Double = 0, _ dy: Double = 0) -> CropDrag? {
                CropDrag.hit(at: CGPoint(x: x * scale + dx, y: y * scale + dy), crop: crop, scale: scale, radius: 8)
            }
            for handle in CropHandle.allCases {
                let center = handle.position(on: crop)
                for (dx, dy) in [(0.0, 0.0), (7.9, -7.9), (-7.9, 7.9)] {
                    XCTAssertEqual(hit(center.x, center.y, dx, dy), .resize(handle), "\(scale) \(handle)")
                }
            }
            XCTAssertEqual(hit(1000, 500, 8.1, 8.1), .move, "控制點的大小不跟著倍率變")
            XCTAssertNil(hit(1000, 500, -8.1, 0))
            XCTAssertEqual(hit(1500, 700), .move)
            XCTAssertNil(hit(2000, 500, 0, -8.1))
            XCTAssertNil(hit(500, 700))
        }
    }

    func testHitTestingSmallCrop() {
        // 畫面上只有 12 × 6 點，比控制點還小。
        let crop = rect(100, 100, 120, 60)
        func hit(_ x: Double, _ y: Double) -> CropDrag? { CropDrag.hit(at: CGPoint(x: x, y: y), crop: crop, scale: 0.1, radius: 8) }
        XCTAssertEqual(hit(16, 13), .move, "中間仍然可以移動")
        XCTAssertEqual(hit(10, 10), .resize(.topLeft))
        XCTAssertEqual(hit(3, 3), .resize(.topLeft), "往外的範圍不變")
        XCTAssertEqual(hit(22, 16), .resize(.bottomRight))
        XCTAssertEqual(hit(16, 5), .resize(.top))
        XCTAssertEqual(hit(29, 13), .resize(.right))
        XCTAssertNil(hit(31, 13))
        XCTAssertNil(hit(16, 1))
    }
}

final class ExportPlanTests: XCTestCase {
    private func size(_ width: Int, _ height: Int) -> PixelSize { PixelSize(width: width, height: height) }

    func testOutputSizes() {
        let base = size(4000, 3000)
        XCTAssertEqual(OutputSize.original.applied(to: base), base)
        XCTAssertEqual(OutputSize.longSide(1600).applied(to: base), size(1600, 1200))
        XCTAssertEqual(OutputSize.longSide(1600).applied(to: size(3000, 4000)), size(1200, 1600))
        XCTAssertEqual(OutputSize.longSide(4000).applied(to: base), base)
        XCTAssertEqual(OutputSize.longSide(9000).applied(to: base), base, "不放大")
        XCTAssertEqual(OutputSize.percent(50).applied(to: base), size(2000, 1500))
        XCTAssertEqual(OutputSize.percent(100).applied(to: base), base)
        XCTAssertEqual(OutputSize.percent(250).applied(to: base), base, "不放大")
        XCTAssertEqual(OutputSize.longSide(100).applied(to: size(300, 200)), size(100, 67))
        XCTAssertEqual(OutputSize.percent(50).applied(to: size(101, 33)), size(51, 17), "0.5 進位")
        XCTAssertEqual(OutputSize.percent(1).applied(to: size(30, 3)), size(1, 1))
        XCTAssertEqual(OutputSize.longSide(10).applied(to: size(20000, 3)), size(10, 1))
        XCTAssertEqual(OutputSize.percent(1).applied(to: size(1, 1)), size(1, 1))
        XCTAssertEqual(OutputSize.longSide(0).applied(to: base), size(1, 1))
    }

    private func source(_ name: String, _ type: String, alpha: Bool = false, _ pixels: PixelSize? = nil) -> ExportSource {
        ExportSource(fileName: name, pixelSize: pixels ?? size(4000, 3000), typeIdentifier: type, hasAlpha: alpha)
    }

    func testFormatAndFileName() {
        func plan(_ source: ExportSource, _ choice: FormatChoice = .original, _ writable: [OutputFormat] = OutputFormat.allCases) -> String {
            let plan = ExportPlan(source: source, edit: nil, settings: ExportSettings(format: choice), writable: writable)
            return "\(plan.format.rawValue) \(plan.fileName)"
        }
        XCTAssertEqual(plan(source("a.JPG", "public.jpeg")), "jpeg a.JPG")
        XCTAssertEqual(plan(source("a.jpeg", "public.jpeg")), "jpeg a.jpeg")
        XCTAssertEqual(plan(source("a.png", "public.png", alpha: true)), "png a.png")
        XCTAssertEqual(plan(source("a.HEIC", "public.heic")), "heic a.HEIC")
        XCTAssertEqual(plan(source("a.heif", "public.heif")), "heic a.heif")
        XCTAssertEqual(plan(source("a.avif", "public.avif")), "avif a.avif")
        XCTAssertEqual(plan(source("a.tif", "public.tiff")), "tiff a.tif")
        // 不能寫的來源看透明度。
        XCTAssertEqual(plan(source("a.webp", "org.webmproject.webp")), "jpeg a.jpg")
        XCTAssertEqual(plan(source("a.webp", "org.webmproject.webp", alpha: true)), "png a.png")
        XCTAssertEqual(plan(source("a.b.psd", "com.adobe.photoshop-image")), "jpeg a.b.jpg")
        XCTAssertEqual(plan(source("a.avif", "public.avif", alpha: true), .original, [.jpeg, .png]), "png a.png")
        XCTAssertEqual(plan(source("a.png", "public.png", alpha: true), .format(.avif), [.jpeg, .png]), "png a.png", "選的格式不能寫")
        // 指定格式。
        XCTAssertEqual(plan(source("a.jpg", "public.jpeg"), .format(.png)), "png a.png")
        XCTAssertEqual(plan(source("a.TIF", "public.tiff"), .format(.tiff)), "tiff a.TIF")
        XCTAssertEqual(plan(source("a.png", "public.png"), .format(.tiff)), "tiff a.tiff")
        // 內容是 PNG、副檔名寫成 jpg：以內容為準。
        XCTAssertEqual(plan(source("a.jpg", "public.png")), "png a.png")
    }

    func testSaveAsFileName() {
        XCTAssertEqual(OutputFormat.jpeg.fileName(from: "a.png"), "a.jpg")
        XCTAssertEqual(OutputFormat.jpeg.fileName(from: "a.Jpeg"), "a.Jpeg")
        XCTAssertEqual(OutputFormat.png.fileName(from: "照片"), "照片.png")
        XCTAssertEqual(OutputFormat.png.fileName(from: "照片.v2"), "照片.v2.png", "不是圖片的副檔名是名稱的一部分")
        XCTAssertEqual(OutputFormat.heic.fileName(from: "a.webp"), "a.heic")
    }

    func testPlanFollowsEditAndSettings() {
        let photo = source("a.jpg", "public.jpeg")
        let edit = EditState(imageSize: photo.pixelSize, ratio: .landscape16x9).rotatedRight()
        let plan = ExportPlan(source: photo, edit: edit, settings: ExportSettings(size: .longSide(1600), quality: 300))
        XCTAssertEqual(plan.outputSize, size(900, 1600))
        XCTAssertEqual(plan.rotation, .right90)
        XCTAssertEqual(plan.crop, edit.crop)
        XCTAssertEqual(plan.quality, 100)
        XCTAssertNil(plan.problem)
        let untouched = ExportPlan(source: photo, edit: EditState(imageSize: photo.pixelSize), settings: ExportSettings())
        XCTAssertNil(untouched.crop, "框等於整張圖就是沒有裁切")
        XCTAssertEqual(untouched, ExportPlan(source: photo, edit: nil, settings: ExportSettings()))
    }

    func testProblems() {
        func problem(_ pixels: PixelSize, _ settings: ExportSettings) -> ExportError? {
            ExportPlan(source: source("a.png", "public.png", pixels), edit: nil, settings: settings).problem
        }
        XCTAssertNil(problem(size(25000, 10000), ExportSettings()))
        XCTAssertEqual(problem(size(25001, 10000), ExportSettings()), .tooManyPixels)
        XCTAssertEqual(problem(size(25001, 10000), ExportSettings(size: .percent(10))), .tooManyPixels, "看的是原圖")
        XCTAssertNil(problem(size(65535, 10), ExportSettings(format: .format(.jpeg))))
        XCTAssertEqual(problem(size(65536, 10), ExportSettings(format: .format(.jpeg))), .tooLargeForFormat(.jpeg, maximumSide: 65535))
        XCTAssertNil(problem(size(65536, 10), ExportSettings(size: .longSide(1000), format: .format(.jpeg))), "縮小之後放得下")
    }

    func testWritableFormats() {
        // 開發機能寫全部五種；不能寫的系統上，清單照系統的。
        let system = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])
        XCTAssertEqual(OutputFormat.writable, OutputFormat.allCases.filter { system.contains($0.typeIdentifier) })
        XCTAssertTrue(OutputFormat.writable.contains(.jpeg) && OutputFormat.writable.contains(.png))
        for format in OutputFormat.allCases {
            XCTAssertEqual(FormatChoice(rawValue: FormatChoice.format(format).rawValue), .format(format))
        }
        XCTAssertEqual(FormatChoice(rawValue: "original"), .original)
        XCTAssertNil(FormatChoice(rawValue: "webp"))
    }
}
