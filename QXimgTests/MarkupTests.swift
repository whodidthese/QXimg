import CoreGraphics
import CoreText
import XCTest

/// 標記的資料與計算。輸出在 `MarkupExportTests`。
final class MarkupTests: XCTestCase {
    private let canvas = PixelSize(width: 1000, height: 600)

    private func point(_ x: Double, _ y: Double) -> MarkupPoint { MarkupPoint(x: x, y: y) }

    private func rect(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> MarkupRect {
        MarkupRect(CGRect(x: x, y: y, width: width, height: height))
    }

    private func text(_ content: String, _ x: Double, _ y: Double, _ size: MarkupSize = .medium) throws -> Markup {
        try XCTUnwrap(Markup.text(content, at: CGPoint(x: x, y: y), style: MarkupStyle(size: size), canvas: canvas))
    }

    /// 每一種工具各一個，位置不對稱，座標有小數。
    private func samples() throws -> [Markup] {
        [Markup(shape: .arrow(from: point(10.1, 20), to: point(200 + 1 / 3, 90.7))),
         Markup(shape: .rectangle(rect(30.3, 40.1, 100.7, 50.9))),
         Markup(shape: .ellipse(rect(500.1, 100 + 1 / 3, 120, 80.2))),
         Markup(shape: .line(from: point(900, 0.1), to: point(700.9, 300))),
         Markup(shape: .pen([point(1 / 3, 0.1), point(50, 60.6), point(90.9, 20)])),
         Markup(shape: .highlighter([point(300, 400.4), point(350.1, 420), point(410, 1000 / 3)])),
         try text("標記 A", 123.4, 234.5),
         Markup(shape: .mosaic(CropRect(x: 600, y: 400, width: 133, height: 77)))]
    }

    private func create(_ tool: MarkupTool, _ from: CGPoint, _ to: CGPoint, shift: Bool = false) throws -> MarkupShape? {
        var draft = try XCTUnwrap(MarkupDraft(tool: tool, at: from, style: MarkupStyle(), canvas: canvas))
        draft.move(to: to, shift: shift)
        return draft.markup?.shape
    }

    // MARK: 大小與顏色

    func testMetrics() {
        for (side, lines, fonts, cell) in [(400, [1, 2, 4], [10, 14, 20], 8), (4000, [5, 10, 20], [56, 83, 125], 63), (20000, [25, 50, 100], [278, 417, 625], 313)] {
            for canvas in [PixelSize(width: side, height: 100), PixelSize(width: 100, height: side)] {
                let metrics = MarkupMetrics(canvas: canvas)
                XCTAssertEqual(MarkupSize.allCases.map(metrics.lineWidth), lines)
                XCTAssertEqual(MarkupSize.allCases.map(metrics.highlighterWidth), lines.map { $0 * 4 })
                XCTAssertEqual(MarkupSize.allCases.map(metrics.fontSize), fonts)
                XCTAssertEqual(metrics.mosaicCell, cell)
            }
        }
    }

    func testColors() {
        XCTAssertEqual(MarkupColor.allCases.map(\.hex), [0xFF3B30, 0xFF9500, 0xFFCC00, 0x34C759, 0x007AFF, 0xAF52DE, 0, 0xFFFFFF])
        XCTAssertEqual(MarkupColor.red.cgColor(opacity: 0.4).components?.map { ($0 * 255).rounded() }, [255, 59, 48, 102])
        XCTAssertEqual(MarkupColor.red.cgColor().colorSpace?.name, CGColorSpace.sRGB)
        XCTAssertEqual(MarkupStyle(), MarkupStyle(color: .red, size: .medium))
    }

    // MARK: 建立

    func testCreateEachTool() throws {
        let from = CGPoint(x: 100.3, y: 50.6), to = CGPoint(x: 40.2, y: 90.1)
        XCTAssertEqual(try create(.arrow, from, to), .arrow(from: point(100.3, 50.6), to: point(40.2, 90.1)))
        XCTAssertEqual(try create(.line, from, to), .line(from: point(100.3, 50.6), to: point(40.2, 90.1)))
        XCTAssertEqual(try create(.rectangle, from, to), .rectangle(MarkupRect(point(100.3, 50.6), point(40.2, 90.1))))
        XCTAssertEqual(try create(.ellipse, from, to), .ellipse(MarkupRect(point(40.2, 50.6), point(100.3, 90.1))))
        XCTAssertEqual(try create(.mosaic, from, to), .mosaic(CropRect(x: 40, y: 50, width: 61, height: 41)), "碰到的像素都算在內")
        for tool in MarkupTool.allCases where tool != .text {
            XCTAssertNil(try create(tool, from, from), "\(tool) 沒有移動")
            XCTAssertEqual(try create(tool, from, to).map { Markup(shape: $0).tool }, tool)
        }
        XCTAssertNil(MarkupDraft(tool: .text, at: from, style: MarkupStyle(), canvas: canvas))
        XCTAssertNil(MarkupDraft(tool: .line, at: CGPoint(x: -0.1, y: 5), style: MarkupStyle(), canvas: canvas), "起點要在圖片內")
        XCTAssertNil(MarkupDraft(tool: .line, at: CGPoint(x: 5, y: 600.1), style: MarkupStyle(), canvas: canvas))
        XCTAssertNil(try XCTUnwrap(Markup(shape: .mosaic(CropRect(x: 0, y: 0, width: 1, height: 1)))).style)
    }

    func testPositionsStayInsideImage() throws {
        let start = CGPoint(x: 1000, y: 600)
        XCTAssertEqual(try create(.line, start, CGPoint(x: -50, y: 9999)), .line(from: point(1000, 600), to: point(0, 600)))
        XCTAssertEqual(try create(.rectangle, start, CGPoint(x: 1200, y: 500)), .rectangle(rect(999, 500, 1, 100)), "至少 1 像素，在圖片內")
        XCTAssertEqual(try create(.mosaic, start, CGPoint(x: 1200, y: -5)), .mosaic(CropRect(x: 999, y: 0, width: 1, height: 600)))
        XCTAssertEqual(try create(.mosaic, .zero, CGPoint(x: 5000, y: 5000)), .mosaic(CropRect(x: 0, y: 0, width: 1000, height: 600)))
        let far = CGPoint(x: -7, y: 700)
        XCTAssertEqual(try create(.pen, CGPoint(x: 10, y: 10), far), .pen([point(10, 10), point(0, 600)]))
        // 各種起點、終點、Shift：一定在圖片內。
        var random = SeededRandom(state: 77)
        for _ in 0..<2000 {
            let from = CGPoint(x: Double.random(in: 0...1000, using: &random), y: Double.random(in: 0...600, using: &random))
            let to = CGPoint(x: Double.random(in: -300...1300, using: &random), y: Double.random(in: -300...900, using: &random))
            for tool in MarkupTool.allCases where tool != .text {
                for shift in [false, true] {
                    guard let shape = try create(tool, from, to, shift: shift) else { continue }
                    let frame = Markup(shape: shape).frame
                    XCTAssertTrue(CGRect(x: 0, y: 0, width: 1000, height: 600).contains(frame), "\(tool) \(shift) \(from) \(to) \(frame)")
                    if shift, [.rectangle, .ellipse, .mosaic].contains(tool) { XCTAssertEqual(frame.width, frame.height, "\(tool) \(from) \(to)") }
                }
            }
        }
    }

    func testShiftWhileCreating() throws {
        let from = CGPoint(x: 500, y: 300)
        for (to, end) in [(CGPoint(x: 600, y: 330), point(600, 300)), (CGPoint(x: 480, y: 100), point(500, 100)),
                          (CGPoint(x: 600, y: 380), point(590, 390)), (CGPoint(x: 400, y: 220), point(410, 210)),
                          (CGPoint(x: 900, y: 0), point(800, 0)), (CGPoint(x: 5000, y: 5000), point(800, 600))] {
            XCTAssertEqual(try create(.line, from, to, shift: true), .line(from: point(500, 300), to: end), "\(to)")
            XCTAssertEqual(try create(.arrow, from, to, shift: true), .arrow(from: point(500, 300), to: end), "\(to)")
        }
        XCTAssertEqual(try create(.rectangle, from, CGPoint(x: 560, y: 280), shift: true), .rectangle(rect(500, 240, 60, 60)))
        XCTAssertEqual(try create(.ellipse, from, CGPoint(x: 100, y: 310), shift: true), .ellipse(rect(200, 300, 300, 300)), "受圖片限制")
        XCTAssertEqual(try create(.mosaic, CGPoint(x: 500.5, y: 300.5), CGPoint(x: 560, y: 280), shift: true),
                       .mosaic(CropRect(x: 500, y: 241, width: 60, height: 60)))
        XCTAssertEqual(try create(.rectangle, CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 50), shift: true), .rectangle(rect(0, 0, 50, 50)), "起點在邊界上")
        for tool in [MarkupTool.pen, .highlighter] {
            var draft = try XCTUnwrap(MarkupDraft(tool: tool, at: from, style: MarkupStyle(), canvas: canvas))
            for i in 1...20 { draft.move(to: CGPoint(x: 500 + i * 10, y: 300 + i % 2 * 30), shift: false) }
            let free = draft.markup
            draft.move(to: CGPoint(x: 700, y: 300), shift: true)
            let line = [point(500, 300), point(700, 300)]
            XCTAssertEqual(draft.markup?.shape, tool == .pen ? .pen(line) : .highlighter(line))
            draft.move(to: CGPoint(x: 700, y: 300), shift: false)
            XCTAssertEqual(draft.markup, free, "放開 Shift 回到畫過的線，識別也相同")
        }
    }

