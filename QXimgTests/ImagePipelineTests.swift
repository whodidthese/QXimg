import CoreGraphics
import Synchronization
import XCTest

/// 代替真正解碼的函式：記下每次呼叫，需要時把解碼擋住，由測試決定何時放行。
private final class FakeDecoder: Sendable {
    struct Call: Equatable {
        let name: String
        let maxPixelSize: Int
    }

    private struct State {
        var calls: [Call] = []
        var active = 0
        var peak = 0
        var isBlocked: Bool
        var downscales = true
    }

    private let state: Mutex<State>
    private let gate = NSCondition()

    init(blocked: Bool = false, downscales: Bool = true) {
        state = Mutex(State(isBlocked: blocked, downscales: downscales))
    }

    var calls: [Call] { state.withLock { $0.calls } }
    var active: Int { state.withLock { $0.active } }
    var peak: Int { state.withLock { $0.peak } }
    func names(_ size: Int) -> [String] { calls.filter { $0.maxPixelSize == size }.map(\.name) }

    func release() {
        gate.withLock {
            state.withLock { $0.isBlocked = false }
            gate.broadcast()
        }
    }

    func decode(_ path: String, _ maxPixelSize: Int) throws -> DecodedImage {
        let name = (path as NSString).lastPathComponent
        state.withLock {
            $0.calls.append(Call(name: name, maxPixelSize: maxPixelSize))
            $0.active += 1
            $0.peak = max($0.peak, $0.active)
        }
        gate.withLock {
            while state.withLock({ $0.isBlocked }) { gate.wait() }
        }
        let downscales = state.withLock {
            $0.active -= 1
            return $0.downscales
        }
        if name.hasPrefix("bad") { throw ImageDecodeError.corrupted }
        return DecodedImage(image: solidImage(width: 4, height: 4), pixelSize: PixelSize(width: 4, height: 4),
                            wasDownscaled: downscales, isAnimated: false)
    }
}

final class ImagePipelineTests: XCTestCase {
    private let screen = 1000, thumbnail = 160, full = 16384

    private func pipeline(_ decoder: FakeDecoder, concurrency: Int = 4, thumbnailBytes: Int = 1 << 20) -> ImagePipeline {
        var configuration = ImagePipeline.Configuration()
        configuration.screenPixelSize = screen
        configuration.maxConcurrentDecodes = concurrency
        configuration.thumbnailCacheBytes = thumbnailBytes
        return ImagePipeline(configuration: configuration, decode: decoder.decode)
    }

    private func ref(_ name: String, size: Int = 1, date: Double = 0) -> ImageRef {
        ImageRef(path: "/fake/" + name, fileSize: size, modificationDate: Date(timeIntervalSinceReferenceDate: date))
    }

    private func refs(_ count: Int) -> [ImageRef] { (0..<count).map { ref("\($0)") } }

    private func waitForIdle(_ pipeline: ImagePipeline, line: UInt = #line) async {
        await waitUntil("管線閒置", line: line) { pipeline.statistics.queued == 0 && pipeline.statistics.running == 0 }
    }

    func testSameKeyDecodesOnce() async throws {
        let decoder = FakeDecoder(blocked: true)
        let pipeline = pipeline(decoder)
        let file = ref("a")
        try await withThrowingTaskGroup(of: DecodedImage.self) { group in
            for _ in 0..<20 { group.addTask { try await pipeline.image(for: file, level: .screen) } }
            await waitUntil("20 個要求都在等") { pipeline.statistics.waiting == 20 }
            decoder.release()
            var images: [CGImage] = []
            for try await result in group { images.append(result.image) }
            XCTAssertEqual(images.count, 20)
            XCTAssertTrue(images.allSatisfy { $0 === images[0] })
        }
        XCTAssertEqual(decoder.calls.count, 1)
    }

    func testCacheHitIsSynchronous() async throws {
        let decoder = FakeDecoder()
        let pipeline = pipeline(decoder)
        for level in [ImageLevel.thumbnail, .screen, .full] {
            XCTAssertNil(pipeline.cachedImage(for: ref("a"), level: level))
            let loaded = try await pipeline.image(for: ref("a"), level: level)
            XCTAssertTrue(pipeline.cachedImage(for: ref("a"), level: level)?.image === loaded.image)
        }
        XCTAssertEqual(decoder.calls.map(\.maxPixelSize), [thumbnail, screen, full])
        _ = try await pipeline.image(for: ref("a"), level: .screen)
        XCTAssertEqual(decoder.calls.count, 3, "命中快取不再解碼")
    }

