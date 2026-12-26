import Foundation
import Synchronization

/// 監看一個資料夾：新增、刪除、改名時通知。只監看這一層，不含子資料夾。
///
/// 資料夾的事件不包含「檔案內容被直接改寫」，所以可以另外用 `follow(_:)` 指定一個要留意內容的檔案（目前這張圖）。
/// 開著的檔案描述元在 `stop()` 或物件釋放時關閉。
final class FolderWatcher: Sendable {
    /// 第一個事件之後等這麼久才通知，期間的事件合併成一次。變動一直持續時，每隔這段時間通知一次。
    static let coalescingInterval = 0.25

    private struct State {
        var folder: (any DispatchSourceFileSystemObject)?
        var file: (any DispatchSourceFileSystemObject)?
        var followedPath: String?
        /// 跟著的檔案被刪除或換掉，通知時要重新開啟。
        var needsReopen = false
        var isScheduled = false
        var isStopped = false
    }

    private let state = Mutex(State())
    private let queue = DispatchQueue(label: "com.hotsteed.qximg.folder-watcher", qos: .utility)
    private let onChange: @MainActor @Sendable () -> Void

    /// 在背景開始監看。回傳之後的變動都會通知，所以先開始監看、再列資料夾，中間的變動才不會漏掉。
    ///
    /// - Parameter onChange: 在主執行緒呼叫。收到後重新列一次資料夾，用 `ListReconciler` 比對。
    @concurrent static func start(_ folder: URL,
                                  onChange: @escaping @MainActor @Sendable () -> Void) async throws -> FolderWatcher {
        let watcher = FolderWatcher(onChange: onChange)
        guard let source = watcher.makeSource(path: folder.path, isFolder: true) else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: folder.path])
        }
        watcher.state.withLock { $0.folder = source }
        return watcher
    }

    private init(onChange: @escaping @MainActor @Sendable () -> Void) {
        self.onChange = onChange
    }

    deinit { stop() }

    /// 停止監看。在主執行緒呼叫時，回傳之後保證不會再通知。
    func stop() {
        state.withLock { state in
            state.isStopped = true
            state.folder?.cancel()
            state.file?.cancel()
            state.folder = nil
            state.file = nil
        }
    }

    /// 另外留意這個檔案的內容，取代上一個。傳入 `nil` 就不再留意。
    func follow(_ path: String?) {
        state.withLock { $0.followedPath = path }
        queue.async { [weak self] in self?.reopenFollowedFile() }
    }

    private func reopenFollowedFile() {
        let path = state.withLock { state in
            state.file?.cancel()
            state.file = nil
            state.needsReopen = false
            return state.isStopped ? nil : state.followedPath
        }
        guard let path, let source = makeSource(path: path, isFolder: false) else { return }
        state.withLock { state in
            if state.isStopped || state.followedPath != path { source.cancel() } else { state.file = source }
        }
    }

    private func makeSource(path: String, isFolder: Bool) -> (any DispatchSourceFileSystemObject)? {
        // O_EVTONLY：只接收事件，不會讓外接磁碟無法退出。
        let descriptor = open(path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename, .revoke], queue: queue)
        source.setEventHandler { [weak self, unowned source] in
            let isGone = !isFolder && !source.data.isDisjoint(with: [.delete, .rename, .revoke])
            self?.changed(fileIsGone: isGone)
        }
        source.setCancelHandler { close(descriptor) }
        source.activate()
        return source
    }

    private func changed(fileIsGone: Bool) {
        let shouldSchedule = state.withLock { state in
            if fileIsGone { state.needsReopen = true }
            guard !state.isStopped, !state.isScheduled else { return false }
            state.isScheduled = true
            return true
        }
        guard shouldSchedule else { return }
        queue.asyncAfter(deadline: .now() + Self.coalescingInterval) { [weak self] in self?.notify() }
    }

    private func notify() {
        let needsReopen = state.withLock { state in
            state.isScheduled = false
            // 之前開不起來的（檔案當時不在）也再試一次。
            return state.needsReopen || (state.followedPath != nil && state.file == nil)
        }
        if needsReopen { reopenFollowedFile() }
        Task { @MainActor [weak self] in
            guard let self, !state.withLock({ $0.isStopped }) else { return }
            onChange()
        }
    }
}
