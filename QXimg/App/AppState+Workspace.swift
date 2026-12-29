import AppKit

/// 側邊面板的分頁。值會存進設定，不要改名。
enum PanelTab: String, CaseIterable {
    case workspace, folders, history
}

extension AppState {
    // MARK: - 加入與搬移

    /// 把目前的圖（網格裡是所有選取的）送進工作空間。
    func sendToWorkspace(_ mode: TransferMode) {
        let targets = selectedItems
        guard !targets.isEmpty, mode == .copy || !isChangingFile else { return }
        // 已經在工作空間的資料夾裡的不會搬走。
        let isInside = settings.workspace?.path == targets.first.map { ($0.path as NSString).deletingLastPathComponent }
        confirmLeaving(if: mode == .move && includesCurrent(targets) && !isInside) { [self] in
            guard mode == .copy || !isChangingFile, let folder = workspaceOrChoose() else { return }
            send(targets.map(\.url), originals: targets, into: folder, mode: mode)
        }
    }

    /// 拖到工作空間分頁的檔案，等於複製。
    func addDropped(_ urls: [URL]) {
        guard !urls.isEmpty, let folder = workspaceOrChoose() else { return }
        send(urls, originals: [], into: folder, mode: .copy)
    }

    /// 還沒選工作空間時先請使用者選。取消就是 `nil`。
    private func workspaceOrChoose() -> URL? {
        if let folder = settings.workspace { return folder }
        chooseWorkspace()
        return settings.workspace
    }