    func testShortDragsAreIgnored() throws {
        var draft = try XCTUnwrap(MarkupDraft(tool: .line, at: CGPoint(x: 5, y: 5), style: MarkupStyle(), canvas: canvas))
        XCTAssertNil(draft.finished(scale: 100))
        draft.move(to: CGPoint(x: 15, y: 5), shift: false)
        XCTAssertNil(draft.finished(scale: 0.29))
        XCTAssertEqual(draft.finished(scale: 0.3), draft.markup)
        // 繞一圈回到起點附近。
        var loop = try XCTUnwrap(MarkupDraft(tool: .pen, at: CGPoint(x: 5, y: 5), style: MarkupStyle(), canvas: canvas))
        for (x, y) in [(50, 5), (50, 50), (5, 5)] { loop.move(to: CGPoint(x: x, y: y), shift: false) }
        XCTAssertNotNil(loop.finished(scale: 1))
    }

    // MARK: 手繪

    func testStrokeStaysCloseToEveryPoint() throws {
        for tool in [MarkupTool.pen, .highlighter] {
            for spread in [0.4, 3, 40] {
                var random = SeededRandom(state: 5)
                var position = CGPoint(x: 500, y: 300), visited = [position]
                var draft = try XCTUnwrap(MarkupDraft(tool: tool, at: position, style: MarkupStyle(size: .large), canvas: canvas))
                for _ in 1..<2000 {
                    position.x = min(max(position.x + Double.random(in: -spread...spread, using: &random), 0), 1000)
                    position.y = min(max(position.y + Double.random(in: -spread...spread, using: &random), 0), 600)
                    visited.append(position)
                    draft.move(to: position, shift: false)
                }
                let markup = try XCTUnwrap(draft.markup), width = markup.lineWidth(in: canvas)
                guard case .pen(let points) = Markup(shape: tool == .pen ? markup.shape : .pen(Self.points(markup))).shape else { return XCTFail() }
                XCTAssertEqual(points.last, MarkupPoint(position), "最後一點是指標的位置")
                XCTAssertLessThanOrEqual(points.count, 2000)
                if spread == 0.4 { XCTAssertLessThan(points.count, 1000, "太密的點要精簡") }
                let curve = StrokeCurve.segments(points, lineWidth: width).flatMap { segment in (0...6).map { segment.point(at: Double($0) / 6) } }
                // 每 20 個點驗一個，全部驗要十幾秒。
                let farthest = stride(from: 0, to: visited.count, by: 20).map { index in
                    var nearest = Double.infinity
                    for i in 1..<curve.count { nearest = min(nearest, Markup.distance(from: visited[index], toSegment: curve[i - 1], curve[i])) }
                    return nearest
                }.max()!
                XCTAssertLessThanOrEqual(farthest, width / 2 + 0.05, "\(tool) \(spread)")
            }
        }
    }

