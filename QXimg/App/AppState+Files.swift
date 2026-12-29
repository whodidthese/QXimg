import AppKit
import ImageIO
import UniformTypeIdentifiers

/// 改名輸入框的內容。
struct RenameDraft: Identifiable, Equatable {
    let item: FileItem
    var name: String
    /// 送出後失敗的原因。改動文字就清掉。
    var failure: FileOperationError?

    var id: String { item.path }
    /// 不必讀磁碟就知道的問題。沒有改動不算問題，按下按鈕等於取消。
    var problem: FileNameProblem? {
        let problem = FileOperations.problem(withName: name, renaming: item.url)
        return problem == .unchanged ? nil : problem
    }
    var message: String? {
        if let failure { return failure.message(name: name) }
        return problem?.message
    }
}

/// 一次可以復原的檔案變動。
///
/// 復原與重做都在背景執行，結果晚一點才知道，所以用 `isApplied` 記住實際的狀態：
/// 復原失敗之後，重做不可以去動到原位置上別的檔案。
///
/// 一批檔案是一次變動。復原只成功一部分時，內容換成成功的那些，重做就只做它們。
@MainActor
final class FileChange {
    struct Trashed {
        let item: FileItem
        let file: TrashedFile
    }

    struct Transfer {
        /// 重做之後會換成新的憑據。
        var receipts: [TransferReceipt]
        /// 搬移的原檔，還原後要放回清單。鍵是路徑。
        let originals: [String: FileItem]
    }

    enum Kind {
        case rename(from: FileItem, to: FileItem)
        case trash([Trashed])
        case transfer(Transfer)
        /// 匯出的新檔。還原之後是它在垃圾桶裡的位置。
        case export(URL, trashed: TrashedFile?)
    }

    var kind: Kind
    var isApplied = true
    /// 從哪一份清單裡拿掉了哪些路徑，還原時只放回同一份清單。
    var listNumber = 0
    var unlisted: Set<String> = []

    init(_ kind: Kind) { self.kind = kind }
}

extension AppState {

    // MARK: 改名

    /// 網格裡只在選取一張時執行。
    func beginRename() {
        let targets = selectedItems
        guard targets.count == 1, !isChangingFile else { return }
        renameDraft = RenameDraft(item: targets[0], name: targets[0].name)
    }

    /// 改名輸入框按下「重新命名」。失敗時輸入框留著並顯示原因。
    func submitRename() {
        guard let draft = renameDraft, draft.problem == nil, !isChangingFile else { return }
        guard draft.name != draft.item.name else {
            renameDraft = nil
            return
        }
        isChangingFile = true
        enqueue { [self] in
            defer { isChangingFile = false }
            do {
                let renamed = try await FileOperations.rename(draft.item.url, to: draft.name)
                renameDraft = nil
                let new = draft.item.moved(to: renamed.renamed)
                replace(draft.item, with: new)
                register(FileChange(.rename(from: draft.item, to: new)))
            } catch {
                if renameDraft?.id == draft.id { renameDraft?.failure = error as? FileOperationError ?? .system(EIO) }
            }
        }
    }

    /// 清單裡的一項換成改名後的，網格的選取跟著它。
    private func replace(_ old: FileItem, with new: FileItem) {
        let wasSelected = isGridVisible && gridSelection.contains { items.indices.contains($0) && items[$0].path == old.path }
        replaceItem(old, with: new)
        if wasSelected, let position = items.firstIndex(where: { $0.path == new.path }) {
            setGridSelection(gridSelection.union([position]), anchor: position, lead: position)
        }
        noteListChange()
    }

    // MARK: 垃圾桶

    /// 不詢問。丟掉之後顯示下一張，沒有就上一張。
    func moveToTrash() { moveToTrash(selectedItems) }

    func moveToTrash(_ targets: [FileItem]) {
        // 上一個還沒做完就再按一次時不理會，才不會丟到還沒看到的圖。
        guard !targets.isEmpty, !isChangingFile else { return }
        confirmLeaving(if: includesCurrent(targets)) { self.trashAndReport(targets) }
    }

