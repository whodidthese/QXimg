import AppKit

/// 一步可以復原的編輯：拖曳裁切框、換比例、重設、旋轉，或標記的一次變動。
///
/// 每一步是 `AppState.undoManager` 裡一個獨立的對象，換圖時才能只移除它們，檔案操作的紀錄與先後不變。
@MainActor
final class EditStep {
    let before: EditState
    let after: EditState

    init(before: EditState, after: EditState) { (self.before, self.after) = (before, after) }
}

/// 算出「輸出結果」需要的原檔資訊，以及它屬於哪一張圖的哪一格。
struct ExportInput {
    var item: FileItem
    /// 不是動畫時是 `nil`。
    let frame: Int?
    var source: ExportSource
}

/// 使用者按下匯出那一刻的內容。之後換圖、調整或改設定都不影響它。
private struct ExportRequest {
    let item: FileItem
    let frame: Int?
    let settings: ExportSettings
    /// 面板關著時是 `nil`。
    let edit: EditState?
    /// 面板開著，但這張圖還沒顯示出來：等知道尺寸之後，依這個比例放框。
    let ratio: CropRatio?
    let source: ExportSource?
    /// 按下時的 `editNumber`。
    let number: Int

    func plan(_ source: ExportSource) -> ExportPlan {
        ExportPlan(source: source, edit: edit ?? ratio.map { EditState(imageSize: source.pixelSize, ratio: $0) }, settings: settings)
    }

    func loadPlan() async throws -> ExportPlan {
        if let source { return plan(source) }
        return plan(try await ExportSource.load(path: item.path, frame: frame))
    }
}

private extension EditState {
    /// 順時針轉幾個 90 度，負的是逆時針。
    func rotated(by turns: Int) -> EditState {
        (0..<abs(turns)).reduce(self) { state, _ in turns > 0 ? state.rotatedRight() : state.rotatedLeft() }
    }
}

extension AppState {
    // MARK: - 編輯面板

    /// 關掉會丟掉標記，還沒輸出過時先問。
    func setEditPanel(_ visible: Bool) {
        guard visible != isEditPanelVisible else { return }
        confirmLeaving(if: !visible) { self.switchEditPanel(visible) }
    }

    /// 不詢問。
    func switchEditPanel(_ visible: Bool) {
        guard visible != isEditPanelVisible else { return }
        if visible { leaveGrid() }
        isEditPanelVisible = visible
        markupTool = .select
        if visible { animation?.pause() }
        startEditing()
        canvas?.setEdit(edit)
        // 同一輪就改視窗大小，畫布才不會先被壓縮再還原。
        windowController.panelChanged()
    }

    /// 換了一張圖、開關面板，或沒有圖片可以顯示：丟掉之前的編輯，從頭開始。呼叫的人負責通知畫布。
    func startEditing() {
        discardTextInput()
        editNumber += 1
        savedMarkups = nil
        cropDragStart = nil
        markupDrag = nil
        for step in editSteps { undoManager.removeAllActions(withTarget: step) }
        editSteps = []
        let turns = pendingTurns
        pendingTurns = 0
        guard isEditPanelVisible, let displayed else {
            edit = nil
            syncMarkupSelection()
            exportInput = nil
            return
        }
        let new = EditState(imageSize: displayed.image.pixelSize, ratio: cropRatio)
        edit = new
        syncMarkupSelection()
        if exportInput?.item != displayed.item { exportInput = nil }
        loadExportInput()
        // 圖還沒出來時按的旋轉。正在切換而畫面仍是舊圖時，留給新的那一張。
        guard turns != 0 else { return }
        guard displayed.item == current else { return pendingTurns = turns }
        let turned = new.rotated(by: turns)
        edit = turned
        cropRatio = turned.ratio
        record(from: new, to: turned)
    }

    /// 目前這張已經在畫面上，可以調整。
    var editable: EditState? { displayed?.item == current ? edit : nil }

    private func apply(_ new: EditState) {
        edit = new
        syncMarkupSelection()
        // 旋轉會把 4:3 換成 3:4，記住的比例跟著走。
        cropRatio = new.ratio
        canvas?.setEdit(new)
    }