    func testChangedFileMissesCache() async throws {
        let decoder = FakeDecoder()
        let pipeline = pipeline(decoder)
        _ = try await pipeline.image(for: ref("a", size: 1, date: 1), level: .screen)
        XCTAssertNotNil(pipeline.cachedImage(for: ref("a", size: 1, date: 1), level: .screen))
        XCTAssertNil(pipeline.cachedImage(for: ref("a", size: 2, date: 1), level: .screen))
        XCTAssertNil(pipeline.cachedImage(for: ref("a", size: 1, date: 2), level: .screen))
    }

    func testFocusPreloadsAndEvicts() async throws {
        let decoder = FakeDecoder()
        let pipeline = pipeline(decoder)
        let files = refs(30)
        func cached(_ level: ImageLevel) -> [Int] {
            files.indices.filter { pipeline.cachedImage(for: files[$0], level: level) != nil }
        }

        pipeline.focus(on: 5, in: files)
        await waitForIdle(pipeline)
        XCTAssertEqual(cached(.screen), [3, 4, 5, 6, 7])
        _ = try await pipeline.image(for: files[5], level: .full)
        XCTAssertEqual(cached(.full), [5])

        pipeline.focus(on: 15, in: files)
        // 舊的在 `focus` 回來時就已經淘汰。新的在背景解碼，假的解碼器立刻完成，這時可能已經有幾張進來了。
        XCTAssertEqual(cached(.screen).filter { !(13...17).contains($0) }, [], "移動的當下就淘汰")
        XCTAssertEqual(cached(.full), [])
        await waitForIdle(pipeline)
        XCTAssertEqual(cached(.screen), [13, 14, 15, 16, 17])

        pipeline.focus(on: 16, in: files.lazy.map { $0 })
        await waitForIdle(pipeline)
        XCTAssertEqual(cached(.screen), [14, 15, 16, 17, 18])
        XCTAssertEqual(decoder.names(screen).count, 11, "移一張只多解一張")

        pipeline.focus(on: 0, in: files)
        await waitForIdle(pipeline)
        XCTAssertEqual(cached(.screen), [0, 1, 2])
        pipeline.focus(on: 0, in: [])
        XCTAssertEqual(pipeline.statistics.screens, 0)
    }

    func testRapidMovesSkipDecoding() async throws {
        let decoder = FakeDecoder(blocked: true)
        let pipeline = pipeline(decoder, concurrency: 2)
        let files = refs(100)
        for index in 0...30 { pipeline.focus(on: index, in: files) }
        let last = Task { try await pipeline.image(for: files[30], level: .screen) }
        await waitUntil("最後一張在等") { pipeline.statistics.waiting == 1 }
        XCTAssertLessThanOrEqual(pipeline.statistics.queued, 5)
        decoder.release()
        _ = try await last.value
        await waitForIdle(pipeline)
        // 一開始佔住名額的 2 張，加上最後的 5 張。
        XCTAssertLessThanOrEqual(decoder.names(screen).count, 7)
        XCTAssertEqual(pipeline.statistics.screens, 5)
    }

    func testCurrentGoesBeforePreloadAndThumbnails() async throws {
        let decoder = FakeDecoder(blocked: true)
        let pipeline = pipeline(decoder, concurrency: 1)
        let files = refs(10)
        let thumbnails = (0..<4).map { index in Task { try await pipeline.image(for: files[index], level: .thumbnail) } }
        await waitUntil("4 張縮圖排隊") { pipeline.statistics.waiting == 4 && decoder.active == 1 }
        pipeline.focus(on: 8, in: files)
        let current = Task { try await pipeline.image(for: files[8], level: .full) }
        await waitUntil("目前這張排隊") { pipeline.statistics.waiting == 5 }
        decoder.release()
        for task in thumbnails { _ = try await task.value }
        _ = try await current.value
        await waitForIdle(pipeline)

        XCTAssertEqual(decoder.peak, 1)
        XCTAssertEqual(decoder.calls.first?.maxPixelSize, thumbnail, "已經開始的不中斷")
        XCTAssertEqual(decoder.calls[1...5].map { [$0.name, "\($0.maxPixelSize)"] },
                       [["8", "1000"], ["8", "16384"], ["9", "1000"], ["7", "1000"], ["6", "1000"]])
        XCTAssertEqual(decoder.calls.dropFirst(6).map(\.maxPixelSize), [thumbnail, thumbnail, thumbnail])
    }

