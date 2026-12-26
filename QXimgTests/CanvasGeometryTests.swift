import XCTest

/// 開發機只有 1 倍螢幕，2 倍螢幕的行為由這裡的參數驗證。
final class CanvasGeometryTests: XCTestCase {
    private func geometry(_ width: Int, _ height: Int, backing: Double = 1, viewport: CGSize = CGSize(width: 1000, height: 500)) -> CanvasGeometry {
        CanvasGeometry(pixelSize: PixelSize(width: width, height: height), backingScale: backing, viewport: viewport)
    }

    private func assertEqual(_ a: CGPoint, _ b: CGPoint, accuracy: Double = 0.001, _ message: String = "",
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, message, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, message, file: file, line: line)
    }

    // MARK: 倍率

    func testFitScale() {
        XCTAssertEqual(geometry(4000, 1000).fitScale, 0.25)
        XCTAssertEqual(geometry(1000, 2000).fitScale, 0.25)
        XCTAssertEqual(geometry(200, 100).fitScale, 1, "比畫布小的圖不放大")
        // 2 倍螢幕的畫布有 2000×1000 個實體像素。
        XCTAssertEqual(geometry(4000, 1000, backing: 2).fitScale, 0.5)
        XCTAssertEqual(geometry(1500, 900, backing: 2).fitScale, 1)
        XCTAssertEqual(geometry(1500, 900, backing: 1).fitScale, 500.0 / 900, accuracy: 1e-9)
        XCTAssertEqual(geometry(400, 100, viewport: .zero).fitScale, 1, "還沒有版面時不可以是 0")
    }

    func testOneHundredPercentIsOnePixelPerDevicePixel() {
        for backing in [1.0, 2.0] {
            let geometry = geometry(3000, 2000, backing: backing)
            XCTAssertEqual(geometry.documentSize.width * geometry.scale(for: .scale(1)) * backing, 3000)
        }
    }

    func testFitMargin() {
        func fit(_ width: Int, _ height: Int, _ backing: Double, _ viewport: CGSize = CGSize(width: 1000, height: 500)) -> Double {
            var geometry = geometry(width, height, backing: backing, viewport: viewport)
            geometry.fitMargin = 20
            return geometry.fitScale
        }
        XCTAssertEqual(fit(4000, 1000, 1), 0.24, accuracy: 1e-9, "左右各留 20 點")
        XCTAssertEqual(fit(1000, 2000, 1), 0.23, accuracy: 1e-9, "上下各留 20 點")
        XCTAssertEqual(fit(4000, 1000, 2), 0.48, accuracy: 1e-9, "2 倍螢幕留的也是 20 點")
        XCTAssertEqual(fit(960, 460, 1), 1, "剛好放得下")
        XCTAssertEqual(fit(1000, 500, 1), 0.92, accuracy: 1e-9, "沒有留白時剛好是 100% 的圖")
        XCTAssertEqual(fit(1920, 920, 2), 1)
        XCTAssertEqual(fit(200, 100, 1), 1, "比畫布小的圖不放大")
        XCTAssertGreaterThan(fit(4000, 1000, 1, CGSize(width: 30, height: 30)), 0, "畫布比留白小")
    }

    func testImageCoordinates() {
        for backing in [1.0, 2.0] {
            let geometry = geometry(3000, 2000, backing: backing)
            for scale in [geometry.fitScale, 1, 3] {
                let origin = geometry.origin(at: scale, centeredOn: CGPoint(x: geometry.documentSize.width / 2, y: geometry.documentSize.height / 2))
                let rect = geometry.imageRect(origin: origin, at: scale)
                XCTAssertEqual(rect.width, 3000 * geometry.pointsPerPixel(at: scale), accuracy: 1e-6)
                XCTAssertEqual(rect.midX, 500, accuracy: 1)
                XCTAssertEqual(rect.midY, 250, accuracy: 1)
                assertEqual(geometry.offset(of: CGPoint(x: rect.minX, y: rect.maxY), origin: origin, at: scale), .zero, "左上角是原點")
                assertEqual(geometry.offset(of: CGPoint(x: rect.minX + 30, y: rect.maxY - 10), origin: origin, at: scale), CGPoint(x: 30, y: 10), "y 向下")
            }
        }
    }

    func testRotatedPoint() {
        let size = CGSize(width: 300, height: 200)
        // 左上角（y 向上）往右轉一次到右上角。
        assertEqual(CanvasGeometry.rotated(CGPoint(x: 0, y: 200), in: size, quarterTurns: 1), CGPoint(x: 200, y: 300))
        assertEqual(CanvasGeometry.rotated(CGPoint(x: 0, y: 200), in: size, quarterTurns: -1), CGPoint(x: 0, y: 0))
        assertEqual(CanvasGeometry.rotated(CGPoint(x: 10, y: 20), in: size, quarterTurns: 2), CGPoint(x: 290, y: 180))
        for turns in [-5, -3, -1, 1, 2, 3, 7] {
            let point = CGPoint(x: 40, y: 70), turned = CanvasGeometry.rotated(point, in: size, quarterTurns: turns)
            let newSize = turns % 2 == 0 ? size : CGSize(width: 200, height: 300)
            assertEqual(CanvasGeometry.rotated(turned, in: newSize, quarterTurns: -turns), point, "轉過去再轉回來 \(turns)")
        }
    }

    // MARK: 裁切框的樣子

    private func overlay(_ crop: CropRect, _ imageRect: CGRect, backing: Double = 1) -> CropOverlayGeometry {
        CropOverlayGeometry(crop: crop, canvas: PixelSize(width: 3000, height: 2000), imageRect: imageRect,
                            viewport: CGSize(width: 1000, height: 700), backingScale: backing)
    }

    func testCropOverlay() {
        let image = CGRect(x: 200, y: 150, width: 600, height: 400)
        for backing in [1.0, 2.0] {
            let overlay = overlay(CropRect(x: 500, y: 250, width: 1500, height: 1000), image, backing: backing)
            XCTAssertEqual(overlay.frame, CGRect(x: 300, y: 300, width: 300, height: 200), "圖片的 y 向下，畫布的 y 向上")
            XCTAssertEqual(overlay.shades.reduce(0) { $0 + $1.width * $1.height }, 600 * 400 - 300 * 200, "框外全部變暗，沒有重疊")
            for (index, shade) in overlay.shades.enumerated() {
                XCTAssertTrue(image.contains(shade) && !shade.insetBy(dx: 0.1, dy: 0.1).intersects(overlay.frame), "\(index)")
            }
            XCTAssertEqual(overlay.handles.count, 8)
            XCTAssertEqual(overlay.handles[.topLeft]?.center, CGPoint(x: 300, y: 500))
            XCTAssertEqual(overlay.handles[.bottomRight]?.center, CGPoint(x: 600, y: 300))
            XCTAssertEqual(overlay.handles[.right]?.center, CGPoint(x: 600, y: 400))
            XCTAssertEqual(overlay.thirds.map(\.width), [1 / backing, 1 / backing, 300, 300])
            XCTAssertTrue(overlay.thirds.allSatisfy(overlay.frame.contains))
        }
    }

    func testCropOverlayIsAlignedToDevicePixels() {
        for backing in [1.0, 2.0] {
            let overlay = overlay(CropRect(x: 333, y: 77, width: 1111, height: 999), CGRect(x: 20.3, y: 31.7, width: 611.4, height: 407.6), backing: backing)
            for value in [overlay.frame.minX, overlay.frame.maxX, overlay.frame.minY, overlay.frame.maxY] + overlay.handles.values.flatMap({ [$0.minX, $0.minY] }) {
                XCTAssertEqual((value * backing).rounded(), value * backing, accuracy: 1e-6)
            }
        }
    }

    func testCropOverlayAtHighZoomAndSmallCrops() {
        // 3200%：圖片有幾萬點寬，變暗的範圍只到畫布邊緣。
        let large = overlay(CropRect(x: 1000, y: 1000, width: 20, height: 10), CGRect(x: -31_700, y: -31_500, width: 96_000, height: 64_000))
        let viewport = CGRect(x: 0, y: 0, width: 1000, height: 700)
        XCTAssertTrue(large.shades.allSatisfy { viewport.contains($0) || $0 == .zero })
        XCTAssertEqual(large.shades.reduce(0) { $0 + $1.width * $1.height },
                       1000 * 700 - large.frame.intersection(viewport).width * large.frame.intersection(viewport).height, accuracy: 1)
        XCTAssertEqual(large.handles.values.map(\.size), Array(repeating: CGSize(width: 10, height: 10), count: large.handles.count), "控制點的大小不跟著倍率變")
        // 框在畫面上只有幾點：只留角落的控制點。
        let small = overlay(CropRect(x: 0, y: 0, width: 100, height: 1000), CGRect(x: 0, y: 0, width: 600, height: 400))
        XCTAssertEqual(Set(small.handles.keys), [.topLeft, .topRight, .bottomLeft, .bottomRight, .left, .right])
        // 整張圖就是裁切框：沒有變暗的地方。
        XCTAssertTrue(overlay(CropRect(x: 0, y: 0, width: 3000, height: 2000), CGRect(x: 0, y: 0, width: 600, height: 400)).shades.allSatisfy { $0.isEmpty })
    }

    func testScaleLimits() {
        let normal = geometry(4000, 1000)
        XCTAssertEqual(normal.scale(for: .scale(100)), 32)
        XCTAssertEqual(normal.scale(for: .scale(0.001)), 0.05)
        XCTAssertEqual(normal.scale(for: .scale(.nan)), 1)
        // 很長的圖，符合視窗已經小於 5%。
        let long = geometry(40000, 100)
        XCTAssertEqual(long.scale(for: .fit), 0.025)
        XCTAssertEqual(long.scale(for: .scale(0.001)), 0.025)
    }

    func testSteps() {
        XCTAssertEqual(ZoomScale.step(from: 1, up: true), 1.5)
        XCTAssertEqual(ZoomScale.step(from: 1, up: false), 0.67)
        XCTAssertEqual(ZoomScale.step(from: 0.257, up: true), 0.33)
        XCTAssertEqual(ZoomScale.step(from: 0.257, up: false), 0.25)
        XCTAssertEqual(ZoomScale.step(from: 0.6699999, up: true), 1, "浮點誤差不可以停在同一級")
        XCTAssertNil(ZoomScale.step(from: 32, up: true))
        XCTAssertNil(ZoomScale.step(from: 0.05, up: false))
        XCTAssertNil(ZoomScale.step(from: 0.025, up: false), "已經小於下限時，縮小不可以反而變大")
        XCTAssertEqual(ZoomScale.step(from: 0.025, up: true), 0.05)
    }

    // MARK: 位置

    func testZoomKeepsPointUnderCursor() {
        for backing in [1.0, 2.0] {
            let geometry = geometry(8000, 6000, backing: backing)
            let location = CGPoint(x: 300, y: 200)
            var origin = geometry.origin(at: 0.5, centeredOn: CGPoint(x: geometry.documentSize.width / 2, y: geometry.documentSize.height / 2))
            var scale = 0.5
            for next in [0.8, 1.7, 3, 1.1] {
                let point = CGPoint(x: origin.x + location.x / scale, y: origin.y + location.y / scale)
                origin = geometry.origin(at: next, placing: point, at: location)
                scale = next
                // 位置會對齊實體像素，誤差最多半個像素。
                assertEqual(CGPoint(x: origin.x + location.x / scale, y: origin.y + location.y / scale), point,
                            accuracy: 0.51 / (scale * backing), "\(backing) 倍螢幕，\(next)")
            }
        }
    }

    func testSmallImageIsCenteredOnWholePixels() {
        for backing in [1.0, 2.0] {
            let geometry = geometry(65, 49, backing: backing)
            let origin = geometry.constrained(CGPoint(x: 999, y: -999), at: 1)
            assertEqual(origin, CGPoint(x: (65 / backing - 1000) / 2, y: (49 / backing - 500) / 2), accuracy: 0.51 / backing)
            XCTAssertEqual(origin.x * backing, (origin.x * backing).rounded(), "沒有對齊實體像素會模糊")
            XCTAssertEqual(origin.y * backing, (origin.y * backing).rounded())
        }
    }

    func testCannotScrollPastEdges() {
        let geometry = geometry(3000, 400)
        assertEqual(geometry.constrained(CGPoint(x: -50, y: 0), at: 1), CGPoint(x: 0, y: -50))
        assertEqual(geometry.constrained(CGPoint(x: 9999, y: 300), at: 1), CGPoint(x: 2000, y: -50))
    }

    func testCenterRoundTripAfterResize() {
        var geometry = geometry(8000, 6000, backing: 2)
        let origin = geometry.constrained(CGPoint(x: 1000, y: 700), at: 2)
        let center = geometry.center(ofOrigin: origin, at: 2)
        geometry.viewport = CGSize(width: 640, height: 480)
        let resized = geometry.origin(at: 2, centeredOn: center)
        assertEqual(geometry.center(ofOrigin: resized, at: 2), center, accuracy: 0.13)
    }

    func testOverflow() {
        XCTAssertFalse(geometry(4000, 1000).overflows(at: 0.25), "符合視窗時不算超出")
        XCTAssertTrue(geometry(4000, 1000).overflows(at: 0.26))
        XCTAssertFalse(geometry(1500, 900, backing: 2).overflows(at: 1))
        XCTAssertTrue(geometry(1500, 900, backing: 1).overflows(at: 1))
    }

    // MARK: 解析度

    func testWhenFullResolutionIsNeeded() {
        let geometry = geometry(8000, 6000)
        let screen = PixelSize(width: 1920, height: 1440)
        XCTAssertFalse(geometry.needsFullResolution(at: 0.24, shown: screen), "剛好等於螢幕等級的解析度")
        XCTAssertTrue(geometry.needsFullResolution(at: 0.25, shown: screen))
        XCTAssertFalse(geometry.needsFullResolution(at: 32, shown: PixelSize(width: 8000, height: 6000)))
        // 倍率以實體像素計算，所以和螢幕倍率無關。
        XCTAssertTrue(self.geometry(8000, 6000, backing: 2).needsFullResolution(at: 0.25, shown: screen))
    }

    // MARK: 慣性與回彈

    private func settle(_ motion: PanMotion, in range: ClosedRange<Double>) -> (PanMotion, frames: Int) {
        var motion = motion, frames = 0
        while motion.advance(1.0 / 60, in: range), frames < 1000 { frames += 1 }
        return (motion, frames)
    }

    func testMomentumSlowsDownAndStops() {
        let (end, frames) = settle(PanMotion(position: 100, velocity: 800), in: 0...5000)
        XCTAssertEqual(end.position, 300, accuracy: 20)
        XCTAssertLessThan(frames, 120)
        XCTAssertEqual(end.velocity, 0)
    }

    func testReturnsToEdge() {
        for start in [PanMotion(position: -120, velocity: 0), PanMotion(position: 30, velocity: -3000)] {
            let (end, frames) = settle(start, in: 0...500)
            XCTAssertEqual(end.position, 0)
            XCTAssertLessThan(frames, 90)
        }
        XCTAssertEqual(settle(PanMotion(position: 80, velocity: 0), in: -20 ... -20).0.position, -20, "圖片比畫布小的方向回到置中")
    }

    func testRubberBand() {
        XCTAssertEqual(PanMotion.rubberBand(50, in: 0...100, viewport: 400), 50)
        let near = PanMotion.rubberBand(-40, in: 0...100, viewport: 400), far = PanMotion.rubberBand(-4000, in: 0...100, viewport: 400)
        XCTAssertTrue((-40 ... -10).contains(near), "\(near)")
        XCTAssertTrue(far < near && far > -400, "\(far)")
    }

    func testScrollRange() {
        XCTAssertEqual(CanvasGeometry.scrollRange(document: 1000, viewport: 400, scale: 2), 0...1600)
        XCTAssertEqual(CanvasGeometry.scrollRange(document: 100, viewport: 400, scale: 2), -100 ... -100)
    }

    // MARK: 滾輪與滑動

    func testOneSwipeIsOneStep() {
        var stepper = ScrollStepper()
        XCTAssertEqual(stepper.handle(.began, deltaX: 0, deltaY: 0, isPrecise: true), 0)
        let steps = (0..<20).map { _ in stepper.handle(.changed, deltaX: -15, deltaY: 2, isPrecise: true) }
        XCTAssertEqual(steps.reduce(0, +), 1)
        XCTAssertEqual(stepper.handle(.ended, deltaX: 0, deltaY: 0, isPrecise: true), 0)
        XCTAssertEqual(stepper.handle(.momentum, deltaX: -200, deltaY: 0, isPrecise: true), 0, "慣性不可以多切一張")
        _ = stepper.handle(.began, deltaX: 0, deltaY: 0, isPrecise: true)
        XCTAssertEqual(stepper.handle(.changed, deltaX: 60, deltaY: 0, isPrecise: true), -1)
    }

    func testVerticalOrShortSwipeDoesNothing() {
        var stepper = ScrollStepper()
        _ = stepper.handle(.began, deltaX: 0, deltaY: 0, isPrecise: true)
        XCTAssertEqual(stepper.handle(.changed, deltaX: -50, deltaY: -80, isPrecise: true), 0)
        _ = stepper.handle(.began, deltaX: 0, deltaY: 0, isPrecise: true)
        XCTAssertEqual(stepper.handle(.changed, deltaX: -30, deltaY: 0, isPrecise: true), 0)
    }

    func testWheel() {
        var stepper = ScrollStepper()
        XCTAssertEqual(stepper.handle(.wheel, deltaX: 0, deltaY: -1, isPrecise: false), 1)
        XCTAssertEqual(stepper.handle(.wheel, deltaX: 0, deltaY: -12, isPrecise: false), 1, "轉得快仍然一格一張")
        XCTAssertEqual(stepper.handle(.wheel, deltaX: 0, deltaY: 0.1, isPrecise: false), -1)
        XCTAssertEqual(stepper.handle(.wheel, deltaX: 0, deltaY: 0, isPrecise: false), 0)
        let steps = (0..<9).map { _ in stepper.handle(.wheel, deltaX: 0, deltaY: -10, isPrecise: true) }
        XCTAssertEqual(steps.reduce(0, +), 3, "細微捲動的滑鼠累積到一格的距離才切換")
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}