    /// 換成新的內容並記一步復原。沒有改變就不記。
    func change(to new: EditState, from old: EditState) {
        if edit != new { apply(new) }
        record(from: old, to: new)
    }

    private func record(from old: EditState, to new: EditState) {
        guard new != old else { return }
        let step = EditStep(before: old, after: new)
        editSteps.append(step)
        // 有新的變動之後，舊訊息上的「還原」指的就不是那一個了。
        toasts.removeAll(where: \.offersUndo)
        undoManager.beginUndoGrouping()
        registerUndo(step)
        undoManager.endUndoGrouping()
    }

    private func registerUndo(_ step: EditStep) {
        undoManager.registerUndo(withTarget: step) { step in
            let app = AppState.shared
            app.registerRedo(step)
            app.toasts.removeAll(where: \.offersUndo)
            app.apply(step.before)
        }
    }

    private func registerRedo(_ step: EditStep) {
        undoManager.registerUndo(withTarget: step) { step in
            let app = AppState.shared
            app.registerUndo(step)
            app.toasts.removeAll(where: \.offersUndo)
            app.apply(step.after)
        }
    }

    // MARK: 調整

    /// 正在拖裁切框或標記。這時候其他的調整都不作用。
    var isDraggingEdit: Bool { cropDragStart != nil || markupDrag != nil }

    /// 取消進行中的拖曳，回到按下之前。
    func cancelEditDrag() {
        cancelCropDrag()
        cancelMarkupDrag()
    }

    /// `turns` 是順時針轉幾個 90 度。面板沒開時先打開。
    func rotate(_ turns: Int) {
        guard current != nil, failure == nil, !isDraggingEdit else { return }
        setEditPanel(true)
        endTextInput()
        guard let edit = editable else {
            pendingTurns += turns
            return
        }
        change(to: edit.rotated(by: turns), from: edit)
    }

    func setCropRatio(_ ratio: CropRatio) {
        endTextInput()
        guard let edit = editable, !isDraggingEdit else { return }
        change(to: edit.with(ratio: ratio), from: edit)
    }

    func resetCrop() {
        endTextInput()
        guard let edit = editable, !isDraggingEdit else { return }
        change(to: edit.reset(), from: edit)
    }

    /// 開始拖曳裁切框。回傳 `false` 時不能拖。
    func beginCropDrag() -> Bool {
        guard let edit = editable else { return false }
        cropDragStart = edit
        return true
    }

    /// 位移是從按下到現在的總和，單位是圖片的像素。
    func dragCrop(_ drag: CropDrag, by translation: CGSize) {
        guard let start = cropDragStart else { return }
        let new = start.dragging(drag, by: translation)
        if new != edit { apply(new) }
    }

    /// 放開滑鼠：整次拖曳算一步。
    func endCropDrag() {
        guard let start = cropDragStart, let edit else { return }
        cropDragStart = nil
        canvas?.stopCropDrag()
        change(to: edit, from: start)
    }

    func cancelCropDrag() {
        guard let start = cropDragStart else { return }
        cropDragStart = nil
        canvas?.stopCropDrag()
        apply(start)
    }

    // MARK: - 輸出的預告

    /// 面板開著時，在背景讀出原檔的格式與透明度。
    func loadExportInput() {
        guard isEditPanelVisible, let item = displayed?.item, animation?.isPlaying != true else { return }
        let frame = animation?.frame
        exportInputTask?.cancel()
        exportInputTask = Task {
            guard let source = try? await ExportSource.load(path: item.path, frame: frame),
                  !Task.isCancelled, isEditPanelVisible, displayed?.item == item else { return }
            exportInput = ExportInput(item: item, frame: frame, source: source)
        }
    }

    /// 面板上顯示的輸出結果。原檔的資訊還沒讀好時是 `nil`。
    var exportPreview: ExportPlan? {
        guard let edit, let exportInput, exportInput.item == displayed?.item else { return nil }
        return ExportPlan(source: exportInput.source, edit: edit, settings: editSettings.exportSettings)
    }