    func testBackgroundWorkLeavesASlotForCurrent() async throws {
        let decoder = FakeDecoder(blocked: true)
        let pipeline = pipeline(decoder, concurrency: 3)
        let files = refs(10)
        let thumbnails = files.map { file in Task { try await pipeline.image(for: file, level: .thumbnail) } }
        await waitUntil("縮圖都在等") { pipeline.statistics.waiting == 10 && decoder.active == 2 }
        XCTAssertEqual(pipeline.statistics.running, 2)
        pipeline.focus(on: 0, in: files)
        await waitUntil("目前這張馬上開始") { decoder.names(screen) == ["0"] }
        decoder.release()
        for task in thumbnails { _ = try await task.value }
        await waitForIdle(pipeline)
        XCTAssertLessThanOrEqual(decoder.peak, 3)
    }

    func testCancellationDropsQueuedWork() async throws {
        let decoder = FakeDecoder(blocked: true)
        let pipeline = pipeline(decoder, concurrency: 1)
        let files = refs(3)
        let tasks = files.map { file in Task { try await pipeline.image(for: file, level: .thumbnail) } }
        await waitUntil("3 個要求") { pipeline.statistics.waiting == 3 && decoder.active == 1 }
        for task in tasks { task.cancel() }
        for task in tasks {
            do {
                _ = try await task.value
                XCTFail("取消之後不應該有結果")
            } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        }
        XCTAssertEqual(pipeline.statistics.waiting, 0)
        XCTAssertEqual(pipeline.statistics.queued, 0, "排隊中的已移除")
        decoder.release()
        await waitForIdle(pipeline)
        XCTAssertEqual(decoder.calls.count, 1, "只有已經開始的那一張")
    }

