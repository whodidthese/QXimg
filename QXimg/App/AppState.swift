import Accessibility
import AppKit
import Observation
import UniformTypeIdentifiers

/// 畫布。由 `Views/ImageCanvasView.swift` 實作；`AppState` 直接呼叫它，換圖才不用等 SwiftUI 的下一輪更新。
@MainActor
protocol ImageCanvas: AnyObject {
    /// 顯示另一張圖。`pixelSize` 是原圖的尺寸，`image` 可能是縮小過的版本。
    /// `edit` 是編輯面板開著時的旋轉與裁切框。
    func show(_ image: CGImage, pixelSize: PixelSize, zoom: ZoomMode, edit: EditState?)
    /// 同一張圖換成另一個解析度，或動畫的下一格。位置與倍率不變。
    func replace(_ image: CGImage)
    func clear()
    /// 以畫布中央為中心改變倍率。
    func setZoom(_ zoom: ZoomMode)
    /// 同一張圖的旋轉或裁切框改變。`nil` 是沒有在編輯。
    func setEdit(_ edit: EditState?)
    /// 進行中的裁切拖曳結束或取消了。
    func stopCropDrag()
    /// 標記的工具、選取，或正在拖的那一個（`AppState.markupDrag`）改變了。
    func markupChanged()
    /// 顯示文字輸入框並取得焦點。`point` 是輸入游標要放的位置（圖片的像素），`nil` 是最後。
    func beginText(_ input: MarkupTextInput, at point: CGPoint?)
    /// 輸入框裡的字換成這個樣式。
    func setTextStyle(_ style: MarkupStyle)
    /// 關掉輸入框，回傳裡面的字。
    func endText() -> String?
}

/// 縮圖網格。由 `Views/GridView.swift` 實作。
@MainActor
protocol ImageGrid: AnyObject {
    /// 從 `index` 往某個方向走一格會到哪裡。一列有幾格只有畫面知道。
    func neighbor(of index: Int, _ direction: GridDirection) -> Int
    /// 捲到看得到這一格。
    func reveal(_ index: Int)
    var scrollOffset: Double { get }
}

/// App 的全部狀態與操作。畫面只讀這裡的值、呼叫這裡的方法。
///
/// 檔案操作在 `AppState+Files.swift`，工作空間與側邊面板在 `AppState+Workspace.swift`，網格在 `AppState+Grid.swift`，
/// 編輯與匯出在 `AppState+Edit.swift`，標記的操作在 `AppState+Markup.swift` 與 `AppState+MarkupText.swift`，
/// 離開前的詢問在 `AppState+Discard.swift`。
@MainActor
@Observable
final class AppState {
    static let shared = AppState()

    private enum Keys {
        static let filmstrip = "view.filmstrip"
        static let panel = "panel.visible"
        static let panelTab = "panel.tab"
        static let gridSize = "grid.size"
    }

    /// 畫面上的那張圖。切換時新圖還沒好，這裡仍是舊圖。
    struct Displayed {
        var item: FileItem
        var image: DecodedImage
        /// `image` 已經是能取得的最高解析度。
        var isFull: Bool
    }

    struct Failure {
        let item: FileItem
        let error: ImageDecodeError
    }

    /// 要不要顯示空狀態，以及哪一種。
    enum EmptyKind: Equatable {
        case nothingOpened
        /// 打開的資料夾沒有圖片，或圖片都不在了。
        case noImages(folder: String)
        /// 沒有權限讀取打開的資料夾。
        case unreadable(folder: String)
    }

    // MARK: 清單

    private(set) var items: [FileItem] = []
    private(set) var index: Int?
    private(set) var source: ListSource = .files
    /// `items` 每次改變就加一。畫面用它判斷要不要重新整理，不必比較整個清單。
    private(set) var listRevision = 0
    /// 正在處理開檔要求，清單還沒完成。
    private(set) var isOpening = false

    var current: FileItem? { index.map { items[$0] } }

    // MARK: 顯示

    private(set) var displayed: Displayed?
    private(set) var failure: Failure?
    /// 目前這張超過 300 毫秒還沒好。
    private(set) var isLoadingSlowly = false
    private(set) var zoom: ZoomMode = .fit
    /// 畫面上實際的倍率。
    private(set) var scale = 1.0
    private(set) var animation: AnimationPlayer?

