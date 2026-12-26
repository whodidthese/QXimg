import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class AnimationTests: TemporaryFolderTestCase {
    private func open(_ path: String) async throws -> AnimationDecoder {
        try await AnimationDecoder.open(path: TestSamples.url(path).path)
    }

    func testFrameCountsDelaysAndLoops() async throws {
        let gif = try await open("animated/anim.gif").info
        XCTAssertEqual(gif.frameCount, 10)
        XCTAssertEqual(gif.delays, Array(repeating: 0.1, count: 10))
        XCTAssertEqual(gif.loopCount, 0)

        let png = try await open("animated/anim.png").info
        XCTAssertEqual(png.frameCount, 8)
        XCTAssertEqual(png.delays, [0.1, 0.2, 0.1, 0.2, 0.1, 0.2, 0.1, 0.2])
        XCTAssertEqual(png.loopCount, 0)

        let still = try await open("animated/still.gif").info
        XCTAssertEqual(still.frameCount, 1)
        XCTAssertFalse(still.isAnimated)
    }

    func testFramesDifferAndRespectLimit() async throws {
        for path in ["animated/anim.gif", "animated/anim.png"] {
            let decoder = try await open(path)
            var previous: [Int]?
            for index in 0..<decoder.info.frameCount {
                let frame = try await decoder.frame(at: index)
                XCTAssertEqual([frame.width, frame.height], [240, 160])
                let color = try Pixels(frame)[5, 5]
                if let previous { XCTAssertNotEqual(color, previous, "\(path) 第 \(index) 格") }
                previous = color
            }
            let small = try await decoder.frame(at: 3, maxPixelSize: 120)
            XCTAssertEqual(small.width, 120)
            await assertThrows(ImageDecodeError.corrupted) { _ = try await decoder.frame(at: decoder.info.frameCount) }
        }
    }

    /// 短延遲、有限循環，以及寫檔時沒有指定延遲。
    func testShortDelaysAndFiniteLoops() async throws {
        func frames(_ kind: CFString, _ delays: [Double]) -> [(CGImage, [CFString: Any])] {
            delays.enumerated().map { index, delay in
                (solidImage(red: index.isMultiple(of: 2) ? 1 : 0), [kind: [kCGImagePropertyGIFDelayTime: delay]])
            }
        }
        for (kind, type) in [(kCGImagePropertyGIFDictionary, UTType.gif), (kCGImagePropertyPNGDictionary, .png)] {
            let url = try writeImage(frames(kind, [0, 0.01, 0.02, 0.05]), type: type,
                                     container: [kind: [kCGImagePropertyGIFLoopCount: 3]],
                                     to: "short." + (type.preferredFilenameExtension ?? ""))
            let info = try await AnimationDecoder.open(path: url.path).info
            XCTAssertEqual(info.delays, [0.1, 0.1, 0.02, 0.05], type.identifier)
            XCTAssertEqual(info.loopCount, 3, type.identifier)
        }
        XCTAssertEqual(AnimationInfo.effectiveDelay(0.011), 0.011)
    }

    /// 多頁 TIFF 不是動畫。
    func testMultiplePagesAreNotAnimation() async throws {
        let url = try writeImage([(solidImage(), [:]), (solidImage(red: 0), [:])], type: .tiff, to: "pages.tiff")
        let info = try await AnimationDecoder.open(path: url.path).info
        XCTAssertFalse(info.isAnimated)
        XCTAssertEqual(info.frameCount, 1)
    }

    /// 第 2 格只存右下角 2×2 的藍色，取出來要和第 1 格的紅色合成完整的 4×4。
    func testPartialFramesAreComposited() async throws {
        func compressed(_ pixels: [Int]) -> [UInt8] {
            // 每個像素前面都重設字典，代碼固定 3 位元，不必真的壓縮。
            let bits = (pixels.flatMap { [4, $0] } + [5]).flatMap { code in (0..<3).map { code >> $0 & 1 } }
            let bytes = stride(from: 0, to: bits.count, by: 8).map { start in
                bits[start..<min(start + 8, bits.count)].enumerated().reduce(UInt8(0)) { $0 | UInt8($1.element << $1.offset) }
            }
            return [2, UInt8(bytes.count)] + bytes + [0]
        }
        func frame(_ x: UInt8, _ y: UInt8, _ size: UInt8, color: Int) -> [UInt8] {
            [0x21, 0xF9, 4, 4, 10, 0, 0, 0, 0x2C, x, 0, y, 0, size, 0, size, 0, 0]
                + compressed(Array(repeating: color, count: Int(size) * Int(size)))
        }
        let bytes = Array("GIF89a".utf8) + [4, 0, 4, 0, 0x91, 0, 0, 255, 0, 0, 0, 0, 255, 0, 255, 0, 255, 255, 255]
            + frame(0, 0, 4, color: 0) + frame(2, 2, 2, color: 1) + [0x3B]
        try Data(bytes).write(to: file("partial.gif"))

        let decoder = try await AnimationDecoder.open(path: file("partial.gif").path)
        let pixels = try Pixels(try await decoder.frame(at: 1))
        assertClose(pixels[0, 0], [255, 0, 0, 255], "第 1 格的內容還在")
        assertClose(pixels[3, 3], [0, 0, 255, 255], "第 2 格疊在上面")
    }

    // MARK: 計算目前是第幾格

    private func frames(_ timeline: AnimationTimeline, _ times: [Double]) -> [Int] {
        times.map { timeline.position(at: $0).frame }
    }

    func testTimelineLoopsForever() {
        let timeline = AnimationTimeline(delays: [0.1, 0.2, 0.1], loopCount: 0)
        XCTAssertEqual(frames(timeline, [0, 0.099, 0.1, 0.299, 0.3, 0.399]), [0, 0, 1, 1, 2, 2])
        XCTAssertEqual(frames(timeline, [0.4, 0.5, 0.7, 400, 400.15]), [0, 1, 2, 0, 1], "跨循環")
        XCTAssertFalse(timeline.position(at: 1_000_000).isFinished)
        XCTAssertEqual(try XCTUnwrap(timeline.position(at: 0.45).nextChange), 0.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(timeline.position(at: 0.75).nextChange), 0.8, accuracy: 1e-9)
    }

    /// 依 `nextChange` 一格一格走，不能漏格或停在原地。
    func testSteppingVisitsEveryFrame() {
        let timeline = AnimationTimeline(delays: Array(repeating: 0.1, count: 10), loopCount: 3)
        var visited: [Int] = [], elapsed = 0.0
        while true {
            let position = timeline.position(at: elapsed)
            guard let next = position.nextChange, visited.count < 100 else { break }
            visited.append(position.frame)
            elapsed = next
        }
        XCTAssertEqual(visited, Array(0..<10) + Array(0..<10) + Array(0..<10))
    }

    func testTimelineFinishesOnLastFrame() {
        let timeline = AnimationTimeline(delays: [0.1, 0.1], loopCount: 2)
        XCTAssertEqual(timeline.position(at: 0.39), .init(frame: 1, isFinished: false, nextChange: 0.4))
        XCTAssertEqual(timeline.position(at: 0.4), .init(frame: 1, isFinished: true, nextChange: nil))
        XCTAssertEqual(timeline.position(at: 99), .init(frame: 1, isFinished: true, nextChange: nil))
    }

    /// 暫停在某一格，之後從那一格的開頭繼續。
    func testPausingOnAFrame() {
        let timeline = AnimationTimeline(delays: [0.1, 0.2, 0.3], loopCount: 0)
        for frame in 0..<3 {
            let elapsed = timeline.start(ofFrame: frame)
            XCTAssertEqual(timeline.position(at: elapsed).frame, frame)
            XCTAssertEqual(timeline.position(at: elapsed), timeline.position(at: elapsed), "時間不動就停在同一格")
        }
        XCTAssertEqual(timeline.start(ofFrame: 2), 0.3, accuracy: 1e-9)
    }

    func testTimelineEdgeCases() {
        XCTAssertEqual(AnimationTimeline(delays: [], loopCount: 0).position(at: 5).frame, 0)
        XCTAssertEqual(AnimationTimeline(delays: [], loopCount: 0).start(ofFrame: 3), 0)
        let timeline = AnimationTimeline(delays: [0.1, 0.1], loopCount: 0)
        XCTAssertEqual(timeline.position(at: -1).frame, 0)
        XCTAssertEqual(timeline.position(at: .nan).frame, 0)
        _ = timeline.position(at: .infinity)
        XCTAssertEqual(timeline.start(ofFrame: 99), 0.1)
    }
}