    private static func points(_ markup: Markup) -> [MarkupPoint] {
        switch markup.shape {
        case .pen(let points), .highlighter(let points): points
        default: []
        }
    }

    /// 整數座標的階梯會變平滑。
    func testStrokeIsSmoothed() {
        let stairs = (0..<60).map { point(Double($0) * 5, Double($0 / 2) * 5) }
        func turning(_ points: [CGPoint]) -> Double {
            let angles = zip(points, points.dropFirst()).map { atan2($1.y - $0.y, $1.x - $0.x) }
            return zip(angles, angles.dropFirst()).map { abs($1 - $0) }.reduce(0, +)
        }
        let curve = StrokeCurve.segments(stairs, lineWidth: 10).flatMap { segment in (0..<4).map { segment.point(at: Double($0) / 4) } }
        XCTAssertLessThan(turning(curve), turning(stairs.map(\.cgPoint)) * 0.4)
    }

    func testStrokeSpeed() throws {
        var draft = try XCTUnwrap(MarkupDraft(tool: .pen, at: CGPoint(x: 0, y: 0), style: MarkupStyle(), canvas: canvas))
        for i in 1..<2000 { draft.move(to: CGPoint(x: i % 500 * 2, y: i / 4), shift: false) }
        let points = Self.points(try XCTUnwrap(draft.markup))
        XCTAssertEqual(points.count, 2000)
        // 最快的一次才不受這台 Mac 忙不忙影響。畫面更新一次是 16 毫秒。
        let clock = ContinuousClock()
        let add = (0..<20).map { i in clock.measure { draft.move(to: CGPoint(x: 300 + i * 3, y: 550), shift: false) } }.min()!
        let path = (0..<10).map { _ in clock.measure { _ = StrokeCurve.path(points, lineWidth: 3) } }.min()!
        XCTAssertLessThan(add, .milliseconds(1))
        XCTAssertLessThan(path, .milliseconds(8))
    }

    // MARK: 旋轉