    func chooseWorkspace() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose a Workspace Folder")
        panel.message = String(localized: "Images you add are copied into this folder.")
        panel.prompt = String(localized: "Choose")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if let folder = chooseFolder(panel) { setWorkspace(folder) }
    }

    /// `nil` 是關閉工作空間，不動資料夾。
    func setWorkspace(_ folder: URL?) {
        settings.setWorkspace(folder)
        workspace.restart()
        workspaceFolderChanged()
        cleanWorkspace()
    }

    private func send(_ urls: [URL], originals: [FileItem], into folder: URL, mode: TransferMode) {
        // 按住 ⌘D 不放時，還在排隊的同一張不重複排。
        let new = mode == .move ? urls : urls.filter { !pendingCopies.contains($0.path) }
        guard !new.isEmpty else { return }
        if mode == .move { isChangingFile = true } else { pendingCopies.formUnion(new.map(\.path)) }
        let shown = current
        enqueue { [self] in
            defer { if mode == .move { isChangingFile = false } else { pendingCopies.subtract(new.map(\.path)) } }
            // 工作空間只放圖片。
            let images = new.filter { ImageFormat.canOpen(fileNamed: $0.lastPathComponent) }
            let results = await FileTransfer.transfer(images, into: folder, mode: mode)
            let receipts = results.compactMap(\.receipt)
            for receipt in receipts { if let trashed = receipt.trashedOriginal { didTrash(trashed) } }
            if !receipts.isEmpty {
                let moved = mode == .move ? Dictionary(originals.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a }) : [:]
                let change = FileChange(.transfer(.init(receipts: receipts, originals: moved)))
                removeFromList(receipts.compactMap { moved[$0.original.path] }, for: change)
                register(change)
            }
            let present = Set(results.filter { if case .success = $0.result { true } else { false } }.map(\.source.path))
            if let item = inWorkspaceTarget, present.contains(item.path), settings.workspace == folder {
                inWorkspaceCache[item] = true
                isInWorkspace = true
            }
            reportTransfer(results, mode: mode, unsupported: new.filter { !images.contains($0) }, offersUndo: !receipts.isEmpty)
            // 等待期間使用者已經換到別張時不再跳。有還沒輸出的標記時留在這一張：加入工作空間不會丟掉標記。
            if mode == .copy, !originals.isEmpty, settings.advancesAfterAdding, !isGridVisible, !receipts.isEmpty, current?.path == shown?.path,
               !hasUnsavedMarkups, markupInput == nil {
                step(1)
            }
        }
    }

    /// 說明一批的結果：成功、已經在裡面、失敗各幾張。
    func reportTransfer(_ results: [TransferItem], mode: TransferMode, unsupported: [URL] = [], offersUndo: Bool) {
        var done = 0, already = 0, isInside = false
        var failures: [(name: String, reason: String)] = unsupported.map {
            ($0.lastPathComponent, String(localized: "This format isn’t supported."))
        }
        for item in results {
            let name = item.source.lastPathComponent
            switch item.result {
            case .success(.done): done += 1
            case .success(.alreadyInFolder): already += 1
            case .success(.sourceIsInFolder):
                already += 1
                isInside = true
            case .failure(let error): failures.append((name, error.message(name: name)))
            case .cancelled: failures.append((name, FileOperationError.system(ECANCELED).message(name: name)))
            }
        }
        let count = results.count + unsupported.count
        let message: String
        if count == 1 {
            if let failure = failures.first {
                message = (mode == .copy ? String(localized: "Couldn’t add “\(failure.name)” to the workspace.")
                    : String(localized: "Couldn’t move “\(failure.name)” to the workspace.")).followed(by: failure.reason)
            } else if already > 0 {
                message = isInside ? String(localized: "This image is in the workspace folder")
                    : String(localized: "Already in the workspace")
            } else {
                message = mode == .copy ? String(localized: "Added to the workspace") : String(localized: "Moved to the workspace")
            }
        } else {
            let summary = Self.summary([
                (done, mode == .copy ? String(localized: "Added \(done) images to the workspace")
                    : String(localized: "Moved \(done) images to the workspace")),
                (already, String(localized: "\(already) already in the workspace")),
                (failures.count, String(localized: "\(failures.count) failed")),
            ])
            message = failures.first.map { summary + "\n" + $0.name + ": " + $0.reason } ?? summary
        }
        show([Toast(message: message, isError: !failures.isEmpty, offersUndo: offersUndo)])
    }

    // MARK: - 「已加入」

    /// 工具列按鈕看的那一張。選了好幾張時沒有單一的答案。
    private var inWorkspaceTarget: FileItem? {
        guard isGridVisible else { return current }
        return gridSelection.count == 1 ? selectedItems.first : nil
    }

    /// 目前的圖換了就呼叫。查詢可能要讀完整個檔案，所以在背景做，換圖時取消；停留一下才開始，快速切換時不讀檔。
    func updateInWorkspace(keepsUntilKnown: Bool = false) {
        inWorkspaceTask?.cancel()
        inWorkspaceTask = nil
        func set(_ value: Bool) { if isInWorkspace != value { isInWorkspace = value } }
        guard let folder = settings.workspace, let item = inWorkspaceTarget else { return set(false) }
        if (item.path as NSString).deletingLastPathComponent == folder.path { return set(true) }
        if let known = inWorkspaceCache[item] { return set(known) }
        if !keepsUntilKnown { set(false) }
        inWorkspaceTask = Task(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let copy = try? await FileTransfer.existingCopy(of: item.url, in: folder)
            guard !Task.isCancelled else { return }
            inWorkspaceCache[item] = copy != nil
            set(copy != nil)
        }
    }

    /// 工作空間裡的檔案有變動，或換了一個工作空間。
    func workspaceFolderChanged() {
        inWorkspaceCache = [:]
        updateInWorkspace(keepsUntilKnown: true)
    }

    // MARK: - 側邊面板的項目

    /// 點工作空間分頁的一列：清單換成工作空間，順序與面板相同。
    func openWorkspaceItem(at position: Int) {
        guard let folder = settings.workspace, workspace.items.indices.contains(position) else { return }
        let list = workspace.items.map(\.item), item = list[position]
        // 就是畫面上這一張時，只換清單。
        confirmLeaving(if: item != current) { [self] in
            leaveGrid()
            history.record(item.url, isFolder: false)
            if source == .workspace(folder), let known = items.firstIndex(where: { $0.path == item.path }) { return move(to: known) }
            openList(list, index: position, source: .workspace(folder))
        }
    }

    /// 資料夾分頁顯示的資料夾：清單的來源，或目前這張圖所在的地方。
    var browsedFolder: URL? {
        if let folder = source.folder { return folder }
        return current.map { URL(fileURLWithPath: ($0.path as NSString).deletingLastPathComponent, isDirectory: true) }
    }

    func browse(_ folder: URL) { open(urls: [folder], isBrowsing: true) }

    /// 點一筆歷史等於再開一次。已經不在的就說明並移除。
    func openHistory(_ entry: HistoryEntry) {
        let number = openNumber
        Task {
            guard await FileOperations.missing(among: [entry.path]).isEmpty else {
                history.remove(entry)
                return showMissingItem()
            }
            // 檢查的期間使用者又開了別的。
            if number == openNumber { open(urls: [entry.url]) }
        }
    }

    func showMissingItem() {
        show([Toast(message: String(localized: "This item is no longer there"), isError: true)])
    }

    /// 記錄一次開啟。一次開很多個檔案時只記前面幾個，才不會把其他的歷史都擠掉。
    func recordOpening(_ request: OpenRequest, rejected: [URL]) {
        let failed = Set(rejected.map(FolderListing.path(of:)))
        let folders = request.folders.filter { !failed.contains(FolderListing.path(of: $0)) }
        let opened = folders.map { ($0, true) } + FolderListing.sorted(request.files).map { ($0.url, false) }
        // 最後記的在最上面，所以倒過來，第一個（畫面上的那一張）才會在最前面。
        for (url, isFolder) in opened.prefix(10).reversed() { history.record(url, isFolder: isFolder) }
    }

    /// 面板裡某一個檔案丟進垃圾桶。不一定在目前的清單裡，大小與修改時間先讀出來，還原時才放得回去。
    func trashPanelItem(at path: String) {
        Task {
            guard let item = await FolderListing.items(at: [path])[path] else { return showMissingItem() }
            moveToTrash([item])
        }
    }
}