    /// 這批檔案裡有畫面上這一張，移走之後會換圖。
    func includesCurrent(_ targets: [FileItem]) -> Bool { targets.contains { $0.path == current?.path } }

    private func trashAndReport(_ targets: [FileItem]) {
        guard !isChangingFile else { return }
        isChangingFile = true
        enqueue { [self] in
            defer { isChangingFile = false }
            let (trashed, failures) = await trash(targets)
            if !trashed.isEmpty {
                let change = FileChange(.trash(trashed))
                removeFromList(trashed.map(\.item), for: change)
                register(change)
            }
            if targets.count == 1, let failure = failures.first {
                return report(failure.error, name: failure.name, String(localized: "Couldn’t move “\(failure.name)” to the Trash."))
            }
            let message = targets.count == 1 ? String(localized: "Moved “\(targets[0].name)” to the Trash")
                : Self.summary([(trashed.count, String(localized: "Moved \(trashed.count) images to the Trash")),
                                (failures.count, String(localized: "\(failures.count) failed"))])
            show([Toast(message: message, isError: !failures.isEmpty, offersUndo: !trashed.isEmpty)])
        }
    }

    /// 依序丟掉，一個失敗不影響其他的。
    private func trash(_ targets: [FileItem]) async -> ([FileChange.Trashed], [(name: String, error: any Error)]) {
        var trashed: [FileChange.Trashed] = [], failures: [(name: String, error: any Error)] = []
        for item in targets {
            do {
                let file = try await FileOperations.trash(item.url)
                didTrash(file)
                trashed.append(.init(item: item, file: file))
            } catch {
                failures.append((item.name, error))
            }
        }
        return (trashed, failures)
    }

    /// 只列出不是 0 的部分，例如「已加入 3 張 · 2 張失敗」。
    static func summary(_ parts: [(Int, String)]) -> String {
        parts.filter { $0.0 > 0 }.map(\.1).joined(separator: " · ")
    }

    // MARK: 清單跟著檔案變動

    /// 從清單拿掉，並在 `change` 記下拿掉了哪些。目前這張不在了就顯示下一張，沒有就上一張。
    func removeFromList(_ removed: [FileItem], for change: FileChange) {
        let paths = Set(removed.map(\.path))
        let positions = items.indices.filter { paths.contains(items[$0].path) }
        change.listNumber = listNumber
        change.unlisted = Set(positions.map { items[$0].path })
        guard let first = positions.first else { return }
        let wasSelected = isGridVisible && !gridSelection.isDisjoint(with: IndexSet(positions))
        let list = items.filter { !paths.contains($0.path) }
        // 拿掉目前這張之後，同一個位置就是下一張還在的。
        let target = index.map { index in min(index - positions.count { $0 < index }, list.count - 1) }
        setList(list, index: list.isEmpty ? nil : target, source: source)
        if wasSelected, gridSelection.isEmpty, !list.isEmpty {
            let next = min(first, list.count - 1)
            setGridSelection([next], anchor: next, lead: next)
        }
        noteListChange()
    }

    /// 放回清單並顯示它。使用者已經打開別的地方時，清單不動；畫面上的圖有還沒輸出的標記時，只放回去、不換圖。
    private func returnToList(_ returned: [FileItem], from change: FileChange) async {
        while true {
            let folder = source.folder.map(FolderListing.path(of:))
            let isSameList = listNumber == change.listNumber
            let present = Set(items.map(\.path))
            let missing = returned.filter { item in
                !present.contains(item.path) && (isSameList && change.unlisted.contains(item.path)
                    || folder == (item.path as NSString).deletingLastPathComponent)
            }
            guard let first = missing.first else { return }
            var list = items
            if case .workspace = source {
                // 剛放回來的就是最近加入的。
                list = missing + list
            } else if missing.count <= 8 {
                for item in missing { list.insert(item, at: FolderListing.insertionIndex(of: item, in: list)) }
            } else {
                let revision = listRevision
                list = await FolderListing.merged(list, adding: missing)
                // 排序的期間清單又變了，用新的清單再做一次。
                guard revision == listRevision else { continue }
            }
            let paths = Set(missing.map(\.path))
            if isGridVisible {
                let shown = current
                setList(list, index: shown.flatMap { shown in list.firstIndex { $0.path == shown.path } } ?? 0, source: source)
                let selection = IndexSet(list.indices.filter { paths.contains(list[$0].path) })
                setGridSelection(selection, anchor: selection.first, lead: selection.first)
                if let position = selection.first { grid?.reveal(position) }
            } else {
                let staying = hasUnsavedMarkups || markupInput != nil ? current : nil
                setList(list, index: list.firstIndex { $0.path == (staying ?? first).path }, source: source)
            }
            return noteListChange()
        }
    }