    func testRotationMovesEveryShape() throws {
        let markups = try samples()
        func right(_ x: Double, _ y: Double) -> MarkupPoint {
            let source = point(x, y)
            return point(600 - source.y, source.x)
        }
        let turned = markups.map { $0.rotatedRight(in: canvas) }
        XCTAssertEqual(turned[0].shape, .arrow(from: right(10.1, 20), to: right(200 + 1 / 3, 90.7)))
        for index in [1, 2] {
            let old = markups[index].frame, new = turned[index].frame
            XCTAssertEqual(new, CGRect(x: 600 - old.maxY, y: old.minX, width: old.height, height: old.width))
        }
        XCTAssertEqual(turned[3].shape, .line(from: right(900, 0.1), to: right(700.9, 300)))
        XCTAssertEqual(turned[4].shape, .pen([right(1 / 3, 0.1), right(50, 60.6), right(90.9, 20)]))
        XCTAssertEqual(turned[5].shape, .highlighter([right(300, 400.4), right(350.1, 420), right(410, 1000 / 3)]))
        XCTAssertEqual(turned[6].frame.size, markups[6].frame.size, "字保持正的")
        XCTAssertEqual(turned[6].frame.midX, 600 - markups[6].frame.midY)
        XCTAssertEqual(turned[6].frame.midY, markups[6].frame.midX)
        XCTAssertEqual(turned[7].shape, .mosaic(CropRect(x: 123, y: 600, width: 77, height: 133)))
        for (old, new) in zip(markups, turned) {
            XCTAssertEqual(old.id, new.id)
            XCTAssertEqual(new.rotatedLeft(in: canvas.swapped), old)
        }
    }

    func testRotationIsExact() throws {
        for size in [PixelSize(width: 1000, height: 600), PixelSize(width: 777, height: 16383), PixelSize(width: 200_000, height: 1249)] {
            var state = EditState(imageSize: size, ratio: .landscape4x3)
            for markup in try samples() { state = state.adding(markup) }
            state = state.adding(try XCTUnwrap(Markup.text("超出圖片的文字\n第二行", at: CGPoint(x: Double(size.width) - 0.1, y: 1 / 3), style: MarkupStyle(size: .large), canvas: size)))
            XCTAssertEqual(state.rotatedLeft().rotatedRight(), state)
            XCTAssertEqual(state.rotatedRight().rotatedLeft(), state)
            XCTAssertEqual(state.rotatedRight().rotatedRight().rotatedRight().rotatedRight(), state)
            XCTAssertEqual(state.rotatedLeft().rotatedLeft().rotatedLeft().rotatedLeft(), state)
            XCTAssertNotEqual(state.rotatedLeft().markups, state.markups)
            XCTAssertEqual(state.rotatedLeft().rotatedLeft(), state.rotatedRight().rotatedRight())
        }
    }

    // MARK: 點擊判定

    func testHitEachShape() {
        let line = Markup(shape: .line(from: point(200, 200), to: point(400, 200)))
        let arrow = Markup(shape: .arrow(from: point(200, 200), to: point(400, 200)))
        let box = Markup(shape: .rectangle(rect(200, 200, 200, 200)))
        let ellipse = Markup(shape: .ellipse(rect(200, 200, 200, 200)))
        let pen = Markup(shape: .pen([point(200, 200), point(300, 200), point(400, 200)]))
        let highlighter = Markup(shape: .highlighter([point(200, 200), point(300, 200), point(400, 200)]))
        for scale in [0.1, 1, 8] {
            // 從線的邊緣往外 5 點與 7 點。
            for (markup, x) in [(line, 300.0), (arrow, 300), (box, 300), (ellipse, 300), (pen, 300), (highlighter, 300)] {
                let edge = 200 - markup.lineWidth(in: canvas) / 2
                XCTAssertTrue(markup.contains(CGPoint(x: x, y: 200), scale: scale, canvas: canvas), "\(markup.tool) \(scale)")
                XCTAssertTrue(markup.contains(CGPoint(x: x, y: edge - 5 / scale), scale: scale, canvas: canvas), "\(markup.tool) \(scale)")
                XCTAssertFalse(markup.contains(CGPoint(x: x, y: edge - 7 / scale), scale: scale, canvas: canvas), "\(markup.tool) \(scale)")
            }
            for markup in [line, arrow, pen, highlighter] {
                XCTAssertFalse(markup.contains(CGPoint(x: 400 + markup.lineWidth(in: canvas) / 2 + 7 / scale, y: 200), scale: scale, canvas: canvas), "端點外")
            }
        }
        for markup in [box, ellipse] {
            XCTAssertFalse(markup.contains(CGPoint(x: 300, y: 300), scale: 1, canvas: canvas), "中間點不到")
            XCTAssertTrue(markup.contains(CGPoint(x: 395, y: 300), scale: 1, canvas: canvas), "框的裡側")
        }
        XCTAssertTrue(box.contains(CGPoint(x: 200, y: 200), scale: 8, canvas: canvas))
        XCTAssertFalse(ellipse.contains(CGPoint(x: 210, y: 210), scale: 1, canvas: canvas), "橢圓外的角落")
        XCTAssertTrue(arrow.contains(CGPoint(x: 389, y: 204), scale: 100, canvas: canvas), "箭頭的頭是實心的")
    }