    // MARK: - 匯出與另存

    private func makeExportRequest() -> ExportRequest? {
        guard let item = current, !isGridVisible else { return nil }
        endTextInput()
        // 數值欄位裡還沒按 Return 的內容也算數。
        if let window = windowController.window, window.firstResponder is NSText { window.makeFirstResponder(nil) }
        // 正在切換時，畫面上還是上一張。
        let isShown = displayed?.item == item
        let frame = isShown ? animation?.frame : nil
        let known = exportInput.flatMap { $0.item == item && $0.frame == frame ? $0.source : nil }
        return ExportRequest(item: item, frame: frame, settings: editSettings.exportSettings, edit: isShown ? edit : nil,
                             ratio: isEditPanelVisible ? cropRatio : nil, source: known, number: editNumber)
    }

    /// 有工作空間就存在那裡，否則存在原圖旁。
    private func exportFolder(for item: FileItem) -> URL {
        settings.workspace ?? item.url.deletingLastPathComponent()
    }

    func exportCurrent() {
        guard let request = makeExportRequest() else { return }
        export(request, named: nil, to: exportFolder(for: request.item))
    }

    /// 先在背景讀出原檔的資訊，才知道預設的檔名。對話框是視窗上的 sheet，開著時其他工作照常進行。
    func saveCurrentAs() {
        guard !isPreparingSave, let request = makeExportRequest() else { return }
        isPreparingSave = true
        Task {
            defer { isPreparingSave = false }
            do {
                let plan = try await request.loadPlan()
                var folder = exportFolder(for: request.item)
                if let last = editSettings.saveFolder, await FileOperations.missing(among: [last.path]).isEmpty { folder = last }
                // 等待的期間又打開了別的對話框。
                guard windowController.window?.attachedSheet == nil, NSApp.modalWindow == nil else { return }
                let panel = NSSavePanel()
                panel.nameFieldStringValue = plan.fileName
                panel.directoryURL = folder
                panel.canCreateDirectories = true
                panel.isExtensionHidden = false
                panel.canSelectHiddenExtension = false
                panel.showsTagField = false
                saveNaming.format = plan.format
                panel.delegate = saveNaming
                runSavePanel(panel, windowController.window) { [self] url in
                    guard let url else { return }
                    let folder = url.deletingLastPathComponent()
                    editSettings.saveFolder = folder
                    export(request, named: url.lastPathComponent, to: folder)
                }
            } catch {
                reportExport(error, name: request.item.name)
            }
        }
    }