// MARK: -

/// 工作空間分頁的清單，以及監看工作空間的資料夾。
@MainActor
@Observable
final class WorkspaceModel {
    enum Status { case loading, ready, missing, unreadable }

    private(set) var items: [WorkspaceItem] = []
    private(set) var status = Status.loading
    /// `items` 每次改變就加一。
    private(set) var revision = 0

    /// 資料夾裡有變動時呼叫，不論清單有沒有在顯示。
    @ObservationIgnored var onFolderChange: () -> Void = {}
    /// 分頁有沒有在畫面上。沒有時只監看，不列清單。
    @ObservationIgnored var isListNeeded = false {
        didSet {
            guard isListNeeded, !oldValue else { return }
            // 上次沒有監看成功（資料夾不在），重新開始。
            if watcher == nil { restart() } else { refresh() }
        }
    }

    @ObservationIgnored private let settings: WorkspaceSettings
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var number = 0
    @ObservationIgnored private var isStale = true
    @ObservationIgnored private var listTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    init(_ settings: WorkspaceSettings) {
        self.settings = settings
        // 找不到資料夾時沒有東西可以監看：接上磁碟，或使用者切回 App 時再試一次。
        let retry: @Sendable (Notification) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.retry() } }
        observers = [
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main, using: retry),
            NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main, using: retry),
        ]
    }

    /// 工作空間換了，重新監看並列清單。
    func restart() {
        number += 1
        let number = number
        watcher?.stop()
        watcher = nil
        listTask?.cancel()
        listTask = nil
        items = []
        revision += 1
        status = .loading
        isStale = true
        guard let folder = settings.workspace else { return }
        Task {
            let started = try? await FolderWatcher.start(folder) { self.changed() }
            guard number == self.number else { return started?.stop() ?? () }
            watcher = started
            // 先監看再列，中間的變動才不會漏掉。
            isStale = true
            refresh()
        }
        refresh()
    }

    private func retry() {
        guard settings.workspace != nil, watcher == nil || status == .missing || status == .unreadable else { return }
        restart()
        onFolderChange()
    }

    private func changed() {
        isStale = true
        refresh()
        onFolderChange()
    }

    private func refresh() {
        guard isListNeeded, isStale, listTask == nil, let folder = settings.workspace else { return }
        isStale = false
        let number = number
        listTask = Task {
            var found: [WorkspaceItem] = [], result = Status.ready
            do {
                found = try await WorkspaceListing.items(in: folder, isImage: ImageFormat.canOpen)
            } catch {
                result = error as? FolderAccessError == .missing ? .missing : .unreadable
            }
            guard number == self.number else { return }
            listTask = nil
            if items != found {
                items = found
                revision += 1
            }
            if status != result { status = result }
            // 列的期間又有變動。
            refresh()
        }
    }
}

/// 資料夾分頁的內容。只在分頁出現時讀取。
@MainActor
@Observable
final class FolderPanelModel {
    private(set) var folder: URL?
    /// 第一個是目前的資料夾，最後一個是磁碟。
    private(set) var ancestors: [FolderEntry] = []
    private(set) var subfolders: [FolderEntry] = []
    private(set) var isUnreadable = false
    /// 目前的資料夾裡有變動，要重新讀取。
    private(set) var changeCount = 0

    var parent: FolderEntry? { ancestors.count > 1 ? ancestors[1] : nil }

    func noteChange() { changeCount += 1 }

    func load(_ target: URL?) async {
        guard let target else {
            (folder, ancestors, subfolders, isUnreadable) = (nil, [], [], false)
            return
        }
        let chain = await FolderBrowser.ancestors(of: target)
        var found: [FolderEntry] = [], failed = false
        do { found = try await FolderBrowser.subfolders(of: target) } catch { failed = true }
        guard !Task.isCancelled else { return }
        folder = target
        if ancestors != chain { ancestors = chain }
        if subfolders != found { subfolders = found }
        if isUnreadable != failed { isUnreadable = failed }
    }
}

/// 歷史分頁要顯示、但歷史本身沒有存的東西：檔案還在不在，以及取縮圖需要的屬性。
@MainActor
@Observable
final class HistoryDetails {
    private(set) var missing: Set<String> = []
    private(set) var files: [String: FileItem] = [:]

    func load(_ entries: [HistoryEntry]) async {
        let gone = await FileOperations.missing(among: entries.map(\.path))
        let found = await FolderListing.items(at: entries.filter { !$0.isFolder && !gone.contains($0.path) }.map(\.path))
        guard !Task.isCancelled else { return }
        if missing != gone { missing = gone }
        if files != found { files = found }
    }
}