    func testHitTextAndMosaic() throws {
        let words = try text("標記\n\nabc", 100, 100), frame = words.frame
        let mosaic = Markup(shape: .mosaic(CropRect(x: 500, y: 100, width: 50, height: 40)))
        for scale in [0.1, 1, 8] {
            for (markup, frame) in [(words, frame), (mosaic, mosaic.frame)] {
                XCTAssertTrue(markup.contains(CGPoint(x: frame.midX, y: frame.midY), scale: scale, canvas: canvas))
                XCTAssertTrue(markup.contains(CGPoint(x: frame.maxX - 0.5, y: frame.minY + 0.5), scale: scale, canvas: canvas))
                XCTAssertFalse(markup.contains(CGPoint(x: frame.maxX + 1, y: frame.midY), scale: scale, canvas: canvas))
            }
        }
    }

    func testDistanceToEllipse() {
        for frame in [CGRect(x: 10, y: 20, width: 300, height: 200), CGRect(x: 0, y: 0, width: 4000, height: 30), CGRect(x: 5, y: 5, width: 1, height: 900)] {
            let outline = (0..<100_000).map { i in
                let angle = Double(i) / 100_000 * 2 * .pi
                return CGPoint(x: frame.midX + frame.width / 2 * cos(angle), y: frame.midY + frame.height / 2 * sin(angle))
            }
            for (x, y) in [(0.5, 0.5), (0.1, 0.4), (0.9, 0.95), (1.2, 0.5), (0.5, -0.3), (0.02, 0.5), (0.7, 0.5)] {
                let target = CGPoint(x: frame.minX + frame.width * x, y: frame.minY + frame.height * y)
                let expected = outline.map { hypot($0.x - target.x, $0.y - target.y) }.min()!
                XCTAssertEqual(Markup.distance(from: target, toEllipseIn: frame), expected, accuracy: 0.2, "\(frame) \(x) \(y)")
            }
        }
    }

    func testStackingOrder() {
        let mosaic = Markup(shape: .mosaic(CropRect(x: 0, y: 0, width: 500, height: 500)))
        let below = Markup(shape: .line(from: point(0, 100), to: point(300, 100)))
        let above = Markup(shape: .line(from: point(100, 0), to: point(100, 300)))
        let markups = [below, above, mosaic]
        XCTAssertEqual(markups.hit(at: CGPoint(x: 100, y: 100), scale: 1, canvas: canvas), above)
        XCTAssertEqual(markups.hit(at: CGPoint(x: 200, y: 100), scale: 1, canvas: canvas), below, "馬賽克在最下面")
        XCTAssertEqual(markups.hit(at: CGPoint(x: 200, y: 200), scale: 1, canvas: canvas), mosaic)
        XCTAssertNil(markups.hit(at: CGPoint(x: 700, y: 200), scale: 1, canvas: canvas))
        XCTAssertEqual(markups.inDrawingOrder, [mosaic, below, above])
    }

    func testHitTestSpeed() {
        let long = Markup(shape: .pen((0..<2000).map { point(Double($0) / 2, 300 + 200 * sin(Double($0) / 20)) }))
        let markups = (0..<100).map { $0 < 5 ? long : Markup(shape: .ellipse(rect(Double($0), 50, 300, 300))) }
        let clock = ContinuousClock()
        let time = (0..<10).map { _ in
            clock.measure { XCTAssertNil(markups.hit(at: CGPoint(x: 990, y: 590), scale: 8, canvas: canvas)) }
        }.min()!
        XCTAssertLessThan(time, .milliseconds(16))
    }

    // MARK: 控制點

    func testHandles() throws {
        for markup in try samples() {
            let handles = markup.handles
            switch markup.tool {
            case .arrow, .line: XCTAssertEqual(handles.map(\.handle), [.start, .end])
            case .rectangle, .ellipse, .mosaic: XCTAssertEqual(handles.count, 8)
            case .pen, .highlighter, .text: XCTAssertTrue(handles.isEmpty)
            }
            for scale in [0.5, 1, 8] {
                for (handle, position) in handles { XCTAssertEqual(markup.handle(at: position, scale: scale), handle, "\(markup.tool) \(scale)") }
            }
            XCTAssertNil(markup.handle(at: CGPoint(x: markup.frame.midX, y: markup.frame.midY), scale: 1), "\(markup.tool)")
        }
        // 感應範圍在畫面上固定。
        let box = Markup(shape: .rectangle(rect(200, 200, 200, 200)))
        for scale in [0.5, 1, 8] {
            XCTAssertEqual(box.handle(at: CGPoint(x: 200 - 11 / scale, y: 200 - 11 / scale), scale: scale), .box(.topLeft))
            XCTAssertNil(box.handle(at: CGPoint(x: 200 - 13 / scale, y: 200), scale: scale))
            XCTAssertEqual(box.handle(at: CGPoint(x: 300, y: 400 + 11 / scale), scale: scale), .box(.bottom))
        }
        // 很小的時候：角優先於邊，每一邊與線的中段仍然留得下可以移動的地方。
        let small = Markup(shape: .rectangle(rect(200, 200, 40, 40)))
        XCTAssertEqual(small.handle(at: CGPoint(x: 209, y: 200), scale: 1), .box(.topLeft))
        XCTAssertEqual(small.handle(at: CGPoint(x: 220, y: 200), scale: 1), .box(.top))
        XCTAssertNil(small.handle(at: CGPoint(x: 212.5, y: 200), scale: 1))
        let short = Markup(shape: .line(from: point(200, 200), to: point(212, 200)))
        XCTAssertNil(short.handle(at: CGPoint(x: 206, y: 200), scale: 1))
        XCTAssertEqual(short.handle(at: CGPoint(x: 220, y: 200), scale: 1), .end)
        XCTAssertEqual(short.handle(at: CGPoint(x: 192, y: 200), scale: 1), .start)
    }

