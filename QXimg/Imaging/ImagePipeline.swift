import Foundation
import Synchronization

/// 要解碼的檔案。大小與修改時間來自列資料夾的結果，內容改寫後會變成不同的鍵，舊的快取就不會被拿來用。
struct ImageRef: Hashable, Sendable {
    let path: String
    let fileSize: Int
    let modificationDate: Date
}

enum ImageLevel: Hashable, Sendable {
    /// 縮圖列用的小圖。
    case thumbnail
    /// 網格裡較大的縮圖。排程和 `thumbnail` 相同，快取分開。
    case preview
    /// 「符合視窗」與預載用，長邊不超過 `setScreenPixelLimit` 設定的值。
    case screen
    /// 原始尺寸，單邊不超過 `ImageDecoder.maximumPixelSize`。
    case full
}

/// 解碼的排程、去重、預載與快取。
///
/// 每個方法都可以在任何執行緒呼叫，包括主執行緒：只在鎖裡改動記憶體中的狀態，不讀檔、不等待解碼。
///
/// 切換圖片時先呼叫 `focus(on:in:)`，再用 `cachedImage(for:level:)` 同步取得；沒有的話才 `await image(for:level:)`。
final class ImagePipeline: Sendable {
    /// 在背景執行緒執行，傳入路徑與長邊上限。
    typealias Decode = @Sendable (_ path: String, _ maxPixelSize: Int) throws -> DecodedImage