    func testAlreadyCancelledTaskDoesNotHang() async throws {
        let decoder = FakeDecoder(blocked: true)
        let pipeline = pipeline(decoder)
        let file = ref("a")
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await pipeline.image(for: file, level: .screen)
        }
        let result = await task.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }
        XCTAssertEqual(pipeline.statistics.waiting, 0)
        decoder.release()
        await waitForIdle(pipeline)
    }

    /// 一個人取消，不影響等同一張圖的其他人。
    func testCancellingOneWaiterKeepsOthers() async throws {
        let decoder = FakeDecoder(blocked: true)
        let pipeline = pipeline(decoder)
        let file = ref("a")
        let first = Task { try await pipeline.image(for: file, level: .screen) }
        let second = Task { try await pipeline.image(for: file, level: .screen) }
        await waitUntil("兩個要求") { pipeline.statistics.waiting == 2 }
        first.cancel()
        let cancelled = await first.result
        XCTAssertThrowsError(try cancelled.get())
        decoder.release()
        _ = try await second.value
        XCTAssertEqual(decoder.calls.count, 1)
    }

    /// 移開時等待者收到取消；解到一半的那張在回來時直接接上，不重複解碼。
    func testLeavingAndReturningWhileDecoding() async throws {
        let decoder = FakeDecoder(blocked: true)
        let pipeline = pipeline(decoder, concurrency: 1)
        let files = refs(50)
        pipeline.focus(on: 0, in: files)
        await waitUntil("開始解第 0 張") { decoder.active == 1 }
        let waiting = Task { try await pipeline.image(for: files[0], level: .screen) }
        await waitUntil("在等") { pipeline.statistics.waiting == 1 }
        pipeline.focus(on: 40, in: files)
        let result = await waiting.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError) }

        pipeline.focus(on: 0, in: files)
        decoder.release()
        await waitForIdle(pipeline)
        XCTAssertEqual(decoder.names(screen), ["0", "1", "2"])
        XCTAssertNotNil(pipeline.cachedImage(for: files[0], level: .screen))
    }

    func testResultOutsideWindowIsNotCached() async throws {
        let decoder = FakeDecoder(blocked: true)
        let pipeline = pipeline(decoder, concurrency: 1)
        let files = refs(50)
        pipeline.focus(on: 0, in: files)
        await waitUntil("開始解第 0 張") { decoder.active == 1 }
        pipeline.focus(on: 40, in: files)
        decoder.release()
        await waitForIdle(pipeline)
        XCTAssertNil(pipeline.cachedImage(for: files[0], level: .screen))
        XCTAssertEqual(pipeline.statistics.screens, 5)
    }

    func testFullLevelReusesScreenImageThatWasNotDownscaled() async throws {
        let decoder = FakeDecoder(downscales: false)
        let pipeline = pipeline(decoder)
        let image = try await pipeline.image(for: ref("a"), level: .screen)
        XCTAssertTrue(pipeline.cachedImage(for: ref("a"), level: .full)?.image === image.image)
        _ = try await pipeline.image(for: ref("a"), level: .full)
        XCTAssertEqual(decoder.calls.count, 1)
    }

    func testChangingScreenLimitReloads() async throws {
        let decoder = FakeDecoder()
        let pipeline = pipeline(decoder)
        let files = refs(3)
        pipeline.focus(on: 1, in: files)
        await waitForIdle(pipeline)
        pipeline.setScreenPixelLimit(2000)
        XCTAssertNil(pipeline.cachedImage(for: files[1], level: .screen))
        await waitForIdle(pipeline)
        XCTAssertEqual(decoder.names(2000).sorted(), ["0", "1", "2"])
        XCTAssertNotNil(pipeline.cachedImage(for: files[1], level: .screen))
        pipeline.setScreenPixelLimit(2000)
        XCTAssertEqual(decoder.calls.count, 6)
    }

    func testThumbnailCacheIsBounded() async throws {
        let decoder = FakeDecoder()
        let cost = try decoder.decode("/fake/x", 1).byteCount
        let pipeline = pipeline(decoder, thumbnailBytes: cost * 10)
        for file in refs(40) { _ = try await pipeline.image(for: file, level: .thumbnail) }
        XCTAssertLessThanOrEqual(pipeline.statistics.thumbnails, 10)
        XCTAssertGreaterThanOrEqual(pipeline.statistics.thumbnails, 8)
        XCTAssertNotNil(pipeline.cachedImage(for: ref("39"), level: .thumbnail), "最近用到的還在")
        XCTAssertNil(pipeline.cachedImage(for: ref("0"), level: .thumbnail))
    }

    func testPreviewLevelHasItsOwnSizeAndCache() async throws {
        let decoder = FakeDecoder()
        let pipeline = pipeline(decoder)
        pipeline.focus(on: 0, in: refs(1))
        _ = try await pipeline.image(for: ref("9"), level: .preview)
        XCTAssertNotNil(pipeline.cachedImage(for: ref("9"), level: .preview))
        XCTAssertNil(pipeline.cachedImage(for: ref("9"), level: .thumbnail))
        XCTAssertEqual(decoder.names(512), ["9"])
        pipeline.focus(on: 1, in: refs(4))
        await waitForIdle(pipeline)
        XCTAssertNotNil(pipeline.cachedImage(for: ref("9"), level: .preview), "不受目前位置影響")
        XCTAssertEqual(pipeline.statistics.previews, 1)
    }

    func testErrorsReachEveryWaiter() async throws {
        let decoder = FakeDecoder()
        let pipeline = pipeline(decoder)
        await assertThrows(ImageDecodeError.corrupted) { _ = try await pipeline.image(for: ref("bad"), level: .screen) }
        XCTAssertNil(pipeline.cachedImage(for: ref("bad"), level: .screen))
        XCTAssertEqual(pipeline.statistics, .init())
    }

    func testCountsScreenDecodesOnly() async throws {
        let decoder = FakeDecoder()
        let pipeline = pipeline(decoder)
        for name in ["a", "b", "a"] { _ = try await pipeline.image(for: ref(name), level: .screen) }
        _ = try await pipeline.image(for: ref("a"), level: .thumbnail)
        XCTAssertEqual(pipeline.screenDecodeCount, 2, "快取裡有的與縮圖不算")
    }

    /// 用真正的解碼函式走一遍。
    func testRealDecoding() async throws {
        let pipeline = ImagePipeline()
        pipeline.setScreenPixelLimit(1200)
        let files = ["basic/photo_3000x2000.jpg", "basic/photo.heic", "naming/broken.jpg"].map {
            ImageRef(path: TestSamples.url($0).path, fileSize: 0, modificationDate: .distantPast)
        }
        pipeline.focus(on: 0, in: files)
        let first = try await pipeline.image(for: files[0], level: .screen)
        XCTAssertEqual(first.image.width, 1200)
        let small = try await pipeline.image(for: files[0], level: .thumbnail)
        XCTAssertEqual(small.image.width, 160)
        let large = try await pipeline.image(for: files[0], level: .full)
        XCTAssertEqual(large.image.width, 3000)
        await waitForIdle(pipeline)
        XCTAssertNotNil(pipeline.cachedImage(for: files[1], level: .screen))
        await assertThrows(ImageDecodeError.corrupted) { _ = try await pipeline.image(for: files[2], level: .screen) }
    }
}
