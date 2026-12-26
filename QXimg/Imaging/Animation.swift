import CoreGraphics
import Foundation
import ImageIO

/// 動畫的格數、每格延遲與循環次數。靜態圖是一格、沒有延遲。
struct AnimationInfo: Sendable, Equatable {
    let frameCount: Int
    /// 每一格顯示的秒數，已套用 `effectiveDelay` 的規則。靜態圖是空陣列。
    let delays: [TimeInterval]
    /// 總共播放幾次，0 是無限循環。
    let loopCount: Int

    var isAnimated: Bool { frameCount > 1 }
    var totalDuration: TimeInterval { delays.reduce(0, +) }

    /// 比照瀏覽器：10 ms 以下（包含沒有寫）當成 100 ms。
    static func effectiveDelay(_ delay: TimeInterval) -> TimeInterval {
        // APNG 的延遲是單精度浮點數（0.1 讀出來是 0.10000000149），取到微秒。
        let rounded = (delay * 1_000_000).rounded() / 1_000_000
        return rounded > 0.01 ? rounded : 0.1
    }

    init(source: CGImageSource) {
        // 多格但不是動畫的檔案（多頁 TIFF、各種尺寸的 ICO）沒有這些字典，當成靜態圖。
        // 各格式字典裡的鍵名稱相同，以 GIF 的常數代表。
        let count = CGImageSourceGetCount(source)
        let dictionaries = [kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary,
                            kCGImagePropertyWebPDictionary, kCGImagePropertyHEICSDictionary]
        let container = count > 1 ? CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:] : [:]
        guard let kind = dictionaries.first(where: { container[$0] != nil }),
              let animation = container[kind] as? [CFString: Any] else {
            (frameCount, delays, loopCount) = (1, [], 0)
            return
        }
        // 系統給的 DelayTime 已經被調整過，要用 UnclampedDelayTime。APNG 的總表沒有它，得逐格讀。
        let summary = animation[kCGImagePropertyGIFFrameInfoArray] as? [[CFString: Any]] ?? []
        frameCount = count
        loopCount = max(0, animation[kCGImagePropertyGIFLoopCount] as? Int ?? 0)
        delays = (0..<count).map { index in
            var frame = index < summary.count ? summary[index] : [:]
            if frame[kCGImagePropertyGIFUnclampedDelayTime] == nil {
                frame = ImageDecoder.properties(of: source, at: index)[kind] as? [CFString: Any] ?? frame
            }
            let delay = frame[kCGImagePropertyGIFUnclampedDelayTime] ?? frame[kCGImagePropertyGIFDelayTime]
            return Self.effectiveDelay(delay as? TimeInterval ?? 0)
        }
    }
}

/// 逐格解出一個動畫檔。檔案保持開啟，依序取格時不必從頭解。
actor AnimationDecoder {
    nonisolated let info: AnimationInfo
    private let path: String
    private let source: CGImageSource

    private init(path: String) throws {
        self.path = path
        source = try ImageDecoder.openSource(path: path)
        info = AnimationInfo(source: source)
    }

    /// 在背景開檔並讀出每一格的延遲。靜態圖也能開，`info.isAnimated` 是 `false`。
    @concurrent static func open(path: String) async throws -> AnimationDecoder {
        try AnimationDecoder(path: path)
    }

    /// 某一格的完整畫面（已和之前的格合成、已套用方向）。超出範圍或解不出來時丟出 `.corrupted`。
    func frame(at index: Int, maxPixelSize: Int = ImageDecoder.maximumPixelSize) throws -> CGImage {
        try Task.checkCancellation()
        guard (0..<info.frameCount).contains(index),
              let frame = autoreleasepool(invoking: {
                  ImageDecoder.frame(of: source, at: index, maxPixelSize: maxPixelSize)
              })
        else { throw ImageDecodeError.corrupted }
        return frame.image
    }
}

/// 從「播放了多久」算出「現在是第幾格」。純計算，不含計時器。
///
/// 暫停就是停止增加經過時間；從某一格繼續播放時，經過時間從 `start(ofFrame:)` 開始算。
struct AnimationTimeline: Sendable, Equatable {
    struct Position: Equatable, Sendable {
        let frame: Int
        /// 有限次數已經播完，停在最後一格。
        let isFinished: Bool
        /// 下一次換格（或播完）時的經過時間。已播完時是 `nil`。
        let nextChange: TimeInterval?
    }

    /// 每一格結束的時間。用整數微秒，避免 0.1 累加的誤差讓換格的時間點晚一格。
    private let ends: [Int]
    private let loopCount: Int

    /// - Parameter loopCount: 總共播放幾次，0 是無限循環。
    init(delays: [TimeInterval], loopCount: Int) {
        var total = 0
        ends = delays.map { delay in
            total += max(1, Self.microseconds(delay))
            return total
        }
        self.loopCount = max(0, loopCount)
    }

    init(_ info: AnimationInfo) {
        self.init(delays: info.delays, loopCount: info.loopCount)
    }

    func position(at elapsed: TimeInterval) -> Position {
        guard let duration = ends.last else { return Position(frame: 0, isFinished: true, nextChange: nil) }
        let time = Self.microseconds(elapsed)
        let loop = time / duration
        if loopCount > 0, loop >= loopCount {
            return Position(frame: ends.count - 1, isFinished: true, nextChange: nil)
        }
        let offset = time % duration
        let frame = ends.firstIndex { offset < $0 } ?? ends.count - 1
        return Position(frame: frame, isFinished: false,
                        nextChange: TimeInterval(loop * duration + ends[frame]) / 1_000_000)
    }

    /// 第一輪中，某一格開始顯示時的經過時間。
    func start(ofFrame frame: Int) -> TimeInterval {
        let index = min(frame, ends.count - 1)
        return index > 0 ? TimeInterval(ends[index - 1]) / 1_000_000 : 0
    }

    private static func microseconds(_ seconds: TimeInterval) -> Int {
        seconds.isNaN ? 0 : Int((min(max(seconds, 0), 1e9) * 1_000_000).rounded())
    }
}