    /// 快取與排程的上限都在這裡。
    struct Configuration: Sendable {
        /// 縮圖的長邊像素。
        var thumbnailPixelSize = 160
        /// 縮圖快取的總量。160 像素的縮圖一張約 70 KB，放得下一千多張。
        var thumbnailCacheBytes = 96 * 1024 * 1024
        /// 網格較大的縮圖的長邊像素，以及快取的總量。
        var previewPixelSize = 512
        var previewCacheBytes = 128 * 1024 * 1024
        /// 螢幕等級的長邊像素，介面層知道螢幕大小後會用 `setScreenPixelLimit` 改掉。
        var screenPixelSize = 2560
        /// 前後各預載幾張。螢幕等級的快取留「目前這張加前後各幾張」，完整等級只留目前這張。
        var preloadRadius = 2
        /// 同時解碼的數量。大於 1 時會保留一個名額給目前這張，預載與縮圖不會佔滿。
        var maxConcurrentDecodes = min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))
    }

    /// 測試與除錯用。
    struct Statistics: Equatable, Sendable {
        var queued = 0, running = 0, waiting = 0
        var thumbnails = 0, previews = 0, screens = 0, fulls = 0
    }

    private enum Priority: Int { case thumbnail, preload, current }

    private struct Key: Hashable {
        let ref: ImageRef
        let level: ImageLevel
        let maxPixelSize: Int
    }

    private typealias Waiter = CheckedContinuation<DecodedImage, any Error>

    private struct Job {
        /// 同一個優先順序裡，數字小的先解。
        var order: Int
        var isRunning = false
        var waiters: [Int: Waiter] = [:]
    }

    private struct State {
        var screenPixelSize: Int
        /// 預載範圍，依需要的順序；第一個是目前這張。`nil` 是還沒呼叫過 `focus`。
        var window: [ImageRef]?
        var jobs: [Key: Job] = [:]
        var running = 0
        var lastNumber = 0
        var screenDecodes = 0
        var thumbnails: ImageCache<Key>
        var previews: ImageCache<Key>
        var screens: ImageCache<Key>
        var fulls: ImageCache<Key>

        mutating func nextNumber() -> Int {
            lastNumber += 1
            return lastNumber
        }
    }

    private let configuration: Configuration
    private let decode: Decode
    private let state: Mutex<State>
    private let queue = DispatchQueue(label: "com.hotsteed.qximg.decode", attributes: .concurrent)

    init(configuration: Configuration = Configuration(), decode: @escaping Decode = ImageDecoder.decode) {
        self.configuration = configuration
        self.decode = decode
        state = Mutex(State(
            screenPixelSize: configuration.screenPixelSize,
            thumbnails: ImageCache(byteLimit: configuration.thumbnailCacheBytes),
            previews: ImageCache(byteLimit: configuration.previewCacheBytes),
            screens: ImageCache(countLimit: configuration.preloadRadius * 2 + 1),
            fulls: ImageCache(countLimit: 1)))
    }

    // MARK: 取得影像

    /// 已經在快取裡就立刻回傳。
    ///
    /// 要完整等級、而螢幕等級的影像本來就沒有縮小時，回傳螢幕等級的那一張。
    func cachedImage(for ref: ImageRef, level: ImageLevel) -> DecodedImage? {
        state.withLock { cached(ref, level, &$0) }
    }

    /// 快取裡有就直接回傳，否則排進解碼並等待。同一張同一個等級的要求共用一次解碼。
    ///
    /// 呼叫端的 `Task` 被取消，或 `focus` 移到別處使這張離開範圍時，丟出 `CancellationError`；
    /// 檔案解不出來時丟出 `ImageDecodeError`。縮圖不受 `focus` 影響，捲出畫面時由呼叫端取消。
    func image(for ref: ImageRef, level: ImageLevel) async throws -> DecodedImage {
        let id = state.withLock { $0.nextNumber() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiter in
                let (hit, started) = state.withLock { state -> (DecodedImage?, [Key: Priority]) in
                    if let hit = cached(ref, level, &state) { return (hit, [:]) }
                    let key = key(ref, level, state)
                    var job = state.jobs[key] ?? Job(order: state.nextNumber())
                    job.waiters[id] = waiter
                    state.jobs[key] = job
                    return (nil, startJobs(&state))
                }
                if let hit { waiter.resume(returning: hit) }
                run(started)
                // 登記之前就已經取消的話，下面的 onCancel 找不到這個等待者，在這裡補做。
                if Task.isCancelled { cancelWaiter(id) }
            }
        } onCancel: {
            cancelWaiter(id)
        }
    }

    // MARK: 目前位置

    /// 告訴管線現在看的是 `files` 的第 `index` 張。
    ///
    /// 立刻排入這一張與前後各 `preloadRadius` 張的螢幕等級，取消並淘汰離開範圍的螢幕等級與完整等級。
    /// 清單內容改變時也要再呼叫一次；`index` 不在清單裡（例如清單變空）就全部取消並淘汰。
    /// 只讀範圍內的那幾項，所以可以傳入 `items.lazy.map { … }`，不必先轉換整個清單。
    func focus<Files: RandomAccessCollection>(on index: Int, in files: Files)
        where Files.Element == ImageRef, Files.Index == Int {
        var window: [ImageRef] = []
        if files.indices.contains(index) {
            window.append(files[index])
            for distance in 1...max(1, configuration.preloadRadius) where configuration.preloadRadius > 0 {
                for neighbor in [index + distance, index - distance] where files.indices.contains(neighbor) {
                    window.append(files[neighbor])
                }
            }
        }
        update { state in
            state.window = window
            let current = window.first
            state.screens.removeAll { !window.contains($0.ref) }
            state.fulls.removeAll { $0.ref != current }
            var cancelled: [Waiter] = []
            for (key, job) in state.jobs {
                let isOutside = switch key.level {
                case .thumbnail, .preview: false
                case .screen: !window.contains(key.ref)
                case .full: key.ref != current
                }
                guard isOutside else { continue }
                cancelled += job.waiters.values
                state.jobs[key]?.waiters = [:]
            }
            return cancelled
        }
    }

    /// 設定螢幕等級的長邊上限：視窗所在螢幕較長一邊的實體像素。改變時，舊尺寸的快取會淘汰並重新預載。
    func setScreenPixelLimit(_ pixels: Int) {
        let limit = min(max(pixels, 1), ImageDecoder.maximumPixelSize)
        update { state in
            guard state.screenPixelSize != limit else { return [] }
            state.screenPixelSize = limit
            state.screens.removeAll { $0.maxPixelSize != limit }
            return []
        }
    }

    var statistics: Statistics {
        state.withLock { state in
            Statistics(queued: state.jobs.values.count { !$0.isRunning }, running: state.running,
                       waiting: state.jobs.values.reduce(0) { $0 + $1.waiters.count },
                       thumbnails: state.thumbnails.count, previews: state.previews.count, screens: state.screens.count, fulls: state.fulls.count)
        }
    }

    /// 從建立到現在，開始解碼過的螢幕等級張數。量測快速切換時用。
    var screenDecodeCount: Int { state.withLock { $0.screenDecodes } }

    // MARK: 內部（標明 state 參數的都在鎖裡執行）

    private func key(_ ref: ImageRef, _ level: ImageLevel, _ state: State) -> Key {
        let limit = switch level {
        case .thumbnail: configuration.thumbnailPixelSize
        case .preview: configuration.previewPixelSize
        case .screen: state.screenPixelSize
        case .full: ImageDecoder.maximumPixelSize
        }
        return Key(ref: ref, level: level, maxPixelSize: limit)
    }

    private func cached(_ ref: ImageRef, _ level: ImageLevel, _ state: inout State) -> DecodedImage? {
        let key = key(ref, level, state)
        switch level {
        case .thumbnail: return state.thumbnails[key]
        case .preview: return state.previews[key]
        case .screen: return state.screens[key]
        case .full:
            if let image = state.fulls[key] { return image }
            let screen = state.screens[self.key(ref, .screen, state)]
            return screen?.wasDownscaled == false ? screen : nil
        }
    }

    /// 改動預載範圍或尺寸，然後讓工作清單符合新的狀態。`change` 回傳要通知取消的等待者。
    private func update(_ change: (inout State) -> [Waiter]) {
        let (cancelled, started) = state.withLock { state in
            let cancelled = change(&state)
            // 重新編號，讓目前這張與最近的鄰居排在前面。
            for ref in state.window ?? [] {
                let key = key(ref, .screen, state)
                guard state.screens[key] == nil else { continue }
                state.jobs[key, default: Job(order: 0)].order = state.nextNumber()
            }
            dropUnwantedJobs(&state)
            return (cancelled, startJobs(&state))
        }
        for waiter in cancelled { waiter.resume(throwing: CancellationError()) }
        run(started)
    }

    private func cancelWaiter(_ id: Int) {
        let waiter = state.withLock { state -> Waiter? in
            guard let key = state.jobs.first(where: { $0.value.waiters[id] != nil })?.key else { return nil }
            let waiter = state.jobs[key]?.waiters.removeValue(forKey: id)
            dropUnwantedJobs(&state)
            return waiter
        }
        waiter?.resume(throwing: CancellationError())
    }

    private func isPreloaded(_ key: Key, _ state: State) -> Bool {
        key.level == .screen && key.maxPixelSize == state.screenPixelSize && state.window?.contains(key.ref) == true
    }

    /// 移除排隊中、已經沒有人要的工作。執行中的無法中斷，留著讓之後的要求可以接上，做完再決定要不要保留。
    private func dropUnwantedJobs(_ state: inout State) {
        for (key, job) in state.jobs where !job.isRunning && job.waiters.isEmpty && !isPreloaded(key, state) {
            state.jobs[key] = nil
        }
    }

    private func priority(_ key: Key, _ state: State) -> Priority {
        if key.level == .thumbnail || key.level == .preview { return .thumbnail }
        guard let window = state.window else { return .current }
        return key.ref == window.first ? .current : .preload
    }

    /// 依優先順序把排隊中的工作標成執行中，直到名額用完。
    private func startJobs(_ state: inout State) -> [Key: Priority] {
        var started: [Key: Priority] = [:]
        let limit = max(1, configuration.maxConcurrentDecodes)
        while state.running < limit {
            var best: (key: Key, priority: Priority, order: Int)?
            for (key, job) in state.jobs where !job.isRunning {
                let priority = priority(key, state)
                if let best, (best.priority.rawValue, -best.order) > (priority.rawValue, -job.order) { continue }
                best = (key, priority, job.order)
            }
            guard let best else { break }
            // 最後一個名額留給目前這張。
            if best.priority != .current, limit > 1, state.running >= limit - 1 { break }
            state.jobs[best.key]?.isRunning = true
            state.running += 1
            if best.key.level == .screen { state.screenDecodes += 1 }
            started[best.key] = best.priority
        }
        return started
    }

    private func run(_ started: [Key: Priority]) {
        for (key, priority) in started {
            queue.async(qos: priority == .thumbnail ? .utility : .userInitiated) { [self] in
                finish(key, Result { try decode(key.ref.path, key.maxPixelSize) })
            }
        }
    }

    private func finish(_ key: Key, _ result: Result<DecodedImage, any Error>) {
        let (waiters, started) = state.withLock { state -> ([Waiter], [Key: Priority]) in
            let job = state.jobs.removeValue(forKey: key)
            state.running -= 1
            if case .success(let image) = result { store(image, for: key, &state) }
            return (job.map { Array($0.waiters.values) } ?? [], startJobs(&state))
        }
        for waiter in waiters { waiter.resume(with: result) }
        run(started)
    }

    /// 解碼期間目前位置可能已經移走，離開範圍的結果不放進快取。縮圖一律保留。
    private func store(_ image: DecodedImage, for key: Key, _ state: inout State) {
        switch key.level {
        case .thumbnail:
            state.thumbnails[key] = image
        case .preview:
            state.previews[key] = image
        case .screen:
            if state.window == nil || isPreloaded(key, state) { state.screens[key] = image }
        case .full:
            if state.window == nil || state.window?.first == key.ref { state.fulls[key] = image }
        }
    }
}