    // MARK: 移動與調整

    func testMovingStopsAtEdges() throws {
        for markup in try samples() {
            let old = markup.frame
            for (dx, dy) in [(-9999.0, 0.0), (9999, 0), (0, -9999), (0, 9999), (5.3, -3.7)] {
                let moved = markup.moved(by: CGSize(width: dx, height: dy), in: canvas), frame = moved.frame
                XCTAssertEqual(frame.size, old.size, "\(markup.tool)")
                XCTAssertEqual(moved.id, markup.id)
                if dx == -9999 { XCTAssertEqual(frame.minX, 0) }
                if dx == 9999 { XCTAssertEqual(frame.maxX, 1000) }
                if dy == -9999 { XCTAssertEqual(frame.minY, 0) }
                if dy == 9999 { XCTAssertEqual(frame.maxY, 600) }
            }
            XCTAssertEqual(markup.moved(by: .zero, in: canvas), markup)
            let moved = markup.moved(by: CGSize(width: 100, height: 7), in: canvas)
            XCTAssertEqual(moved.moved(by: CGSize(width: moved.frame.minX == old.minX + 100 ? -100 : old.minX - moved.frame.minX, height: -7), in: canvas), markup)
        }
    }

    func testMovingText() throws {
        // 比圖片寬：只有左上角留在圖片內；直的方向放得下，整個留在圖片內。
        let wide = try text(String(repeating: "寬", count: 80), 10, 10)
        XCTAssertGreaterThan(wide.frame.width, 1000)
        XCTAssertEqual(wide.moved(by: CGSize(width: 5000, height: 5000), in: canvas).frame.minX, 1000)
        XCTAssertEqual(wide.moved(by: CGSize(width: 5000, height: 5000), in: canvas).frame.maxY, 600)
        XCTAssertEqual(wide.moved(by: CGSize(width: -5000, height: -5000), in: canvas).frame.origin, .zero)
        // 超出圖片的不推回來，移動之後才留在圖片內。
        let outside = try text("超出圖片", 990, 100)
        XCTAssertGreaterThan(outside.frame.maxX, 1000)
        XCTAssertEqual(outside.moved(by: CGSize(width: 0, height: 5), in: canvas).frame.maxX, 1000)
    }

    func testResizingBoxes() {
        let box = Markup(shape: .rectangle(rect(200, 200, 100, 50)))
        func resize(_ handle: CropHandle, _ dx: Double, _ dy: Double, shift: Bool = false) -> CGRect {
            let result = box.resized(.box(handle), by: CGSize(width: dx, height: dy), shift: shift, in: canvas)
            XCTAssertEqual(result.id, box.id)
            let mosaic = Markup(shape: .mosaic(CropRect(x: 200, y: 200, width: 100, height: 50)))
            let ellipse = Markup(shape: .ellipse(rect(200, 200, 100, 50)))
            XCTAssertEqual(mosaic.resized(.box(handle), by: CGSize(width: dx, height: dy), shift: shift, in: canvas).frame, result.frame)
            XCTAssertEqual(ellipse.resized(.box(handle), by: CGSize(width: dx, height: dy), shift: shift, in: canvas).frame, result.frame)
            return result.frame
        }
        XCTAssertEqual(resize(.bottomRight, 10, 20), CGRect(x: 200, y: 200, width: 110, height: 70))
        XCTAssertEqual(resize(.topLeft, 10, 20), CGRect(x: 210, y: 220, width: 90, height: 30))
        XCTAssertEqual(resize(.left, -30, 99), CGRect(x: 170, y: 200, width: 130, height: 50))
        XCTAssertEqual(resize(.bottom, 99, -10), CGRect(x: 200, y: 200, width: 100, height: 40))
        // 拖過對邊。
        XCTAssertEqual(resize(.right, -150, 0), CGRect(x: 150, y: 200, width: 50, height: 50))
        XCTAssertEqual(resize(.topLeft, 130, 70), CGRect(x: 300, y: 250, width: 30, height: 20))
        XCTAssertEqual(resize(.right, -100, 0), CGRect(x: 200, y: 200, width: 1, height: 50), "剛好疊在對邊上，留 1 像素")
        // 四個邊界。
        XCTAssertEqual(resize(.topLeft, -9999, -9999), CGRect(x: 0, y: 0, width: 300, height: 250))
        XCTAssertEqual(resize(.bottomRight, 9999, 9999), CGRect(x: 200, y: 200, width: 800, height: 400))
        // Shift 是正方形。
        XCTAssertEqual(resize(.bottomRight, 20, 0, shift: true), CGRect(x: 200, y: 200, width: 120, height: 120))
        XCTAssertEqual(resize(.topLeft, 0, 0, shift: true), CGRect(x: 200, y: 150, width: 100, height: 100))
        XCTAssertEqual(resize(.bottomRight, 9999, 9999, shift: true), CGRect(x: 200, y: 200, width: 400, height: 400))
        XCTAssertEqual(resize(.right, -40, 0, shift: true), CGRect(x: 200, y: 195, width: 60, height: 60), "拖邊時以中心對稱")
        XCTAssertEqual(resize(.right, 9999, 0, shift: true), CGRect(x: 200, y: 0, width: 450, height: 450))
        XCTAssertEqual(box.resized(.start, by: CGSize(width: 9, height: 9), shift: false, in: canvas), box, "沒有這個控制點")
    }