    // MARK: 介面

    private(set) var isFilmstripEnabled: Bool
    private(set) var isInfoVisible = false
    private(set) var info: ImageInfo?
    var isFullScreen = false { didSet { applyAppearance() } }
    var toasts: [Toast] = []
    var renameDraft: RenameDraft?

    // MARK: 側邊面板與工作空間（`AppState+Workspace.swift`）

    private(set) var isPanelVisible: Bool
    private(set) var panelTab: PanelTab
    let settings = WorkspaceSettings(defaults: AppEnvironment.defaults)
    /// 要在啟動時建立，見 `LanguageSettings.atLaunch`。
    let language = LanguageSettings(defaults: AppEnvironment.defaults, domain: AppEnvironment.defaultsDomain)
    let history = HistoryStore(directory: AppEnvironment.supportDirectory)
    let workspace: WorkspaceModel
    let folderBrowser = FolderPanelModel()
    let historyDetails = HistoryDetails()
    /// 目前的圖（網格裡是選取的那一張）已經在工作空間裡。
    var isInWorkspace = false
    /// 正在把 App 裡的圖往外拖。這時候視窗自己不接受它，否則拖一下就會重新開檔。
    var isDraggingOut = false

    // MARK: 網格（`AppState+Grid.swift`）

    var isGridVisible = false
    var gridSelection = IndexSet()
    var gridSize: GridSize { didSet { AppEnvironment.defaults.set(gridSize.rawValue, forKey: Keys.gridSize) } }

    // MARK: 編輯與匯出（`AppState+Edit.swift`）

    var isEditPanelVisible = false
    /// 畫面上這張圖的旋轉、裁切框與標記。面板關著或沒有圖片時是 `nil`。
    var edit: EditState?
    let editSettings = EditSettings(defaults: AppEnvironment.defaults)
    var exportInput: ExportInput?
    /// 匯出超過 300 毫秒還沒好。
    var isExportingSlowly = false
    /// 執行期間記住的比例，換圖沿用。
    @ObservationIgnored var cropRatio = CropRatio.free
    /// 正在拖曳裁切框時，按下那一刻的狀態。
    @ObservationIgnored var cropDragStart: EditState?
    /// 復原紀錄裡屬於這張圖的編輯。UndoManager 不會留住對象。
    @ObservationIgnored var editSteps: [EditStep] = []
    /// 圖還沒出來就按了旋轉，顯示之後再轉。
    @ObservationIgnored var pendingTurns = 0
    @ObservationIgnored var exportInputTask: Task<Void, Never>?
    @ObservationIgnored var exportSlowTask: Task<Void, Never>?
    @ObservationIgnored var pendingExports = 0
    @ObservationIgnored var isPreparingSave = false
    /// 對話框不會留住它的 delegate。
    @ObservationIgnored let saveNaming = SavePanelNaming()
    @ObservationIgnored var cleanTask: Task<Void, Never>?

    // MARK: 標記（`AppState+Markup.swift`）

    var markupTool = MarkupToolChoice.select
    var markupSelection: MarkupSelection?
    let markupSettings = MarkupSettings(defaults: AppEnvironment.defaults)
    @ObservationIgnored var markupDrag: MarkupDrag?
    /// 正在輸入的文字。內容在畫布的輸入框裡。
    var markupInput: MarkupTextInput?

    // MARK: 離開前的詢問（`AppState+Discard.swift`）

    /// 每次從頭開始編輯就加一，晚到的匯出結果才不會算在別張圖上。
    @ObservationIgnored var editNumber = 0
    /// 這張圖上次成功匯出、另存或拷貝時的標記。
    @ObservationIgnored var savedMarkups: [Markup]?
    @ObservationIgnored var pendingLeave: PendingLeave?
    @ObservationIgnored var leaveObserver: (any NSObjectProtocol)?
    /// 按了幾次拷貝編輯後的圖片，只做最後一次。
    @ObservationIgnored var copyNumber = 0

    // MARK: 可替換的外部動作（自我測試不可以動到使用者的剪貼簿、焦點與對話框）

