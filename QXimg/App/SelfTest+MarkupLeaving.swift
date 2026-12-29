#if DEBUG
import AppKit

/// 標記：離開這張圖之前的詢問，以及拷貝編輯後的圖片。
extension SelfTest {
    private static let manager = FileManager.default
    /// 問了幾次，以及要回答什麼。`nil` 是先不回答。
    private static var asked = 0
    private static var reply: Bool?
    private static var answer: ((Bool) -> Void)?

    private static func watchQuestions() {
        app.askToDiscard = { _, done in
            asked += 1
            if let reply { done(reply) } else { answer = done }
        }
    }

    /// 一個有三張圖的資料夾，打開中間那一張，畫一個標記並選取它。
    private static func arrange(_ folder: URL, _ samples: URL) async {
        reply = true
        app.toasts = []
        app.cropRatio = .free
        for name in ["o1", "o2", "o3"] where !manager.fileExists(atPath: folder.appendingPathComponent("\(name).jpg").path) {
            try? manager.copyItem(at: samples.appendingPathComponent("orientation/\(name).jpg"), to: folder.appendingPathComponent("\(name).jpg"))
        }
        if app.isGridVisible { app.leaveGrid() }
        app.setEditPanel(false)
        await open(folder.appendingPathComponent("o2.jpg"))
        _ = await waitUntil { app.items.count == 3 && app.current?.name == "o2.jpg" }
        app.setEditPanel(true)
        await DebugHarness.settle()
        app.selectMarkup(place(box(40, 40, 80, 50)))
        asked = 0
    }

    private struct Scene: Equatable {
        let edit: EditState?, tool: MarkupToolChoice, selection: MarkupSelection?, items: [FileItem], index: Int?, zoom: ZoomMode, origin: CGPoint
        let isPanelOpen: Bool, isGrid: Bool, steps: Int, openNumber: Int, files: [String], history: Int, changes: Int
    }
    private static func scene(_ folders: [URL]) -> Scene {
        Scene(edit: app.edit, tool: app.markupTool, selection: app.markupSelection, items: app.items, index: app.index, zoom: app.zoom, origin: canvas.clipView.bounds.origin,
              isPanelOpen: app.isEditPanelVisible, isGrid: app.isGridVisible, steps: app.editSteps.count, openNumber: app.openNumber,
              files: folders.flatMap { (try? manager.contentsOfDirectory(atPath: $0.path)) ?? [] }.sorted(), history: app.history.entries.count, changes: app.fileChanges.count)
    }