    // MARK: 復原與重做（編輯的步驟在 `AppState+Edit.swift` 登記）

    /// 檔案操作與編輯在同一個順序裡。拖曳裁切框或標記的途中，兩者都只是取消這一次拖曳。
    func undoChange() {
        endTextInput()
        if isDraggingEdit { cancelEditDrag() } else { undoManager.undo() }
    }
    func redoChange() {
        endTextInput()
        if isDraggingEdit { cancelEditDrag() } else { undoManager.redo() }
    }

    func register(_ change: FileChange) {
        // UndoManager 不會留住對象。
        fileChanges.append(change)
        // 有新的變動之後，舊訊息上的「還原」指的就不是那一個了。
        toasts.removeAll(where: \.offersUndo)
        undoManager.beginUndoGrouping()
        registerUndo(change)
        undoManager.endUndoGrouping()
    }

    private func registerUndo(_ change: FileChange) {
        undoManager.registerUndo(withTarget: change) { change in
            // 重做要在這裡同步登記，UndoManager 才知道它是這次復原的反向動作。
            AppState.shared.registerRedo(change)
            AppState.shared.enqueue { await AppState.shared.revert(change) }
        }
    }

    private func registerRedo(_ change: FileChange) {
        undoManager.registerUndo(withTarget: change) { change in
            AppState.shared.registerUndo(change)
            AppState.shared.enqueue { await AppState.shared.reapply(change) }
        }
    }

    private func revert(_ change: FileChange) async {
        guard change.isApplied else { return }
        toasts.removeAll(where: \.offersUndo)
        switch change.kind {
        case .rename(let from, let to):
            do {
                try await FileOperations.undo(RenamedFile(original: from.url, renamed: to.url))
                replace(to, with: from)
                change.isApplied = false
            } catch {
                forget(change)
                report(error, name: from.name, String(localized: "Couldn’t rename “\(to.name)” back."))
            }
        case .trash(let trashed):
            var restored: [FileChange.Trashed] = [], failures: [(name: String, error: any Error)] = []
            for entry in trashed {
                do {
                    try await FileOperations.restore(entry.file)
                    restored.append(entry)
                } catch {
                    failures.append((entry.item.name, error))
                }
            }
            if restored.isEmpty { forget(change) } else {
                change.kind = .trash(restored)
                change.isApplied = false
                await returnToList(restored.map(\.item), from: change)
            }
            if let failure = failures.first {
                report(failure.error, name: failure.name, trashed.count == 1
                    ? String(localized: "Couldn’t put back “\(failure.name)”. It’s still in the Trash.")
                    : Self.summary([(restored.count, String(localized: "Put back \(restored.count) images")),
                                    (failures.count, String(localized: "\(failures.count) still in the Trash"))]) + "\n" + failure.name + ":")
            }
        case .transfer(let transfer):
            await revert(change, transfer)
        case .export(let url, _):
            do {
                let trashed = try await FileOperations.trash(url)
                didTrash(trashed)
                change.kind = .export(url, trashed: trashed)
                change.isApplied = false
                // 匯出的檔案不在了，標記就不算輸出過。
                savedMarkups = nil
                removeFromList(items.filter { $0.path == url.path }, for: change)
            } catch {
                forget(change)
                report(error, name: url.lastPathComponent, String(localized: "Couldn’t move “\(url.lastPathComponent)” to the Trash."))
            }
        }
    }