    @ObservationIgnored var pasteboard = NSPasteboard.general
    /// 選要打開的檔案。取消時回傳 `nil`。
    @ObservationIgnored var runOpenPanel: (NSOpenPanel) -> [URL]? = { $0.runModal() == .OK ? $0.urls : nil }
    @ObservationIgnored var bringToFront: (NSWindow?) -> Void = { window in
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
    @ObservationIgnored var showInFinder: ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) }
    /// 選工作空間的資料夾。取消時回傳 `nil`。
    @ObservationIgnored var chooseFolder: (NSOpenPanel) -> URL? = { $0.runModal() == .OK ? $0.url : nil }
    /// 顯示儲存對話框，選好之後呼叫。取消時是 `nil`。
    @ObservationIgnored var runSavePanel: (NSSavePanel, NSWindow?, @escaping @MainActor (URL?) -> Void) -> Void = { panel, window, done in
        guard let window else { return done(nil) }
        panel.beginSheetModal(for: window) { done($0 == .OK ? panel.url : nil) }
    }
    /// 在視窗上問要不要放棄標記。回答 `true` 是放棄。
    @ObservationIgnored var askToDiscard: (NSWindow, @escaping @MainActor (Bool) -> Void) -> Void = { DiscardAlert.ask(on: $0, $1) }
    /// 告訴系統可不可以結束 App。
    @ObservationIgnored var replyToQuit: (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }
    /// 清理暫存檔時的「現在」。檔案的狀態變更時間不能設成過去，所以測試改的是這裡。
    @ObservationIgnored var currentDate: () -> Date = { Date() }
    /// 開始把檔案往外拖。拖曳會接管使用者的滑鼠。
    @ObservationIgnored var startDrag: (NSView, [NSDraggingItem], NSEvent, any NSDraggingSource) -> Void = {
        $0.beginDraggingSession(with: $1, event: $2, source: $3)
    }
    /// 每丟一個檔案進垃圾桶就呼叫。自我測試用它記下要清掉的檔案。
    @ObservationIgnored var didTrash: (TrashedFile) -> Void = { _ in }

    /// 目前的主要視窗。App 在背景時系統一律回答沒有。
    @ObservationIgnored var keyWindow: () -> NSWindow? = { NSApp.keyWindow }
    /// 結束 App 再打開，帶著要回到的那張圖。
    @ObservationIgnored var relaunch: (String?) -> Void = { AppRestart.quit(reopening: $0) }

    /// 平常的外觀，`nil` 是跟著系統。除錯參數與自我測試用它指定淺色或深色。
    @ObservationIgnored var baseAppearance: NSAppearance? { didSet { applyAppearance() } }

    @ObservationIgnored let windowController = WindowController()
    /// 打開過設定視窗才有。
    @ObservationIgnored weak var settingsWindow: NSWindow?
    @ObservationIgnored let pipeline = ImagePipeline()
    @ObservationIgnored private(set) weak var canvas: (any ImageCanvas)?
    @ObservationIgnored weak var grid: (any ImageGrid)?
    /// ⇧ 選範圍的起點，以及鍵盤移動時的目前位置。
    @ObservationIgnored var gridAnchor: Int?
    @ObservationIgnored var gridLead: Int?
    /// 離開網格時的捲動位置。換了清單就清掉。
    @ObservationIgnored var gridOffset: Double?
    /// 進入網格時暫停的動畫，離開時要繼續播放。
    @ObservationIgnored var gridPausedAnimation = false
    /// 收到的開檔要求的編號。後來的要求會取代還沒處理完的。
    @ObservationIgnored private(set) var openNumber = 0
    /// 每打開一份新的清單就加一。同一份清單因為檔案變動而更新時不變。
    @ObservationIgnored private(set) var listNumber = 0
    /// 打開了但沒有權限讀取的資料夾。
    private var unreadableFolder: URL?
    /// 最近一次要求顯示的項目，不論結果出來了沒有。
    @ObservationIgnored private var requested: FileItem?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var slowTask: Task<Void, Never>?
    @ObservationIgnored private var fullTask: Task<Void, Never>?
    @ObservationIgnored private var infoTask: Task<Void, Never>?
    @ObservationIgnored private var toastTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var screenPixelLimit = ImagePipeline.Configuration().screenPixelSize

    @ObservationIgnored private var watcher: FolderWatcher?
    /// 清單的來源每換一次就加一，晚到的監看結果才不會用在別的資料夾上。
    @ObservationIgnored private var watchNumber = 0
    /// App 自己改動清單的次數。列資料夾的期間有改動時，那次的結果已經過時，要重列。
    @ObservationIgnored private var listChanges = 0
    @ObservationIgnored private var relistTask: Task<Void, Never>?
    @ObservationIgnored private var needsRelist = false

    // MARK: 檔案操作（`AppState+Files.swift`）

    @ObservationIgnored var fileChanges: [FileChange] = []
    /// 檔案操作與編輯的復原。每個操作自成一組：系統預設把同一輪事件裡的登記併成一組，
    /// 接連完成的兩個檔案工作會被一次 ⌘Z 一起復原。
    @ObservationIgnored let undoManager: UndoManager = {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }()
    @ObservationIgnored var fileTask: Task<Void, Never>?
    @ObservationIgnored var isChangingFile = false
    /// 正在等著複製進工作空間的路徑。按住 ⌘D 不放時，同一張不會排很多次。
    @ObservationIgnored var pendingCopies: Set<String> = []
    @ObservationIgnored var inWorkspaceTask: Task<Void, Never>?
    /// 查過的「在不在工作空間裡」。工作空間有變動就清掉。
    @ObservationIgnored var inWorkspaceCache: [FileItem: Bool] = [:]

    private init() {
        let defaults = AppEnvironment.defaults
        defaults.register(defaults: [Keys.filmstrip: true])
        isFilmstripEnabled = defaults.bool(forKey: Keys.filmstrip)
        isPanelVisible = defaults.bool(forKey: Keys.panel)
        panelTab = defaults.string(forKey: Keys.panelTab).flatMap(PanelTab.init) ?? .workspace
        gridSize = GridSize(rawValue: defaults.integer(forKey: Keys.gridSize)) ?? .medium
        workspace = WorkspaceModel(settings)
        workspace.onFolderChange = { [weak self] in self?.workspaceFolderChanged() }
        workspace.isListNeeded = isPanelVisible && panelTab == .workspace
        workspace.restart()
        cleanWorkspace()
    }

    // MARK: - 開啟

    /// 所有開檔方式（Finder、Dock、拖放、⌘O、⌘V、歷史、資料夾分頁）的唯一入口。可能在視窗出現之前就被呼叫。
    ///
    /// - Parameter isBrowsing: 從資料夾分頁點進一個資料夾。網格開著就留在網格；沒有權限讀取時也切過去並說明，
    ///   使用者才能從那裡往上離開。
    func open(urls: [URL], isBrowsing: Bool = false) {
        guard !urls.isEmpty else { return }
        confirmLeaving { self.startOpening(urls, isBrowsing: isBrowsing) }
    }

    private func startOpening(_ urls: [URL], isBrowsing: Bool) {
        if !isBrowsing { leaveGrid() }
        openNumber += 1
        let number = openNumber
        isOpening = true
        bringToFront(windowController.window)
        Task {
            let request = await OpenRequest.prepare(urls, isImage: ImageFormat.canOpen)
            guard number == openNumber else { return }
            // 只開一張時先顯示它，不等資料夾列完。
            if let first = request.immediate {
                stopWatching()
                watchNumber += 1
                listNumber += 1
                setList([first], index: 0, source: .files)
            }
            let changes = listChanges
            let result = await request.resolve()
            guard number == openNumber else { return }
            isOpening = false
            guard let list = result.list else {
                if isBrowsing, let folder = urls.first { await showUnreadable(folder, number) } else { reportRejected(result.rejected) }
                return
            }
            reportRejected(result.rejected)
            recordOpening(request, rejected: result.rejected)
            if case .folder(let folder, _) = list.source { settings.noteFolder(folder) }
            // 等待期間改過名或丟掉了第一張：清單已經過時，沿用目前這張，由下面開始監看時重新列出。
            let isStale = request.immediate != nil && changes != listChanges
            if request.immediate == nil { listNumber += 1 }
            setList(isStale ? items : list.items, index: isStale ? index : list.index, source: list.source)
            startWatching()
        }
    }

    /// 資料夾分頁裡點的資料夾讀不到。不在了就留在原地；沒有權限就切過去並說明。
    private func showUnreadable(_ folder: URL, _ number: Int) async {
        let isMissing = await !FileOperations.missing(among: [folder.path]).isEmpty
        guard number == openNumber else { return }
        guard !isMissing else { return showMissingItem() }
        listNumber += 1
        setList([], index: nil, source: .folder(folder, pinned: nil))
        unreadableFolder = folder
        stopWatching()
        watchNumber += 1
    }

    /// 直接換成一份已經列好的清單，例如工作空間分頁。
    func openList(_ newItems: [FileItem], index newIndex: Int, source newSource: ListSource) {
        openNumber += 1
        isOpening = false
        listNumber += 1
        setList(newItems, index: newIndex, source: newSource)
        startWatching()
    }

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Open Images or a Folder")
        panel.allowsMultipleSelection = true
        // 先設類型再允許選資料夾：設定 allowedContentTypes 時，系統會依類型把 canChooseDirectories 改掉。
        panel.allowedContentTypes = [.image, .folder]
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        if let urls = runOpenPanel(panel) { open(urls: urls) }
    }

    /// Finder 複製的檔案，或是檔案路徑文字。
    func openFromClipboard() {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        var urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        if urls.isEmpty { urls = pasteboard.string(forType: .string).map(AppState.fileURLs(fromText:)) ?? [] }
        guard !urls.isEmpty else {
            show([Toast(message: String(localized: "The clipboard has no images to open"), isError: true)])
            return
        }
        open(urls: urls)
    }

    /// 從文字裡找出路徑，一行一個。支援 `file://` 網址、`~`、引號與終端機的跳脫字元。不檢查檔案在不在。
    static func fileURLs(fromText text: String) -> [URL] {
        text.split(whereSeparator: \.isNewline).prefix(1000).compactMap { line -> URL? in
            var value = line.trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty, value.utf8.count < 2048 else { return nil }
            if value.count >= 2, let first = value.first, first == value.last, first == "\"" || first == "'" {
                value = String(value.dropFirst().dropLast())
            }
            if value.hasPrefix("file://") { return URL(string: value).flatMap { $0.isFileURL ? $0 : nil } }
            guard value.hasPrefix("/") || value.hasPrefix("~/") else { return nil }
            let unescaped = value.replacing(/\\(.)/) { $0.output.1 }
            return URL(fileURLWithPath: (unescaped as NSString).expandingTildeInPath)
        }
    }

    // MARK: - 清單與監看

    /// 換掉清單。要顯示的那張和畫面上（或正在載入）的相同時，畫面不動。
    func setList(_ newItems: [FileItem], index newIndex: Int?, source newSource: ListSource, keepsZoom: Bool = false) {
        remapGridSelection(from: items, to: newItems, current: newIndex, isSameSource: newSource.folder == source.folder)
        items = newItems
        index = newIndex
        source = newSource
        listRevision += 1
        unreadableFolder = nil
        defer { updateInWorkspace() }
        guard let current else { return showNothing() }
        watcher?.follow(current.path)
        if requested == current { focus() } else { showCurrent(keepsZoom: keepsZoom) }
    }

    /// App 自己改動清單之後呼叫，讓進行中的列資料夾作廢並重列。
    func noteListChange() {
        listChanges += 1
        relist()
    }

    /// 改名之後，把畫面上的圖改記成新的項目，才不會重新載入。
    func replaceItem(_ old: FileItem, with new: FileItem) {
        if requested == old, displayed?.item == old { requested = new }
        if displayed?.item == old { displayed?.item = new }
        if exportInput?.item == old {
            exportInput?.item = new
            exportInput?.source.fileName = new.name
        } else if displayed?.item == new {
            // 還在用舊的路徑讀，結果不能用了。
            loadExportInput()
        }
        if case .folder(let folder, pinned: old.name) = source { source = .folder(folder, pinned: new.name) }
        var list = items
        guard let position = list.firstIndex(of: old) else { return }
        let wasCurrent = position == index
        let shown = current
        list.remove(at: position)
        // 工作空間不是依檔名排序，改名後留在原來的位置。
        let target = if case .workspace = source { position } else { FolderListing.insertionIndex(of: new, in: list) }
        list.insert(new, at: target)
        setList(list, index: wasCurrent ? target : shown.flatMap(list.firstIndex(of:)), source: source)
        if isInfoVisible { loadInfo() }
    }

    private func startWatching() {
        stopWatching()
        watchNumber += 1
        let number = watchNumber
        guard let folder = source.folder else { return }
        Task {
            let started = try? await FolderWatcher.start(folder) { self.relist() }
            guard number == watchNumber else {
                started?.stop()
                return
            }
            watcher = started
            started?.follow(current?.path)
            // 列完資料夾到開始監看之間的變動，重列一次才不會漏掉。
            relist()
        }
    }

    private func stopWatching() {
        watcher?.stop()
        watcher = nil
        relistTask?.cancel()
        relistTask = nil
        needsRelist = false
    }

    private func relist() {
        guard watcher != nil, source.folder != nil else { return }
        let source = source
        guard relistTask == nil else {
            needsRelist = true
            return
        }
        let changes = listChanges
        relistTask = Task {
            // 讀不到（資料夾被刪掉、磁碟退出）就當成裡面沒有圖片了。
            let new = await AppState.list(source)
            guard !Task.isCancelled else { return }
            relistTask = nil
            folderBrowser.noteChange()
            if changes == listChanges { reconcile(new) } else { needsRelist = true }
            if needsRelist {
                needsRelist = false
                relist()
            }
        }
    }

    private static func list(_ source: ListSource) async -> [FileItem] {
        switch source {
        case .folder(let folder, let pinned):
            (try? await FolderListing.images(in: folder, pinned: pinned, isImage: ImageFormat.canOpen)) ?? []
        case .workspace(let folder):
            (try? await WorkspaceListing.items(in: folder, isImage: ImageFormat.canOpen))?.map(\.item) ?? []
        case .files: []
        }
    }

    private func reconcile(_ new: [FileItem]) {
        guard new != items else { return }
        let outcome = ListReconciler.reconcile(old: items, current: index, new: new)
        var isModified = false
        if case .modified = outcome { isModified = true }
        setList(new, index: outcome.index, source: source, keepsZoom: isModified)
    }

    // MARK: - 切換

    /// 到頭就停住，不循環。
    func step(_ offset: Int) {
        guard let index else { return }
        show(at: min(max(index + offset, 0), items.count - 1))
    }

    /// 有還沒輸出的標記時先問。
    func show(at target: Int) {
        guard items.indices.contains(target), target != index else { return }
        let item = items[target]
        confirmLeaving { [self] in
            // 問的期間清單可能變了。
            let isSame = items.indices.contains(target) && items[target].path == item.path
            if let target = isSame ? target : items.firstIndex(where: { $0.path == item.path }) { move(to: target) }
        }
    }

    /// 不詢問。
    func move(to target: Int) {
        guard target != index else { return }
        index = target
        watcher?.follow(items[target].path)
        showCurrent()
        updateInWorkspace()
    }

    private func focus() {
        pipeline.focus(on: index ?? -1, in: items.lazy.map(ImageRef.init))
    }

    /// 顯示目前這張。新圖好之前，畫面維持舊圖。
    private func showCurrent(keepsZoom: Bool = false) {
        guard let item = current else { return }
        requested = item
        pendingTurns = 0
        for task in [loadTask, slowTask, fullTask] { task?.cancel() }
        isLoadingSlowly = false
        focus()
        if isInfoVisible { loadInfo() }
        if let ready = pipeline.cachedImage(for: ImageRef(item), level: .screen) {
            present(ready, of: item, keepsZoom: keepsZoom)
            return
        }
        loadTask = Task {
            do {
                let image = try await pipeline.image(for: ImageRef(item), level: .screen)
                guard !Task.isCancelled, requested == item else { return }
                present(image, of: item, keepsZoom: keepsZoom)
            } catch let error as ImageDecodeError {
                guard !Task.isCancelled, requested == item else { return }
                presentFailure(Failure(item: item, error: error))
            } catch {}
        }
        slowTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { isLoadingSlowly = true }
        }
    }

    private func finishLoading() {
        slowTask?.cancel()
        fullTask?.cancel()
        isLoadingSlowly = false
        animation?.stop()
        animation = nil
    }

    private func present(_ image: DecodedImage, of item: FileItem, keepsZoom: Bool) {
        finishLoading()
        let isSameSize = displayed?.image.pixelSize == image.pixelSize
        // 同一個檔案的內容更新了而且尺寸相同：裁切框仍然對得上，留著。
        let keepsEdit = keepsZoom && isSameSize && displayed?.item.path == item.path && edit != nil && pendingTurns == 0
        displayed = Displayed(item: item, image: image, isFull: !image.wasDownscaled)
        failure = nil
        if image.isAnimated {
            animation = AnimationPlayer(path: item.path, firstFrame: image.image, maxPixelSize: screenPixelLimit) { [weak self] in
                self?.canvas?.replace($0)
                self?.loadExportInput()
            }
            if isGridVisible { pauseAnimationForGrid() }
            if isEditPanelVisible { animation?.pause() }
        }
        if keepsEdit {
            endTextInput()
            cancelEditDrag()
            loadExportInput()
        } else { startEditing() }
        canvas?.show(image.image, pixelSize: image.pixelSize, zoom: keepsZoom && isSameSize ? zoom : .fit, edit: edit)
    }

    private func presentFailure(_ failure: Failure) {
        finishLoading()
        self.failure = failure
        displayed = nil
        pendingTurns = 0
        startEditing()
        canvas?.clear()
    }

    private func showNothing() {
        for task in [loadTask, infoTask] { task?.cancel() }
        requested = nil
        focus()
        finishLoading()
        displayed = nil
        failure = nil
        info = nil
        isInfoVisible = false
        pendingTurns = 0
        startEditing()
        canvas?.clear()
    }

    /// 沒有圖片時要顯示的說明。正在開檔時是 `nil`，啟動時才不會先閃一下提示文字。
    var emptyKind: EmptyKind? {
        guard items.isEmpty, !isOpening else { return nil }
        if let folder = unreadableFolder { return .unreadable(folder: folder.lastPathComponent) }
        if let folder = source.folder { return .noImages(folder: folder.lastPathComponent) }
        return .nothingOpened
    }

    // MARK: - 縮放

    /// 畫布出現時呼叫。視窗建立之前就已經解好的圖在這裡補上。
    func attach(_ canvas: any ImageCanvas) {
        self.canvas = canvas
        guard let displayed else { return }
        canvas.show(animation?.image ?? displayed.image.image, pixelSize: displayed.image.pixelSize, zoom: zoom, edit: edit)
    }

    func setZoom(_ mode: ZoomMode) {
        guard displayed != nil else { return }
        canvas?.setZoom(mode)
    }

    func stepZoom(up: Bool) {
        guard let next = ZoomScale.step(from: scale, up: up) else { return }
        // 圖太長，「符合視窗」已經小於 5% 時，縮小不會反而變大。
        setZoom(.scale(next))
    }

    /// 畫布的倍率改變時由畫布呼叫，包括手勢與視窗大小改變。
    func canvasDidZoom(_ mode: ZoomMode, scale newScale: Double, needsFullResolution: Bool) {
        if zoom != mode { zoom = mode }
        if scale != newScale { scale = newScale }
        if needsFullResolution { loadFullResolution() }
    }

    private func loadFullResolution() {
        guard let shown = displayed, !shown.isFull, shown.item == requested else { return }
        displayed?.isFull = true
        if let animation {
            animation.maxPixelSize = ImageDecoder.maximumPixelSize
            animation.refresh()
            return
        }
        fullTask = Task {
            do {
                let image = try await pipeline.image(for: ImageRef(shown.item), level: .full)
                guard !Task.isCancelled, displayed?.item.path == shown.item.path else { return }
                displayed?.image = image
                canvas?.replace(image.image)
            } catch {
                // 解不出來就留著目前的影像，之後再放大時再試一次。
                if !Task.isCancelled, displayed?.item.path == shown.item.path { displayed?.isFull = false }
            }
        }
    }

    /// 視窗所在螢幕改變時由畫布呼叫。
    func setScreenPixelLimit(_ pixels: Int) {
        guard pixels != screenPixelLimit else { return }
        screenPixelLimit = pixels
        pipeline.setScreenPixelLimit(pixels)
        guard let shown = displayed, shown.image.wasDownscaled, !shown.isFull, animation == nil else { return }
        loadTask = Task {
            guard let image = try? await pipeline.image(for: ImageRef(shown.item), level: .screen),
                  !Task.isCancelled, requested == shown.item, displayed?.isFull == false else { return }
            displayed?.image = image
            canvas?.replace(image.image)
        }
    }

    // MARK: - 縮圖列與資訊

    /// 只有一張時自動隱藏。清單還沒列完時先留著位置，畫布才不會先大後小。
    var isFilmstripVisible: Bool { isFilmstripEnabled && (items.count > 1 || (isOpening && !items.isEmpty)) }

    func setFilmstripEnabled(_ enabled: Bool) {
        isFilmstripEnabled = enabled
        AppEnvironment.defaults.set(enabled, forKey: Keys.filmstrip)
    }

    func cachedThumbnail(for item: FileItem, level: ImageLevel = .thumbnail) -> DecodedImage? {
        pipeline.cachedImage(for: ImageRef(item), level: level)
    }

    /// 解不出來時丟出錯誤；捲出畫面時由呼叫端取消。
    func thumbnail(for item: FileItem, level: ImageLevel = .thumbnail) async throws -> DecodedImage {
        try await pipeline.image(for: ImageRef(item), level: level)
    }

    /// 打開並切到某個分頁，或關閉（`nil`）。
    func setPanel(_ tab: PanelTab?) {
        if let tab, tab != panelTab {
            panelTab = tab
            AppEnvironment.defaults.set(tab.rawValue, forKey: Keys.panelTab)
        }
        let isVisible = tab != nil
        if isVisible != isPanelVisible {
            isPanelVisible = isVisible
            AppEnvironment.defaults.set(isVisible, forKey: Keys.panel)
            // 同一輪就改視窗大小，畫布才不會先被壓縮再還原。
            windowController.panelChanged()
        }
        workspace.isListNeeded = isPanelVisible && panelTab == .workspace
    }

    func setInfoVisible(_ visible: Bool) {
        guard visible != isInfoVisible, !visible || current != nil else { return }
        isInfoVisible = visible
        if visible { loadInfo() }
    }

    private func loadInfo() {
        infoTask?.cancel()
        guard let item = current else { return }
        infoTask = Task {
            let loaded = try? await ImageInfo.load(path: item.path)
            // 換圖時留著上一張的內容直到新的讀完，視窗才不會縮放閃動。
            if !Task.isCancelled { info = loaded }
        }
    }

    // MARK: - 訊息

    /// 顯示訊息，取代目前的。每一則約 4 秒後消失。
    func show(_ new: [Toast]) {
        toastTasks.values.forEach { $0.cancel() }
        toastTasks = [:]
        toasts = new
        for toast in new {
            AccessibilityNotification.Announcement(toast.message).post()
            toastTasks[toast.id] = Task {
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { dismiss(toast) }
            }
        }
    }

    func dismiss(_ toast: Toast) {
        toastTasks.removeValue(forKey: toast.id)?.cancel()
        toasts.removeAll { $0.id == toast.id }
    }

    private func reportRejected(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        // 一次拖進很多不能開的檔案時不洗版：最多三則，其餘合併成一個數字。
        let listed = urls.count > 3 ? urls.prefix(2) : urls[...]
        var messages = listed.map { url in
            let name = url.lastPathComponent
            return String(localized: "Couldn’t open: \(name)")
        }
        if urls.count > listed.count {
            messages.append(String(localized: "Couldn’t open \(urls.count - listed.count) other items"))
        }
        show(messages.map { Toast(message: $0, isError: true) })
    }
}

/// 畫布底部的短暫訊息。
struct Toast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    var isError = false
    /// 附「還原」按鈕，按了等於 ⌘Z。
    var offersUndo = false
}

extension ImageRef {
    init(_ item: FileItem) {
        self.init(path: item.path, fileSize: item.fileSize, modificationDate: item.modificationDate)
    }
}