    func testResizingLines() {
        for isArrow in [true, false] {
            func shape(_ a: MarkupPoint, _ b: MarkupPoint) -> MarkupShape { isArrow ? .arrow(from: a, to: b) : .line(from: a, to: b) }
            let line = Markup(shape: shape(point(200, 200), point(300, 200)))
            func resize(_ handle: MarkupHandle, _ dx: Double, _ dy: Double, shift: Bool = false) -> MarkupShape {
                line.resized(handle, by: CGSize(width: dx, height: dy), shift: shift, in: canvas).shape
            }
            XCTAssertEqual(resize(.start, -10, 5.5), shape(point(190, 205.5), point(300, 200)))
            XCTAssertEqual(resize(.end, 9999, -9999), shape(point(200, 200), point(1000, 0)))
            XCTAssertEqual(resize(.end, 0, 30, shift: true), shape(point(200, 200), point(300, 200)))
            XCTAssertEqual(resize(.end, -20, 60, shift: true), shape(point(200, 200), point(270, 270)))
            XCTAssertEqual(resize(.end, -100, 0), shape(point(200, 200), point(201, 200)), "兩端疊在一起時留 1 像素")
        }
    }

    /// 一直對按下時的值計算：經過哪裡都不影響結果。
    func testDraggingDoesNotAccumulate() throws {
        for start in try samples() {
            for step in 1...50 { _ = start.moved(by: CGSize(width: Double(step) * 77.7, height: Double(step) * -33.3), in: canvas) }
            XCTAssertEqual(start.moved(by: CGSize(width: 0.001, height: 0), in: canvas), start, "不到一個刻度")
            for (handle, _) in start.handles {
                let once = start.resized(handle, by: CGSize(width: 12.3, height: 4.5), shift: false, in: canvas)
                _ = start.resized(handle, by: CGSize(width: -5000, height: 5000), shift: true, in: canvas)
                XCTAssertEqual(start.resized(handle, by: CGSize(width: 12.3, height: 4.5), shift: false, in: canvas), once)
                XCTAssertEqual(start.resized(handle, by: .zero, shift: false, in: canvas), start)
            }
        }
    }

    // MARK: 樣式與編輯狀態

    func testRestyling() throws {
        for markup in try samples() {
            let blue = markup.with(color: .blue), large = markup.with(size: .large, in: canvas)
            if markup.tool == .mosaic {
                XCTAssertEqual([blue, large], [markup, markup])
                continue
            }
            XCTAssertEqual(blue.style, MarkupStyle(color: .blue, size: .medium))
            XCTAssertEqual(blue.shape, markup.shape)
            XCTAssertEqual(large.style, MarkupStyle(color: .red, size: .large))
            XCTAssertEqual(large.frame.origin, markup.frame.origin)
            XCTAssertEqual(large.with(size: .medium, in: canvas), markup)
            if markup.tool == .text { XCTAssertGreaterThan(large.frame.width, markup.frame.width) } else { XCTAssertEqual(large.shape, markup.shape) }
        }
    }

    func testEditState() throws {
        let empty = EditState(imageSize: canvas), first = Markup(shape: .line(from: point(1, 1), to: point(9, 9))), words = try text("字", 5, 5)
        XCTAssertFalse(empty.hasEdits)
        XCTAssertTrue(empty.rotatedLeft().hasEdits)
        XCTAssertTrue(empty.dragging(.resize(.right), by: CGSize(width: -10, height: 0)).hasEdits)
        let state = empty.adding(first).adding(words)
        XCTAssertTrue(state.hasEdits)
        XCTAssertFalse(state.isCropped)
        XCTAssertEqual(state.markups, [first, words])
        XCTAssertEqual(state.markup(words.id), words)
        XCTAssertEqual(state.replacing(first.with(color: .green)).markups, [first.with(color: .green), words])
        XCTAssertEqual(state.removing(first.id).markups, [words])
        XCTAssertEqual(state.removing(first.id).replacing(first), state.removing(first.id), "已經刪掉的不會跑回來")
        XCTAssertEqual(state.removing(first.id).removing(words.id), empty)
        XCTAssertEqual(state.with(ratio: .square).reset().markups, state.markups, "裁切不動標記")
        let source = ExportSource(fileName: "a.png", pixelSize: canvas, typeIdentifier: "public.png", hasAlpha: false)
        XCTAssertEqual(ExportPlan(source: source, edit: state, settings: ExportSettings()).markups, state.markups)
        XCTAssertEqual(ExportPlan(source: source, edit: nil, settings: ExportSettings()).markups, [])
    }