    private func reapply(_ change: FileChange) async {
        guard !change.isApplied else { return }
        switch change.kind {
        case .rename(let from, let to):
            do {
                _ = try await FileOperations.rename(from.url, to: to.name)
                replace(from, with: to)
                change.isApplied = true
            } catch {
                forget(change)
                report(error, name: from.name, String(localized: "Couldn’t rename “\(from.name)”."))
            }
        case .trash(let entries):
            let (trashed, failures) = await trash(entries.map(\.item))
            if trashed.isEmpty { forget(change) } else {
                change.kind = .trash(trashed)
                removeFromList(trashed.map(\.item), for: change)
                change.isApplied = true
            }
            if let failure = failures.first {
                report(failure.error, name: failure.name, entries.count == 1
                    ? String(localized: "Couldn’t move “\(failure.name)” to the Trash.")
                    : Self.summary([(trashed.count, String(localized: "Moved \(trashed.count) images to the Trash")),
                                    (failures.count, String(localized: "\(failures.count) failed"))]) + "\n" + failure.name + ":")
            }
        case .transfer(let transfer):
            await reapply(change, transfer)
        case .export(let url, let trashed):
            guard let trashed else { return }
            do {
                try await FileOperations.restore(trashed)
                change.kind = .export(url, trashed: nil)
                change.isApplied = true
                // 畫面留在原圖，清單由重列補上。
                noteListChange()
            } catch {
                forget(change)
                report(error, name: url.lastPathComponent, String(localized: "Couldn’t put back “\(url.lastPathComponent)”. It’s still in the Trash."))
            }
        }
    }

    /// 還原加入或搬移。複本丟進垃圾桶，搬走的回到原位。
    private func revert(_ change: FileChange, _ transfer: FileChange.Transfer) async {
        let undone = await FileTransfer.undo(transfer.receipts)
        var reverted: [TransferReceipt] = [], failures: [(name: String, error: any Error)] = []
        for entry in undone {
            switch entry.result {
            case .success(let trashed):
                if let trashed { didTrash(trashed) }
                reverted.append(entry.receipt)
            case .failure(let error): failures.append((entry.receipt.result.lastPathComponent, error))
            case .cancelled: failures.append((entry.receipt.result.lastPathComponent, FileOperationError.system(ECANCELED)))
            }
        }
        if reverted.isEmpty { forget(change) } else {
            change.kind = .transfer(.init(receipts: reverted, originals: transfer.originals))
            change.isApplied = false
            await returnToList(reverted.compactMap { transfer.originals[$0.original.path] }, from: change)
        }
        if let failure = failures.first {
            let isMove = transfer.receipts[0].mode == .move
            report(failure.error, name: failure.name, transfer.receipts.count > 1
                ? Self.summary([(reverted.count, String(localized: "Undid \(reverted.count) images")),
                                (failures.count, String(localized: "\(failures.count) failed"))]) + "\n" + failure.name + ":"
                : isMove ? String(localized: "Couldn’t move “\(failure.name)” back. It’s still in the workspace.")
                : String(localized: "Couldn’t remove “\(failure.name)” from the workspace."))
        }
    }

    /// 重做會產生新的憑據，要換掉舊的。
    private func reapply(_ change: FileChange, _ transfer: FileChange.Transfer) async {
        let first = transfer.receipts[0]
        let results = await FileTransfer.transfer(transfer.receipts.map(\.original), into: first.folder, mode: first.mode)
        let receipts = results.compactMap(\.receipt)
        for receipt in receipts { if let trashed = receipt.trashedOriginal { didTrash(trashed) } }
        if receipts.isEmpty { forget(change) } else {
            change.kind = .transfer(.init(receipts: receipts, originals: transfer.originals))
            removeFromList(receipts.compactMap { transfer.originals[$0.original.path] }, for: change)
            change.isApplied = true
        }
        if receipts.count < results.count { reportTransfer(results, mode: first.mode, offersUndo: !receipts.isEmpty) }
    }

    /// 失敗的變動不再留在復原與重做的紀錄裡。
    private func forget(_ change: FileChange) {
        undoManager.removeAllActions(withTarget: change)
        fileChanges.removeAll { $0 === change }
    }

