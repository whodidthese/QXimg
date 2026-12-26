import CoreGraphics
import Foundation
import Observation

/// 播放一個動畫檔：依每一格的延遲決定何時換格，在背景解出來再交給 `onFrame`。
@MainActor
@Observable
final class AnimationPlayer {
    private(set) var frameCount = 0
    /// 畫面上的那一格，從 0 起算。
    private(set) var frame = 0
    private(set) var isPlaying = true

    /// 每一格解碼的長邊上限。放大時改成完整解析度，下一格起生效。
    @ObservationIgnored var maxPixelSize: Int
    /// 畫面上那一格的影像。
    @ObservationIgnored private(set) var image: CGImage?
    @ObservationIgnored private let path: String
    @ObservationIgnored private let onFrame: (CGImage) -> Void
    @ObservationIgnored private var decoder: AnimationDecoder?
    @ObservationIgnored private var timeline = AnimationTimeline(delays: [], loopCount: 0)
    @ObservationIgnored private var task: Task<Void, Never>?
    /// 連續按上一格、下一格時，畫面還沒跟上的目標。
    @ObservationIgnored private var steppingTo: Int?

    init(path: String, firstFrame: CGImage, maxPixelSize: Int, onFrame: @escaping (CGImage) -> Void) {
        self.path = path
        image = firstFrame
        self.maxPixelSize = maxPixelSize
        self.onFrame = onFrame
        play()
    }

    /// 換到別張圖時呼叫。之後不會再送出任何一格。
    func stop() {
        task?.cancel()
        task = nil
        isPlaying = false
    }

    func toggle() {
        guard isPlaying else { return play() }
        stop()
    }

    /// 暫停。還沒讀到總格數時繼續讀完，才能換格。
    func pause() {
        guard isPlaying else { return }
        stop()
        if decoder == nil { task = Task { _ = try? await openDecoder() } }
    }

    /// 暫停時換格。動畫本來就會循環，所以頭尾相接。
    func step(_ offset: Int) {
        guard !isPlaying, frameCount > 1 else { return }
        show(((steppingTo ?? frame) + offset + frameCount) % frameCount)
    }

    func show(_ target: Int) {
        guard !isPlaying, let decoder, (0..<frameCount).contains(target) else { return }
        steppingTo = target
        task?.cancel()
        task = Task {
            guard let next = try? await decoder.frame(at: target, maxPixelSize: maxPixelSize), !Task.isCancelled else { return }
            present(next, target)
            steppingTo = nil
        }
    }

    /// 放大後以新的解析度重新解出目前這一格。播放中的話下一格就會換，不必做。
    func refresh() {
        if !isPlaying { show(steppingTo ?? frame) }
    }

    private func play() {
        task?.cancel()
        steppingTo = nil
        isPlaying = true
        task = Task {
            do {
                try await run()
                // 有限次數已經播完，停在最後一格。
                isPlaying = false
            } catch {
                if !Task.isCancelled { isPlaying = false }
            }
        }
    }

    private func openDecoder() async throws -> AnimationDecoder {
        if let decoder { return decoder }
        let opened = try await AnimationDecoder.open(path: path)
        try Task.checkCancellation()
        decoder = opened
        timeline = AnimationTimeline(opened.info)
        frameCount = opened.info.frameCount
        return opened
    }

    private func run() async throws {
        let decoder = try await openDecoder()
        // 停在最後一格時從頭播，其他從目前這一格繼續。
        let base = frame == frameCount - 1 ? 0 : timeline.start(ofFrame: frame)
        let clock = ContinuousClock()
        let start = clock.now
        var upcoming: (index: Int, image: CGImage)?
        while true {
            let position = timeline.position(at: base + (clock.now - start) / .seconds(1))
            if position.frame != frame {
                let next: CGImage
                if let upcoming, upcoming.index == position.frame {
                    next = upcoming.image
                } else {
                    next = try await decoder.frame(at: position.frame, maxPixelSize: maxPixelSize)
                }
                try Task.checkCancellation()
                present(next, position.frame)
            }
            guard let change = position.nextChange else { return }
            // 先解好下一格，時間到就能直接換。
            let following = timeline.position(at: change).frame
            if following != frame {
                upcoming = (following, try await decoder.frame(at: following, maxPixelSize: maxPixelSize))
            }
            try await clock.sleep(until: start + .seconds(change - base), tolerance: .milliseconds(1))
        }
    }

    private func present(_ next: CGImage, _ index: Int) {
        image = next
        frame = index
        onFrame(next)
    }
}