    /// 排進檔案工作的佇列，一次只做一張：一張很大的圖要用好幾 GB 記憶體。
    ///
    /// - Parameter name: 使用者在對話框裡填的名稱。`nil` 是用原檔名。
    private func export(_ request: ExportRequest, named name: String?, to folder: URL) {
        // App 在背景久了會被系統放慢好幾倍。排隊的時間也算。
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Exporting an image")
        pendingExports += 1
        if exportSlowTask == nil {
            exportSlowTask = Task {
                try? await Task.sleep(for: .milliseconds(300))
                if !Task.isCancelled { isExportingSlowly = true }
            }
        }
        enqueue { [self] in
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                pendingExports -= 1
                if pendingExports == 0 {
                    exportSlowTask?.cancel()
                    exportSlowTask = nil
                    isExportingSlowly = false
                }
            }
            do {
                let plan = try await request.loadPlan()
                let path = request.item.path, frame = request.frame
                let result = try await NewFile.create(named: name.map(plan.format.fileName(from:)) ?? plan.fileName, in: folder) {
                    try await ImageExporter.write(plan, from: path, frame: frame, to: $0)
                }
                register(FileChange(.export(result, trashed: nil)))
                noteSaved(request.edit?.markups, number: request.number)
                show([Toast(message: String(localized: "Exported: \(result.lastPathComponent)"), offersUndo: true)])
            } catch {
                reportExport(error, name: request.item.name)
            }
        }
    }

    private func reportExport(_ error: any Error, name: String, message: String? = nil) {
        let message = message ?? String(localized: "Couldn’t export “\(name)”.")
        let reason = switch error {
        case let error as ExportError: error.message
        case FileOperationError.sourceChanged: String(localized: "The image was changed after it was opened.")
        case is CancellationError: String(localized: "The export was canceled.")
        default: (error as? FileOperationError ?? .system(EIO)).message(name: name)
        }
        show([Toast(message: message.followed(by: reason), isError: true)])
    }

    // MARK: - 拷貝編輯後的圖片

    /// ⌘C 要拷貝的是編輯後的結果，不是原檔。
    var copiesEdited: Bool { !isGridVisible && editable?.hasEdits == true }

    /// 剪貼簿只放 PNG，內容和匯出成 PNG 相同。編碼好之前剪貼簿不動。
    ///
    /// 和匯出排在同一個佇列：一次只處理一張大圖，結束 App 時也會等它。換圖不影響它，要拷貝的內容在按下時就決定了。
    func copyEditedImage() {
        guard let request = makeExportRequest() else { return }
        copyNumber += 1
        let number = copyNumber, board = pasteboard, count = board.changeCount
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Copying an image")
        /// 等待期間又按了一次，或使用者拷貝了別的東西，就不可以蓋掉。
        func isLatest() -> Bool { number == copyNumber && board.changeCount == count }
        enqueue { [self] in
            defer { ProcessInfo.processInfo.endActivity(activity) }
            guard isLatest() else { return }
            do {
                let data = try await ImageExporter.pngData(try await request.loadPlan(), from: request.item.path, frame: request.frame)
                guard isLatest() else { return }
                board.clearContents()
                board.setData(data, forType: .png)
                noteSaved(request.edit?.markups, number: request.number)
                show([Toast(message: String(localized: "Copied the edited image"))])
            } catch {
                reportExport(error, name: request.item.name, message: String(localized: "Couldn’t copy the edited image."))
            }
        }
    }
}

/// 按下儲存時，先把名稱換成實際會用的：副檔名改成格式的，已經有人用的加上編號。
///
/// 系統在這之後才檢查有沒有同名檔，所以不會問要不要取代。就算問了，`NewFile` 也不會覆寫。
@MainActor
final class SavePanelNaming: NSObject, NSOpenSavePanelDelegate {
    var format = OutputFormat.jpeg

    func panel(_ sender: Any, userEnteredFilename filename: String, confirmed okFlag: Bool) -> String? {
        guard okFlag, let folder = (sender as? NSSavePanel)?.directoryURL else { return filename }
        let name = FileNaming.split(format.fileName(from: filename))
        return FileNaming.uniqueURL(in: folder, baseName: name.baseName, fileExtension: name.fileExtension).lastPathComponent
    }
}

extension ExportError {
    var message: String {
        switch self {
        case .sourceMissing: ImageDecodeError.fileNotFound.message
        case .sourceNotReadable: ImageDecodeError.notReadable.message
        case .cannotDecode: ImageDecodeError.corrupted.message
        case .tooManyPixels: String(localized: "The image has more than \(ExportPlan.maximumPixels / 1_000_000) million pixels.")
        case .tooLargeForFormat(let format, let side):
            String(localized: "\(format.name) can’t be larger than \(side) pixels on a side.")
        case .encodingFailed: String(localized: "The image couldn’t be converted.")
        }
    }
}

extension OutputFormat {
    /// 格式的名稱，不翻譯。
    var name: String { rawValue.uppercased() }
}

extension AppState {
    // MARK: - 暫存檔的清理

    /// 工作空間被打開時呼叫：之前沒寫完就中斷的暫存檔丟進垃圾桶。不顯示訊息，也不進復原紀錄。
    func cleanWorkspace() {
        guard let folder = settings.workspace else { return }
        let now = currentDate()
        cleanTask = Task(priority: .utility) {
            for file in await TemporaryFile.clean(in: folder, now: now) { didTrash(file) }
        }
    }
}