    /// 依序執行。連按 ⌘Z 時，後一個要等前一個做完。
    func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = fileTask
        fileTask = Task {
            await previous?.value
            await work()
        }
    }

    func report(_ error: any Error, name: String, _ message: String) {
        let reason = (error as? FileOperationError ?? .system(EIO)).message(name: name)
        show([Toast(message: message.followed(by: reason), isError: true)])
    }

    // MARK: 其他

    func revealCurrentInFinder() {
        if !selectedItems.isEmpty { showInFinder(selectedItems.map(\.url)) }
    }

    func copyPath() { copyPaths(selectedItems.map(\.path)) }

    /// 好幾個時一行一個。
    func copyPaths(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(paths.joined(separator: "\n"), forType: .string)
        show([Toast(message: paths.count == 1 ? String(localized: "Copied the path") : String(localized: "Copied \(paths.count) paths"))])
    }

    /// 檔案立刻放進剪貼簿；圖片資料要在背景解碼與編碼，好了再補上。動畫圖放的是畫面上那一格。
    /// 有旋轉、裁切或標記時，改成拷貝編輯後的結果。
    func copyImage() {
        if copiesEdited { return copyEditedImage() }
        let targets = selectedItems
        guard let item = targets.first else { return }
        let board = pasteboard
        guard targets.count == 1 else {
            // 網格裡選了好幾張：只放檔案。
            board.clearContents()
            board.writeObjects(targets.map { $0.url as NSURL })
            return show([Toast(message: String(localized: "Copied \(targets.count) files"))])
        }
        func write(_ data: Data?) -> Int {
            let entry = NSPasteboardItem()
            entry.setString(item.url.absoluteString, forType: .fileURL)
            if let data { entry.setData(data, forType: .tiff) }
            board.clearContents()
            board.writeObjects([entry])
            return board.changeCount
        }
        let count = write(nil)
        let shown = item == current ? animation?.image : nil
        let decoded = shown ?? pipeline.cachedImage(for: ImageRef(item), level: .full)?.image
        Task {
            // 不經過管線：拷貝之後馬上換到下一張時，管線會取消這張的解碼。
            guard let data = await ImageExport.tiff(decoded, orFile: item.path) else {
                show([Toast(message: String(localized: "Copied the file, but not the picture"), isError: true)])
                return
            }
            // 等待期間使用者又複製了別的東西，就不可以蓋掉。
            guard board.changeCount == count else { return }
            _ = write(data)
            show([Toast(message: String(localized: "Copied the image"))])
        }
    }
}

enum ImageExport {
    /// 沒有現成的影像時，從檔案解出完整解析度。
    @concurrent static func tiff(_ decoded: CGImage?, orFile path: String) async -> Data? {
        let file = decoded == nil ? try? ImageDecoder.decode(path: path, maxPixelSize: ImageDecoder.maximumPixelSize) : nil
        guard let image = decoded ?? file?.image else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.tiff.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

extension FileItem {
    /// 改名不會改變大小與修改時間。
    func moved(to url: URL) -> FileItem {
        FileItem(path: FolderListing.path(of: url), fileSize: fileSize, modificationDate: modificationDate)
    }
}

extension FileNameProblem {
    var message: String {
        switch self {
        case .empty: String(localized: "Enter a name.")
        case .invalidCharacter(let character): String(localized: "A name can’t contain “\(String(character))”.")
        case .leadingDot: String(localized: "A name that starts with a period would hide the file.")
        case .unchanged: String(localized: "Enter a different name.")
        }
    }
}

extension FileOperationError {
    func message(name: String) -> String {
        switch self {
        case .destinationExists: String(localized: "“\(name)” already exists in this folder.")
        case .sourceMissing: String(localized: "The file is no longer there.")
        case .destinationFolderMissing: String(localized: "The folder is no longer there.")
        case .permissionDenied: String(localized: "You don’t have permission to change this folder.")
        case .nameTooLong: String(localized: "The name is too long.")
        case .diskFull: String(localized: "There isn’t enough space on the disk.")
        case .sourceChanged: String(localized: "The file was changed while it was being copied.")
        case .system(let code): String(cString: strerror(code))
        }
    }
}