    // MARK: 文字

    func testTextLayout() {
        func size(_ content: String, _ font: Int = 100) -> CGSize { MarkupTextLayout(content, fontSize: font).size }
        let line = size("Hello")
        for content in ["Hello", "標記", "日本語", "😀🎉", "a 標 😀", " "] {
            XCTAssertGreaterThan(size(content).width, 0, content)
            XCTAssertEqual(size(content).height, line.height, "每一行一樣高：\(content)")
        }
        XCTAssertEqual(size("Hello\nHi").width, line.width)
        for (content, count) in [("a\nb", 2), ("a\n\nb", 3), ("a\n", 2), ("\r\n", 2), ("", 1)] {
            let layout = MarkupTextLayout(content, fontSize: 100)
            XCTAssertEqual(layout.lines.count, count, content.debugDescription)
            XCTAssertEqual(layout.size.height, line.height * Double(count), accuracy: 0.02)
            for (index, line) in layout.lines.enumerated() {
                XCTAssertEqual(line.top, Double(index) * layout.lineHeight, accuracy: 1e-9)
                XCTAssertTrue(line.baseline > line.top && line.baseline < line.top + layout.lineHeight)
            }
        }
        XCTAssertEqual(size("").width, 0)
        for content in ["Hello, world", "標記第二行", "一\n二二\nabc", "😀🎉"] {
            let once = size(content), twice = size(content, 200)
            // 系統的表情符號字體自己的字寬就不成比例（100 級是 108、200 級是 218）。
            XCTAssertEqual(twice.width, once.width * 2, accuracy: content == "😀🎉" ? twice.width * 0.015 : 1, content)
            XCTAssertEqual(twice.height, once.height * 2, accuracy: 1, content)
        }
        let font = MarkupTextLayout.font(size: 40)
        XCTAssertTrue(CTFontGetSymbolicTraits(font).contains(.traitBold))
        XCTAssertEqual(CTFontGetSize(font), 40)
    }

    func testTextObjects() throws {
        for content in ["", " ", "\n \n"] { XCTAssertNil(Markup.text(content, at: .zero, style: MarkupStyle(), canvas: canvas)) }
        let words = try text("a", 20.5, 30.25)
        XCTAssertEqual(words.frame.origin, CGPoint(x: 20.5, y: 30.25))
        XCTAssertEqual(try text("a", 5000, -5).frame.origin, CGPoint(x: 1000, y: 0))
        let longer = try XCTUnwrap(words.with(text: "a much longer text\n2", in: canvas))
        XCTAssertEqual(longer.id, words.id)
        XCTAssertEqual(longer.frame.origin, words.frame.origin)
        XCTAssertGreaterThan(longer.frame.width, words.frame.width)
        XCTAssertEqual(longer.with(text: "a", in: canvas), words)
        XCTAssertNil(words.with(text: " ", in: canvas), "改成沒有字就是刪除")
        XCTAssertTrue(try XCTUnwrap(MarkupDrawing(text("a😀", 0, 0), canvas: canvas)).hasColorGlyphs)
        XCTAssertFalse(try XCTUnwrap(MarkupDrawing(text("a標記", 0, 0), canvas: canvas)).hasColorGlyphs)
    }

    // MARK: 箭頭

    func testArrowGeometry() {
        let arrow = ArrowGeometry(from: CGPoint(x: 0, y: 0), to: CGPoint(x: 100, y: 0), lineWidth: 4)
        XCTAssertEqual(arrow.head, [CGPoint(x: 100, y: 0), CGPoint(x: 80, y: 10), CGPoint(x: 80, y: -10)])
        XCTAssertEqual(arrow.shaftEnd, CGPoint(x: 80, y: 0))
        for (x, y, inside) in [(-1.9, 0.0, true), (-2.1, 0, false), (50, 1.9, true), (50, 2.1, false), (81, 9, true), (79, 9, false), (99, 0, true)] {
            XCTAssertEqual(arrow.path.contains(CGPoint(x: x, y: y), using: .winding), inside, "\(x) \(y)")
        }
        let short = ArrowGeometry(from: .zero, to: CGPoint(x: 0, y: 10), lineWidth: 4)
        XCTAssertNil(short.shaftEnd)
        XCTAssertEqual(short.path.boundingBoxOfPath, CGRect(x: -5, y: 0, width: 10, height: 10), "比頭短時整個縮小")
    }
}