/// 超過上限時淘汰最久沒用到的。由 `ImagePipeline` 的鎖保護。
private struct ImageCache<Key: Hashable> {
    private struct Entry {
        let image: DecodedImage
        var lastUse: Int
    }

    private let byteLimit: Int
    private let countLimit: Int
    private var entries: [Key: Entry] = [:]
    private var bytes = 0
    private var clock = 0

    init(byteLimit: Int = .max, countLimit: Int = .max) {
        self.byteLimit = byteLimit
        self.countLimit = countLimit
    }

    var count: Int { entries.count }

    subscript(key: Key) -> DecodedImage? {
        mutating get {
            clock += 1
            entries[key]?.lastUse = clock
            return entries[key]?.image
        }
        set {
            clock += 1
            if let old = entries.removeValue(forKey: key) { bytes -= old.image.byteCount }
            guard let newValue else { return }
            entries[key] = Entry(image: newValue, lastUse: clock)
            bytes += newValue.byteCount
            evict()
        }
    }

    mutating func removeAll(where shouldRemove: (Key) -> Bool) {
        for key in Array(entries.keys) where shouldRemove(key) { self[key] = nil }
    }

    private mutating func evict() {
        guard bytes > byteLimit || entries.count > countLimit else { return }
        // 依總量淘汰時一次多清一些，才不會之後每放一張都要重新排序。
        let byteTarget = byteLimit / 10 * 9
        for (key, _) in entries.sorted(by: { $0.value.lastUse < $1.value.lastUse }) {
            guard entries.count > 1, bytes > byteTarget || entries.count > countLimit else { break }
            self[key] = nil
        }
    }
}