    static func testMarkupLeaving(_ samples: URL, _ work: URL) async {
        let folder = makeFolder(work, "leaving"), inbox = makeFolder(work, "leaving-inbox"), previous = app.askToDiscard
        let other = samples.appendingPathComponent("naming/img1.png"), photo = samples.appendingPathComponent("basic/photo_3000x2000.jpg")
        watchQuestions()
        app.setWorkspace(inbox)
        try? manager.copyItem(at: other, to: inbox.appendingPathComponent("w1.png"))
        app.setPanel(.workspace)
        _ = await waitUntil { app.workspace.items.count == 1 }

        func strip() -> NSCollectionView? { find(FilmstripScrollView.self)?.documentView as? NSCollectionView }
        func stripEvent(_ index: Int, _ type: NSEvent.EventType) -> NSEvent? {
            guard let strip = strip(), let frame = (strip.collectionViewLayout as? FilmstripLayout)?.frame(at: index) else { return nil }
            return NSEvent.mouseEvent(with: type, location: strip.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil), modifierFlags: [], timestamp: 0,
                                      windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        let entries: [(name: String, action: () -> Void, isDone: () -> Bool)] = [
            ("→", { press(KeyShortcuts.Key.right) }, { isShowing("o3.jpg") }),
            ("←", { press(KeyShortcuts.Key.left) }, { isShowing("o1.jpg") }),
            ("Home", { press(KeyShortcuts.Key.home) }, { isShowing("o1.jpg") }),
            ("End", { press(KeyShortcuts.Key.end) }, { isShowing("o3.jpg") }),
            ("滾輪", { scroll(y: -1) }, { isShowing("o3.jpg") }),
            ("觸控板", { scroll(x: 0, y: 0, phase: 1); for _ in 0..<6 { scroll(x: -30, phase: 2) }; scroll(phase: 4) }, { app.current?.name != "o2.jpg" && app.displayed?.item == app.current }),
            ("縮圖列", { stripEvent(2, .leftMouseDown).map { strip()?.mouseDown(with: $0) } }, { isShowing("o3.jpg") }),
            ("縮圖列按右鍵", { stripEvent(0, .rightMouseDown).map { _ = strip()?.menu(for: $0) } }, { isShowing("o1.jpg") }),
            ("工作空間分頁的項目", { app.openWorkspaceItem(at: 0) }, { isShowing("w1.png") }),
            ("資料夾分頁的資料夾", { app.browse(samples.appendingPathComponent("animated")) }, { app.items.count == 3 && app.displayed?.item == app.current && app.current?.name == "anim.gif" }),
            ("歷史", { app.openHistory(HistoryEntry(path: photo.path, isFolder: false, openedAt: Date())) }, { isShowing("photo_3000x2000.jpg") }),
            ("⌘O", { app.runOpenPanel = { _ in [other] }; press(31, "o", .command); app.runOpenPanel = { _ in nil } }, { isShowing("img1.png") }),
            ("⌘V 開檔", { app.pasteboard.clearContents(); app.pasteboard.writeObjects([other as NSURL]); press(9, "v", .command) }, { isShowing("img1.png") }),
            ("拖放", { _ = drop([other]) }, { isShowing("img1.png") }),
            ("從 Finder 開啟", { AppDelegate().application(NSApp, open: [other]) }, { isShowing("img1.png") }),
            ("關閉編輯面板", { press(18, "1", .command) }, { !app.isEditPanelVisible && app.edit == nil }),
            ("進入網格", { press(KeyShortcuts.Key.g) }, { app.isGridVisible && !app.isEditPanelVisible }),
            ("丟到垃圾桶", { press(KeyShortcuts.Key.delete, "\u{8}", .command) }, { !manager.fileExists(atPath: folder.appendingPathComponent("o2.jpg").path) && isShowing("o3.jpg") }),
            ("側邊面板裡丟掉這一張", { app.trashPanelItem(at: app.current?.path ?? "") }, { !manager.fileExists(atPath: folder.appendingPathComponent("o2.jpg").path) && isShowing("o3.jpg") }),
            ("搬移到工作空間", { press(2, "D", [.command, .shift]) }, { manager.fileExists(atPath: inbox.appendingPathComponent("o2.jpg").path)
                && !manager.fileExists(atPath: folder.appendingPathComponent("o2.jpg").path) && isShowing("o3.jpg") }),
        ]
        for entry in entries {
            await arrange(folder, samples)
            let before = scene([folder, inbox])
            reply = false
            entry.action()
            let didAsk = await waitUntil { asked == 1 }
            // 有副作用的話，都在排隊的工作或下一輪裡。
            await app.fileTask?.value
            await pause(30)
            let after = scene([folder, inbox])
            check("離開前詢問（\(entry.name)）：取消後什麼都沒變", didAsk && asked == 1 && after == before && app.pendingLeave == nil, "問了 \(asked) 次 \(markupStatus)")
            reply = true
            entry.action()
            let isDone = await waitUntil { entry.isDone() }
            await app.fileTask?.value
            check("離開前詢問（\(entry.name)）：放棄後照原本的做完", isDone && asked == 2, "問了 \(asked) 次 \(markupStatus)")
            if entry.name.contains("丟") || entry.name.contains("搬移") {
                app.setEditPanel(false)
                await undo()
                check("離開前詢問（\(entry.name)）：之後可以 ⌘Z 復原", await waitUntil { manager.fileExists(atPath: folder.appendingPathComponent("o2.jpg").path) && isShowing("o2.jpg") }, status)
            }
        }
        await testQuitting(folder, samples)
        await testNotAsking(folder, samples, inbox)
        await testAskingOnce(folder, samples, other)
        app.askToDiscard = previous
        app.setPanel(nil)
        app.setWorkspace(nil)
        app.setEditPanel(false)
    }

    // MARK: 關閉視窗與結束

    private static func testQuitting(_ folder: URL, _ samples: URL) async {
        await arrange(folder, samples)
        let before = scene([folder]), finish = app.replyToQuit
        var replies: [Bool] = []
        app.replyToQuit = { replies.append($0) }
        reply = false
        check("關閉視窗：先問，取消就不關", window?.delegate is WindowDelegate && window?.delegate?.windowShouldClose?(window!) == false && asked == 1 && window?.isVisible == true
              && scene([folder]) == before, markupStatus)
        let delegate = AppDelegate()
        check("結束 App：先問，取消就不結束", delegate.applicationShouldTerminate(NSApp) == .terminateLater && asked == 2 && replies == [false] && scene([folder]) == before, "\(replies) \(markupStatus)")
        reply = true
        replies = []
        _ = delegate.applicationShouldTerminate(NSApp)
        check("結束 App：放棄就繼續結束", await waitUntil { replies == [true] } && asked == 3, "\(replies)")
        app.savedMarkups = markups
        replies = []
        _ = delegate.applicationShouldTerminate(NSApp)
        check("結束 App：標記輸出過就不問", await waitUntil { replies == [true] } && asked == 3 && app.shouldCloseWindow(), "\(replies)")
        app.replyToQuit = finish

        let alert = DiscardAlert.make()
        check("對話框：取消是預設，放棄是破壞性的樣式", alert.messageText == String(localized: "Discard the markup on this image?") && !alert.informativeText.isEmpty
              && alert.buttons.map(\.title) == [String(localized: "Cancel"), String(localized: "Discard")] && alert.buttons.map(\.hasDestructiveAction) == [false, true]
              && alert.buttons.map(\.keyEquivalent) == ["\r", ""], "\(alert.buttons.map { ($0.title, $0.keyEquivalent) })")
        func isCancel(_ key: UInt16, _ modifiers: NSEvent.ModifierFlags = []) -> Bool? { DebugHarness.keyEvent("", keyCode: key, modifiers: modifiers, window: window).map(DiscardAlert.isCancel) }
        check("對話框：Return 與 Esc 都是取消", isCancel(KeyShortcuts.Key.return) == true && isCancel(KeyShortcuts.Key.escape) == true && isCancel(KeyShortcuts.Key.space) == false)
    }

    // MARK: 不問的

    private static func testNotAsking(_ folder: URL, _ samples: URL, _ inbox: URL) async {
        func next(_ name: String, asks: Bool = false) async {
            asked = 0
            press(KeyShortcuts.Key.right)
            check("\(name)：\(asks ? "要問" : "不問")", asked == (asks ? 1 : 0) && (asks || app.current?.name == "o3.jpg"), "問了 \(asked) 次 \(markupStatus)")
            await DebugHarness.settle()
        }
        reply = false
        await arrange(folder, samples)
        app.deleteMarkup()
        await next("沒有標記")
        await arrange(folder, samples)
        app.deleteMarkup()
        app.perform(.rotateRight)
        app.perform(.setCropRatio(.square))
        await next("只有裁切與旋轉")

        await arrange(folder, samples)
        reply = false
        let mark = markups[0]
        app.runSavePanel = { _, _, done in done(nil) }
        app.perform(.saveAs)
        _ = await waitUntil { !app.isPreparingSave }
        await next("另存按了取消", asks: true)
        app.perform(.export)
        await next("匯出還沒做完", asks: true)
        await app.fileTask?.value
        check("匯出成功：記下當時的標記", app.savedMarkups == [mark] && !app.hasUnsavedMarkups)
        app.perform(.rotateRight)
        await next("匯出之後旋轉", asks: true)
        app.perform(.rotateLeft)
        check("旋轉之後轉回來：算相同", !app.hasUnsavedMarkups)
        app.perform(.setMarkupColor(.blue))
        await next("匯出之後改了顏色", asks: true)
        app.perform(.setMarkupColor(.red))
        app.perform(.setCropRatio(.square))
        check("改了又改回來，只差裁切：算相同", !app.hasUnsavedMarkups, markupStatus)
        await next("匯出之後沒有再改標記")

        await arrange(folder, samples)
        reply = false
        app.perform(.export)
        await app.fileTask?.value
        await undo()
        check("還原匯出：檔案不在了，標記又算沒有輸出過", app.hasUnsavedMarkups, markupStatus)
        app.runSavePanel = { _, _, done in done(folder.appendingPathComponent("saved.jpg")) }
        app.perform(.saveAs)
        _ = await waitUntil { !app.isPreparingSave && app.savedMarkups != nil }
        await next("另存成功之後")
        app.runSavePanel = { _, _, done in done(nil) }
        for name in ["saved.jpg", "o2-2.jpg"] { try? manager.removeItem(at: folder.appendingPathComponent(name)) }
        _ = await waitUntil { app.items.count == 3 }

        // 不會丟掉標記的操作
        await arrange(folder, samples)
        reply = false
        app.settings.advancesAfterAdding = true
        press(2, "d", .command)
        await app.fileTask?.value
        check("加入工作空間：不問，也不跳到下一張", asked == 0 && app.current?.name == "o2.jpg" && !markups.isEmpty && manager.fileExists(atPath: inbox.appendingPathComponent("o2.jpg").path), markupStatus)
        app.settings.advancesAfterAdding = false
        app.beginRename()
        _ = await waitUntil { editor != nil }
        typeText("o2b.jpg")
        app.submitRename()
        await app.fileTask?.value
        check("改名：不問，標記留著", asked == 0 && app.current?.name == "o2b.jpg" && !markups.isEmpty, markupStatus)
        _ = await waitUntil { window?.attachedSheet == nil }
        app.setZoom(.scale(2))
        app.setPanel(nil)
        app.setPanel(.workspace)
        app.show(at: app.index ?? 0)
        if let last = app.items.last { app.moveToTrash([last]) }
        await app.fileTask?.value
        check("縮放、面板、點目前這張、丟掉別張：不問", asked == 0 && !markups.isEmpty && app.items.count == 2, markupStatus)
        // 直接還原最上面那一步：丟掉的檔案回來。
        press(6, "z", .command)
        await app.fileTask?.value
        check("還原丟掉的別張：放回清單，留在這一張", asked == 0 && app.current?.name == "o2b.jpg" && !markups.isEmpty && app.items.count == 3, markupStatus)

        // 工作空間分頁裡就是畫面上這一張：只換清單。
        let folderSource = app.source, all = app.items
        app.setWorkspace(folder)
        _ = await waitUntil { app.workspace.items.contains { $0.item == app.current } }
        if let row = app.workspace.items.firstIndex(where: { $0.item == app.current }) { app.openWorkspaceItem(at: row) }
        await DebugHarness.settle()
        check("工作空間分頁點目前這一張：不問，標記留著", asked == 0 && app.source == app.settings.workspace.map(ListSource.workspace) && app.current?.name == "o2b.jpg" && !markups.isEmpty,
              "問了 \(asked) 次 \(app.source) \(app.workspace.items.map(\.item.path)) \(markupStatus)")
        app.openList(all, index: all.firstIndex { $0 == app.current } ?? 0, source: folderSource)
        app.setWorkspace(inbox)

        let file = folder.appendingPathComponent("o2b.jpg"), old = app.displayed?.image.image
        try? Data(contentsOf: samples.appendingPathComponent("basic/small_64x48.png")).write(to: file)
        check("檔案更新而尺寸不同：不問", await waitUntil { app.displayed?.image.image !== old && app.displayed?.item == app.current } && asked == 0 && markups.isEmpty, markupStatus)
        place(box(5, 5, 20, 20))
        try? manager.removeItem(at: file)
        check("檔案在外部刪除：不問", await waitUntil { app.items.count == 2 && app.displayed?.item == app.current } && asked == 0 && markups.isEmpty, markupStatus)
    }

    // MARK: 對話框開著的時候

    private static func testAskingOnce(_ folder: URL, _ samples: URL, _ other: URL) async {
        await arrange(folder, samples)
        reply = nil
        for _ in 0..<5 { press(KeyShortcuts.Key.right) }
        check("按住方向鍵：只問一次", asked == 1 && app.current?.name == "o2.jpg")
        app.open(urls: [other])
        check("問的時候又開檔：不問第二次，也不繞過", asked == 1 && app.current?.name == "o2.jpg" && !app.isOpening)
        answer?(false)
        await DebugHarness.settle()
        check("取消：兩件事都不做", app.current?.name == "o2.jpg" && !markups.isEmpty && app.pendingLeave == nil)
        press(KeyShortcuts.Key.right)
        app.open(urls: [other])
        answer?(true)
        check("放棄：做後來的那一件", await waitUntil { isShowing("img1.png") } && asked == 2, status)

        // 別的對話框開著
        await arrange(folder, samples)
        reply = false
        app.beginRename()
        _ = await waitUntil { window?.attachedSheet != nil }
        app.open(urls: [other])
        check("改名的對話框開著時開檔：先不問", asked == 0 && app.pendingLeave != nil && app.current?.name == "o2.jpg")
        app.renameDraft = nil
        check("改名的對話框關掉之後：才問", await waitUntil { asked == 1 && app.pendingLeave == nil } && app.current?.name == "o2.jpg", markupStatus)
        _ = await waitUntil { window?.attachedSheet == nil }

        // 輸入文字與拖曳中
        app.perform(.setMarkupTool(.text))
        app.savedMarkups = markups
        click(150, 120)
        canvas.textEditor?.textView.insertText("字", replacementRange: NSRange(location: NSNotFound, length: 0))
        asked = 0
        app.open(urls: [other])
        check("正在輸入文字：先結束輸入再問", asked == 1 && canvas.textEditor == nil && markups.count == 2 && app.current?.name == "o2.jpg", markupStatus)
        app.perform(.setMarkupTool(.select))
        drag((40, 60), (80, 90), releases: false)
        asked = 0
        app.open(urls: [other])
        check("正在拖曳：先取消拖曳再問", asked == 1 && app.markupDrag == nil && isAt(40, 40), markupStatus)
        mouse(.leftMouseUp, at: at(80, 90))
        reply = true
    }
    private static func isAt(_ x: Double, _ y: Double) -> Bool { markups.first.map { near($0.frame.minX, x, 1) && near($0.frame.minY, y, 1) } == true }

    /// 最後真的關一次視窗：替身會回答「放棄」。
    static func markBeforeClosing() async {
        app.setEditPanel(true)
        _ = await waitUntil { app.editable != nil }
        place(box(100, 100, 400, 300))
        check("關閉主視窗之前：有還沒輸出的標記", app.hasUnsavedMarkups)
    }

    // MARK: - 拷貝編輯後的圖片

    static func testMarkupCopy(_ samples: URL, _ work: URL) async {
        let folder = makeFolder(work, "markup-copy"), board = app.pasteboard, previous = app.askToDiscard
        watchQuestions()
        app.editSettings.format = .format(.png)
        await arrange(folder, samples)
        app.perform(.rotateRight)
        app.perform(.setCropRatio(.square))
        (app.editSettings.sizeMode, app.editSettings.longSide) = (.longSide, 90)
        func png() -> Picture? { board.data(forType: .png).flatMap { CGImageSourceCreateWithData($0 as CFData, nil) }.flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.map(Picture.init) }
        func isSame(_ a: Picture?, _ b: Picture?) -> Bool {
            guard let a, let b, a.width == b.width, a.height == b.height else { return false }
            return (0..<a.height).allSatisfy { y in (0..<a.width).allSatisfy { a.color($0, y) == b.color($0, y) } }
        }
        func exported(_ name: String) -> Picture? {
            CGImageSourceCreateWithURL(folder.appendingPathComponent(name) as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.map(Picture.init)
        }
        board.clearContents()
        board.setString("原本的", forType: .string)
        press(8, "c", .command)
        check("⌘C 編輯後的圖片：做好之前剪貼簿不變", board.string(forType: .string) == "原本的")
        await app.fileTask?.value
        let copied = png()
        check("⌘C 編輯後的圖片：只有 PNG，訊息正確", board.types?.contains(.png) == true && board.string(forType: .fileURL) == nil && board.string(forType: .string) == nil
              && board.pasteboardItems?.count == 1 && board.pasteboardItems?.first?.types == [.png] && app.toasts.map(\.message) == [String(localized: "Copied the edited image")],
              "\(board.types ?? []) \(status)")
        asked = 0
        check("⌘C 之後：標記算輸出過", !app.hasUnsavedMarkups && app.savedMarkups == markups)
        app.setWorkspace(nil)
        app.perform(.export)
        await app.fileTask?.value
        check("⌘C 的內容：和匯出成 PNG 的像素相同", copied?.width == 90 && isSame(copied, exported("o2.png")), "\(copied?.width ?? 0) \(exported("o2.png")?.width ?? 0)")
        app.editSettings.sizeMode = .original
        app.perform(.next)
        check("⌘C 或匯出之後離開：不問", asked == 0 && app.current?.name != "o2.jpg")

        // 等待期間拷貝了別的、連按、換圖
        await arrange(folder, samples)
        app.perform(.copyImage)
        board.clearContents()
        board.setString("後來的", forType: .string)
        await app.fileTask?.value
        check("等待期間拷貝了別的：不蓋掉，標記不算輸出過", board.string(forType: .string) == "後來的" && board.data(forType: .png) == nil && app.hasUnsavedMarkups)
        let count = board.changeCount
        app.perform(.copyImage)
        app.perform(.setMarkupColor(.blue))
        app.perform(.copyImage)
        await app.fileTask?.value
        let twice = png()
        check("連按兩次：只放最後一次的", board.changeCount == count + 1 && !app.hasUnsavedMarkups && twice.map { $0.color(40, 80)[2] > $0.color(40, 80)[0] } == true, "\(board.changeCount - count)")
        app.perform(.setMarkupColor(.red))
        app.perform(.copyImage)
        app.perform(.next)
        await DebugHarness.settle()
        await app.fileTask?.value
        check("等待期間換圖：仍然完成，不算在新的那張上", png().map { $0.color(40, 80)[0] > $0.color(40, 80)[2] } == true && app.savedMarkups == nil, markupStatus)

        // 失敗
        await arrange(folder, samples)
        reply = true
        let file = folder.appendingPathComponent("o2.jpg")
        board.clearContents()
        board.setString("原本的", forType: .string)
        try? manager.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        app.perform(.copyImage)
        await app.fileTask?.value
        check("⌘C 失敗：顯示錯誤，剪貼簿不變", board.string(forType: .string) == "原本的" && app.toasts.first?.isError == true
              && app.toasts.first?.message.hasPrefix(String(localized: "Couldn’t copy the edited image.")) == true && app.hasUnsavedMarkups, status)
        try? manager.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        // 沒有編輯、面板關著、網格裡：和原本相同
        func copiesFile(_ name: String) async {
            board.clearContents()
            press(8, "c", .command)
            let isImmediate = board.string(forType: .fileURL) != nil
            check("\(name)：拷貝檔案與圖片，和原本相同", await waitUntil { board.data(forType: .tiff) != nil } && isImmediate && app.toasts.map(\.message) == [String(localized: "Copied the image")], status)
        }
        await DebugHarness.settle()
        await arrange(folder, samples)
        app.deleteMarkup()
        await copiesFile("面板開著、沒有編輯")
        app.setEditPanel(false)
        await copiesFile("面板關著")
        app.perform(.toggleGrid)
        await copiesFile("網格裡")
        app.perform(.toggleGrid)

        // 動畫圖是畫面上那一格
        await open(samples.appendingPathComponent("animated/anim.gif"))
        app.setEditPanel(true)
        _ = await waitUntil { (app.animation?.frameCount ?? 0) > 3 }
        app.animation?.show(0)
        _ = await waitUntil { app.animation?.frame == 0 }
        app.perform(.rotateRight)
        app.perform(.copyImage)
        await app.fileTask?.value
        let first = png()
        app.animation?.show(3)
        _ = await waitUntil { app.animation?.frame == 3 }
        app.perform(.copyImage)
        await app.fileTask?.value
        check("⌘C 動畫圖：是畫面上那一格", first != nil && !isSame(first, png()))
        app.setEditPanel(false)
        app.editSettings.format = .original
        app.askToDiscard = previous
    }
}
#endif
