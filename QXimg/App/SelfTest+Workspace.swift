#if DEBUG
import AppKit

/// 側邊面板、工作空間、歷史與網格。
///
/// 會丟進垃圾桶的檔案，名稱都帶有 `id`；實際的位置由 `AppState.didTrash` 記下，全部測完後清掉。
extension SelfTest {
    private static let id = String(UUID().uuidString.prefix(8))
    private static let manager = FileManager.default

    static func testWorkspaceFeatures(_ samples: URL, _ work: URL) async {
        // 前面的測試留下的狀態不影響這裡。
        app.toasts = []
        await testPanel(samples)
        await testAdding(samples, work)
        await testMoving(samples, work)
        await testWorkspaceTab(samples, work)
        await testFolderTab(samples, work)
        await testHistory(samples, work)
        await testGrid(samples, work)
        await testLargeGrid(samples, work)
        app.setPanel(nil)
    }

    // MARK: 工具

    /// 把樣本複製成 `names` 的檔案，每個檔案的內容都不同。
    private static func makeFolder(_ folder: URL, _ names: [String], _ samples: URL) -> URL {
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        let sources = (1...8).map { samples.appendingPathComponent("orientation/o\($0).jpg") }
        for (index, name) in names.enumerated() {
            guard var data = try? Data(contentsOf: sources[index % 8]) else { continue }
            // JPEG 結尾之後的內容不影響解碼。
            data.append(Data("\(folder.lastPathComponent)/\(name)".utf8))
            try? data.write(to: folder.appendingPathComponent(name))
        }
        return folder
    }

    private static func data(_ url: URL) -> Data? { try? Data(contentsOf: url) }
    private static func exists(_ url: URL) -> Bool { manager.fileExists(atPath: url.path) }
    private static func listing(_ folder: URL) -> [String] { ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    private static var message: String { app.toasts.first?.message ?? "" }

    private static func add() async -> Bool { await run(press(2, "d", .command)) }
    private static func move() async -> Bool { await run(press(2, "D", [.command, .shift])) }
    private static func undo() async -> Bool { await run(press(6, "z", .command)) }
    private static func redo() async -> Bool { await run(press(6, "Z", [.command, .shift])) }
    /// 等檔案工作與畫面都結束。
    private static func run(_ handled: Bool) async -> Bool {
        await app.fileTask?.value
        await DebugHarness.settle()
        return handled
    }

    private static func use(_ folder: URL) async {
        app.setWorkspace(folder)
        await pause(100)
    }

    private static func stored(_ key: String) -> Any? {
        AppEnvironment.defaults.synchronize()
        return AppEnvironment.isolatedRoot.flatMap { NSDictionary(contentsOf: $0.appendingPathComponent("defaults.plist")) }?[key]
    }

    /// 面板的清單。
    private static var table: PanelTableView? { find(PanelTableView.self) }
    private static var rowTitles: [String] {
        guard let table else { return [] }
        table.layoutSubtreeIfNeeded()
        return (0..<table.numberOfRows).compactMap {
            (table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue
        }
    }
    private static func currentRows() -> [Int] {
        guard let table else { return [] }
        return (0..<table.numberOfRows).filter { (table.rowView(atRow: $0, makeIfNecessary: true) as? PanelRowView)?.isCurrent == true }
    }
    /// 對某一列送出合成的滑鼠單擊。
    private static func clickRow(_ row: Int) async {
        guard let table, let window, row >= 0, row < table.numberOfRows else { return check("面板：有第 \(row) 列可以點", false, "\(rowTitles)") }
        table.scrollRowToVisible(row)
        let rect = table.rect(ofRow: row), location = table.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        if let down = event(.leftMouseDown) { table.mouseDown(with: down) }
        if let up = event(.leftMouseUp) { table.mouseUp(with: up) }
        await pause(50)
        await DebugHarness.settle()
    }
    private static func clickRow(titled title: String) async {
        guard let row = rowTitles.firstIndex(of: title) else { return check("面板：有「\(title)」這一列", false, "\(rowTitles)") }
        await clickRow(row)
    }
    // MARK: 面板與視窗

    private static func testPanel(_ samples: URL) async {
        guard let window else { return }
        let original = window.frame
        await open(samples.appendingPathComponent("basic/photo_3000x2000.jpg"))
        _ = await waitUntil { app.pipeline.statistics.queued + app.pipeline.statistics.running == 0 }
        let screen = window.screen?.visibleFrame ?? .zero

        // 畫布的大小每改變一次就記下來，途中先變大再變回來也看得出。
        var sizes: [CGSize] = []
        canvas.postsFrameChangedNotifications = true
        let observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: canvas, queue: nil) { _ in
            MainActor.assumeIsolated { sizes.append(canvas.frame.size) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        /// 視窗擺在 `frame` 時開關一次，檢查畫布與視窗。
        func toggle(_ name: String, _ frame: CGRect, expected: CGRect, canvasShrinks: Double = 0) async {
            window.setFrame(frame, display: true)
            await pause(80)
            let base = window.frame
            let size = canvas.frame.size, contents = canvas.contents, decodes = app.pipeline.screenDecodeCount
            let position = canvas.convert(CGPoint.zero, to: nil).x + window.frame.minX
            sizes = []
            app.setPanel(.workspace)
            await pause(120)
            check("面板\(name)：視窗加寬的方向", window.frame == expected, "\(window.frame) 應為 \(expected)，原本 \(base)")
            check("面板\(name)：畫布大小", near(canvas.frame.width, size.width - canvasShrinks, 0.5) && canvas.frame.height == size.height
                  && (canvasShrinks > 0 || sizes.isEmpty), "\(size) → \(canvas.frame.size)，途中 \(sizes)")
            if expected.maxX == base.maxX, canvasShrinks == 0 {
                check("面板\(name)：畫布在螢幕上的位置不動", near(canvas.convert(CGPoint.zero, to: nil).x + window.frame.minX, position, 0.5))
            }
            let remembered = AppEnvironment.defaults.string(forKey: WindowController.frameKey)
            check("面板\(name)：記住的視窗大小不含面板", remembered == NSStringFromRect(base), "\(remembered ?? "nil") 應為 \(base)")
            app.setPanel(nil)
            await pause(120)
            check("面板\(name)：關閉後恢復原狀", window.frame == base && canvas.frame.size == size, "\(window.frame) 應為 \(base)")
            check("面板\(name)：沒有重新解碼，也沒有換掉影像", app.pipeline.screenDecodeCount == decodes && canvas.contents === contents)
        }
        let width = 700.0, height = 520.0, y = screen.minY + 40
        func rect(_ x: Double, _ width: Double) -> CGRect { CGRect(x: x, y: y, width: width, height: height) }
        await toggle("（一般）", rect(screen.minX + 400, width), expected: rect(screen.minX + 100, width + 300))
        await toggle("（貼著螢幕左邊）", rect(screen.minX, width), expected: rect(screen.minX, width + 300))
        await toggle("（左右都不夠）", rect(screen.minX + 200, screen.width - 400), expected: rect(screen.minX, screen.width - 100))
        await toggle("（和螢幕一樣寬）", rect(screen.minX, screen.width), expected: rect(screen.minX, screen.width), canvasShrinks: 300)

        // 反覆開關、開著時改大小。
        window.setFrame(rect(screen.minX + 400, width), display: true)
        for _ in 0..<5 { app.setPanel(.folders); await pause(20); app.setPanel(nil); await pause(20) }
        check("面板：反覆開關，視窗沒有越來越寬", window.frame == rect(screen.minX + 400, width), "\(window.frame)")
        app.setPanel(.workspace)
        window.setFrame(rect(screen.minX + 150, 1100), display: true)
        await pause(80)
        let resized = canvas.frame.size
        app.setPanel(nil)
        await pause(80)
        check("面板：開著時改過視窗大小，關閉後畫布維持改過的大小", canvas.frame.size == resized && window.frame == rect(screen.minX + 450, 800), "\(window.frame) \(resized)")

        // 全螢幕裡打開的，回到一般視窗才加寬（用通知模擬，不真的進入全螢幕）。
        window.setFrame(rect(screen.minX + 400, width), display: true)
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        app.setPanel(.workspace)
        await pause(50)
        check("面板（全螢幕）：不改視窗大小", window.frame.width == max(width, window.minSize.width) || window.frame.width == 780, "\(window.frame)")
        window.setFrame(rect(screen.minX + 400, width), display: true)
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        await pause(50)
        check("面板（離開全螢幕）：補上寬度", window.frame == rect(screen.minX + 100, width + 300), "\(window.frame)")
        app.setPanel(nil)
        await pause(50)
        window.setFrame(original, display: true)
        await pause(50)

        // 快捷鍵
        for (key, text, tab) in [(UInt16(19), "2", PanelTab.workspace), (20, "3", .folders), (21, "4", .history)] {
            check("⌘\(text)：打開面板並切到分頁", press(key, text, .command) && app.isPanelVisible && app.panelTab == tab)
            check("⌘\(text)：記住開關與分頁", stored("panel.visible") as? Bool == true && stored("panel.tab") as? String == tab.rawValue)
        }
        // 同一個設定建立新的視窗控制器，等於下次啟動。
        let another = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        another.isReleasedWhenClosed = false
        let controller = WindowController()
        controller.attach(another)
        check("面板開著時重新啟動：視窗加上面板的寬度", another.frame == window.frame && controller.growth?.total == 300, "\(another.frame) \(window.frame)")
        another.close()
        press(21, "4", .command)
        check("⌘4：已經在這個分頁，再按一次關閉", !app.isPanelVisible && stored("panel.visible") as? Bool == false)
        await pause(50)
        check("面板關閉：視窗回到原來的大小", window.frame == original, "\(window.frame)")
    }

    // MARK: 加入

    private static func testAdding(_ samples: URL, _ work: URL) async {
        let names = (1...4).map { "a\($0)-\(id).jpg" }
        let folder = makeFolder(work.appendingPathComponent("add-from"), names, samples)
        let inbox = makeFolder(work.appendingPathComponent("add-inbox"), [], samples)
        func source(_ index: Int) -> URL { folder.appendingPathComponent(names[index]) }
        func copy(_ index: Int) -> URL { inbox.appendingPathComponent(names[index]) }
        await open(source(0))

        // 還沒選工作空間
        app.setWorkspace(nil)
        var panels: [NSOpenPanel] = []
        app.chooseFolder = { panels.append($0); return nil }
        app.toasts = []
        _ = await add()
        check("⌘D（還沒選工作空間）：請使用者選，取消就什麼都不做", panels.count == 1 && app.settings.workspace == nil && listing(inbox).isEmpty && app.toasts.isEmpty)
        if let panel = panels.first {
            check("選工作空間的對話框：只能選資料夾，可以建立新的", panel.canChooseDirectories && !panel.canChooseFiles && panel.canCreateDirectories)
        }
        app.chooseFolder = { _ in inbox }
        check("⌘D（還沒選工作空間）：選好後繼續複製", await add() && data(copy(0)) == data(source(0)) && data(source(0)) != nil
              && app.settings.workspace?.path == FolderListing.path(of: inbox), "\(listing(inbox)) \(status)")
        app.chooseFolder = { _ in nil }

        check("⌘D：訊息附「還原」", message == String(localized: "Added to the workspace") && app.toasts.first?.offersUndo == true, message)
        check("⌘D：畫面與清單不變", isShowing(names[0]) && app.items.count == 4, status)
        check("⌘D：保留修改時間", (try? manager.attributesOfItem(atPath: copy(0).path)[.modificationDate] as? Date)
              == (try? manager.attributesOfItem(atPath: source(0).path)[.modificationDate] as? Date))
        check("工具列：顯示已加入", app.isInWorkspace)
        _ = await add()
        check("再按一次 ⌘D：已經在工作空間裡，沒有多出檔案", message == String(localized: "Already in the workspace")
              && app.toasts.first?.offersUndo == false && listing(inbox) == [names[0]], "\(message) \(listing(inbox))")
        check("⌘Z：複本不在了，原檔不動", await undo() && listing(inbox).isEmpty && exists(source(0)), "\(listing(inbox))")
        check("⌘Z 之後：工具列不再顯示已加入", await waitUntil(timeout: 2) { !app.isInWorkspace })
        check("⇧⌘Z：複本又回來", await redo() && data(copy(0)) == data(source(0)), "\(listing(inbox))")
        check("重做後再還原：用的是新的憑據", await undo() && listing(inbox).isEmpty, "\(listing(inbox))")

        // 還原的按鈕
        _ = await add()
        app.perform(.undo)
        _ = await run(true)
        check("訊息上的「還原」：等於 ⌘Z", listing(inbox).isEmpty)

        // 撞名
        try? Data("別的內容".utf8).write(to: copy(0))
        _ = await add()
        let numbered = inbox.appendingPathComponent("a1-\(id)-2.jpg")
        check("⌘D 撞名：加上 -2，原本的檔案沒變", data(copy(0)) == Data("別的內容".utf8) && data(numbered) == data(source(0)), "\(listing(inbox))")
        check("⌘D 撞名：工具列仍是已加入", app.isInWorkspace)
        _ = await undo()
        check("⌘D 撞名後還原：只移除 -2", listing(inbox) == [names[0]])
        try? manager.removeItem(at: copy(0))

        // 切換時的已加入狀態
        _ = await add()
        press(KeyShortcuts.Key.right)
        check("換到沒加入的圖：已加入的狀態跟著換", await waitUntil(timeout: 2) { !app.isInWorkspace } && isShowing(names[1]), status)
        await pause(250)
        press(KeyShortcuts.Key.left)
        check("換回已加入的圖：顯示已加入", await waitUntil(timeout: 2) { app.isInWorkspace }, status)
        try? manager.removeItem(at: copy(0))
        check("面板關著，外部刪掉複本：已加入的狀態在 1 秒內更新", await waitUntil(timeout: 1) { !app.isInWorkspace })

        // 加入後跳到下一張
        app.settings.advancesAfterAdding = true
        _ = await add()
        check("加入後跳到下一張（開）：顯示下一張", isShowing(names[1]) && exists(copy(0)) && message == String(localized: "Added to the workspace"), status)
        app.show(at: 3)
        await DebugHarness.settle()
        _ = await add()
        check("加入後跳到下一張（開）：最後一張不動", isShowing(names[3]) && exists(copy(3)), status)
        app.settings.advancesAfterAdding = false
        app.show(at: 1)
        await DebugHarness.settle()
        _ = await add()
        check("加入後跳到下一張（關）：停在原來那一張", isShowing(names[1]) && exists(copy(1)), status)
        check("加入後跳到下一張：會記住", stored("workspace.advancesAfterAdding") as? Bool == false)

        // 目前的圖就在工作空間裡
        await open(copy(0))
        app.toasts = []
        let before = listing(inbox)
        _ = await add()
        check("⌘D（圖本來就在工作空間裡）：不動作並說明", message == String(localized: "This image is in the workspace folder") && listing(inbox) == before, message)
        _ = await move()
        check("⇧⌘D（圖本來就在工作空間裡）：不動作", listing(inbox) == before && isShowing(names[0]), status)

        // 失敗
        await open(source(2))
        app.setWorkspace(work.appendingPathComponent("not-there"))
        _ = await add()
        check("工作空間不在了：失敗並說明，不自動建立", app.toasts.first?.isError == true && app.toasts.first?.offersUndo == false
              && !exists(work.appendingPathComponent("not-there")), message)
        let count = app.fileChanges.count
        _ = await move()
        check("搬移失敗：原檔留著，沒有可以還原的紀錄", exists(source(2)) && app.fileChanges.count == count && isShowing(names[2]), status)
        check("⌘D：訊息在複製完成後才出現，沒有留下暫存檔", listing(inbox).allSatisfy { !$0.hasPrefix(".qximg") })
    }

    // MARK: 搬移

    private static func testMoving(_ samples: URL, _ work: URL) async {
        let names = (1...4).map { "m\($0)-\(id).jpg" }
        let folder = makeFolder(work.appendingPathComponent("move-from"), names, samples)
        let inbox = makeFolder(work.appendingPathComponent("move-inbox"), [], samples)
        func source(_ index: Int) -> URL { folder.appendingPathComponent(names[index]) }
        await use(inbox)
        await open(source(1))
        await pause(300)
        let bytes = data(source(1))
        check("⇧⌘D：檔案搬進工作空間", await move() && !exists(source(1)) && data(inbox.appendingPathComponent(names[1])) == bytes, status)
        check("⇧⌘D：清單少一張，畫面換成下一張", self.names == [names[0], names[2], names[3]] && isShowing(names[2]), status)
        check("⇧⌘D：訊息附「還原」", message == String(localized: "Moved to the workspace") && app.toasts.first?.offersUndo == true, message)
        await pause(400)
        check("⌘Z：檔案回到原位，清單與畫面恢復", await undo() && data(source(1)) == bytes && listing(inbox).isEmpty && self.names == names && isShowing(names[1]), status)
        check("⇧⌘Z：再搬一次", await redo() && !exists(source(1)) && isShowing(names[2]), status)

        // 原位被佔用
        try? Data("佔住".utf8).write(to: source(1))
        app.toasts = []
        _ = await undo()
        check("還原時原位被佔用：失敗並說明，兩個檔案都在", app.toasts.first?.isError == true && data(source(1)) == Data("佔住".utf8)
              && data(inbox.appendingPathComponent(names[1])) == bytes, message)
        _ = await redo()
        check("還原失敗之後重做：不動到別的檔案", data(source(1)) == Data("佔住".utf8) && listing(inbox) == [names[1]])
        try? manager.removeItem(at: source(1))

        await open(source(3))
        await pause(300)
        _ = await move()
        check("⇧⌘D（最後一張）：顯示上一張", isShowing(names[2]) && self.names == [names[0], names[2]], status)
        let single = makeFolder(work.appendingPathComponent("move-single"), ["only-\(id).jpg"], samples)
        await open(single.appendingPathComponent("only-\(id).jpg"))
        await pause(300)
        _ = await move()
        check("⇧⌘D（唯一的一張）：回到空狀態", app.items.isEmpty && app.emptyKind == .noImages(folder: "move-single") && canvas.contents == nil, status)
        check("⌘Z（唯一的一張）：重新出現", await undo() && isShowing("only-\(id).jpg"), status)

        // 指定的幾個檔案組成的清單
        await open(source(0), source(2))
        _ = await move()
        check("⇧⌘D（指定的檔案）：清單少一張", self.names == [names[2]] && isShowing(names[2]), status)
        await open(samples.appendingPathComponent("naming/img1.png"), samples.appendingPathComponent("naming/img2.png"))
        _ = await undo()
        check("還原時已經打開別的清單：檔案回去，清單不動", exists(source(0)) && self.names == ["img1.png", "img2.png"], status)
    }

    // MARK: 工作空間分頁

    private static func testWorkspaceTab(_ samples: URL, _ work: URL) async {
        app.setWorkspace(nil)
        app.setPanel(.workspace)
        check("工作空間分頁（還沒選）：不是清單", await waitUntil { app.isPanelVisible && table == nil })
        let inbox = makeFolder(work.appendingPathComponent("tab-inbox"), [], samples)
        await use(inbox)
        check("工作空間分頁（空的）：不是清單", await waitUntil { app.workspace.status == .ready } && app.workspace.items.isEmpty && table == nil)
        app.setWorkspace(work.appendingPathComponent("gone"))
        check("工作空間分頁（資料夾不在了）：說明", await waitUntil { app.workspace.status == .missing && table == nil })
        check("工作空間不在了：不自動建立", !exists(work.appendingPathComponent("gone")))
        app.setWorkspace(inbox)
        check("換工作空間：原本的列在最近用過的", app.settings.recentWorkspaces.first?.lastPathComponent == "gone")

        // 依名稱是 b、c、a 的順序加入。
        let folder = makeFolder(work.appendingPathComponent("tab-from"), ["b-\(id).jpg", "c-\(id).jpg", "a-\(id).jpg"], samples)
        for name in ["b", "c", "a"] {
            await open(folder.appendingPathComponent("\(name)-\(id).jpg"))
            _ = await add()
            await pause(30)
        }
        let order = ["a-\(id).jpg", "c-\(id).jpg", "b-\(id).jpg"]
        check("工作空間分頁：最近加入的在最上面", await waitUntil(timeout: 2) { rowTitles == order }, "\(rowTitles)")
        let start = Date()
        try? manager.copyItem(at: samples.appendingPathComponent("naming/img1.png"), to: inbox.appendingPathComponent("外部.png"))
        check("工作空間分頁：外部加進的檔案在 0.5 秒內出現", await waitUntil(timeout: 2) { rowTitles.first == "外部.png" }
              && Date().timeIntervalSince(start) < 0.5, "\(rowTitles) \(Date().timeIntervalSince(start))")
        // exFAT 上加入的途中，最終的檔名會先以空檔出現。
        try? Data().write(to: inbox.appendingPathComponent("empty.png"))
        await pause(500)
        check("工作空間分頁：略過大小是 0 的檔案", rowTitles.count == 4, "\(rowTitles)")
        try? manager.removeItem(at: inbox.appendingPathComponent("empty.png"))
        let cell = table?.view(atColumn: 0, row: 0, makeIfNecessary: true) as? PanelCell
        check("工作空間分頁：次要資訊是檔案大小，滑鼠停留顯示完整路徑", cell?.text.detail == app.workspace.items.first.map { AppState.bytes($0.item.fileSize) }
              && cell?.toolTip == app.workspace.items.first?.item.path, "\(cell?.text.detail ?? "nil")")
        check("工作空間分頁：縮圖有出現", await waitUntil { (table?.view(atColumn: 0, row: 0, makeIfNecessary: true) as? PanelCell)?.picture != nil })

        await clickRow(1)
        let expected = app.workspace.items.map(\.item.name)
        check("點一列：清單換成工作空間，順序相同", app.source == .workspace(app.settings.workspace!) && names == expected && isShowing(order[0]), status)
        check("點一列：只有那一列標示成目前這張", currentRows() == [1], "\(currentRows())")
        check("點一列：← → 仍然切換圖片", press(KeyShortcuts.Key.right) && app.index == 2)
        await DebugHarness.settle()
        check("→：照面板的順序，標示跟著移動", isShowing(expected[2]) && currentRows() == [2], "\(currentRows()) \(status)")
        check("鍵盤焦點不在面板的清單上", !(window?.firstResponder is NSTableView))
        try? manager.removeItem(at: inbox.appendingPathComponent("外部.png"))
        check("清單是工作空間時：監看的變動也反映", await waitUntil(timeout: 1.5) { app.items.count == 3 && app.index == 1 }, status)
        var dragged: [NSDraggingItem] = []
        app.startDrag = { _, items, _, _ in dragged = items }
        if let table, let window {
            let rect = table.rect(ofRow: 0), start = table.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
            for (type, x) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 10)] {
                guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: start.x + x, y: start.y), modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                if type == .leftMouseDown { table.mouseDown(with: event) } else { table.mouseDragged(with: event) }
            }
        }
        app.startDrag = { _, _, _, _ in }
        check("往外拖面板的項目：是那個檔案", (dragged.first?.item as? NSURL)?.lastPathComponent == order[0], "\(dragged.count)")

        // 右鍵選單丟到垃圾桶
        _ = await waitUntil { app.workspace.items.count == 3 }
        let target = app.workspace.items[0].item
        await open(samples.appendingPathComponent("naming/img1.png"))
        app.trashPanelItem(at: target.path)
        check("面板的項目丟到垃圾桶：不影響目前的清單", await waitUntil { !exists(target.url) && !app.isChangingFile } && isShowing("img1.png"), status)
        _ = await run(true)
        check("⌘Z：放回工作空間，目前的清單不動", await undo() && exists(target.url) && isShowing("img1.png") && !names.contains(target.name), status)

        // 拖放
        let dropped = makeFolder(work.appendingPathComponent("tab-drop"), ["d1-\(id).jpg", "d2-\(id).jpg"], samples)
        try? Data("文字".utf8).write(to: dropped.appendingPathComponent("n-\(id).txt"))
        let number = app.openNumber
        await drop(["d1-\(id).jpg", "n-\(id).txt", "d2-\(id).jpg"].map(dropped.appendingPathComponent), at: CGPoint(x: 150, y: 200))
        check("拖到工作空間分頁：複製圖片，不是開檔", await waitUntil { app.fileTask != nil && exists(inbox.appendingPathComponent("d2-\(id).jpg")) }
              && exists(inbox.appendingPathComponent("d1-\(id).jpg")) && exists(dropped.appendingPathComponent("d1-\(id).jpg")) && app.openNumber == number, "\(listing(inbox))")
        _ = await run(true)
        check("拖到工作空間分頁：不是圖片的算失敗，其他不受影響", !exists(inbox.appendingPathComponent("n-\(id).txt")) && app.toasts.first?.isError == true
              && app.toasts.first?.offersUndo == true, message)
        _ = await undo()
        check("⌘Z：一次還原拖進來的", !exists(inbox.appendingPathComponent("d1-\(id).jpg")) && !exists(inbox.appendingPathComponent("d2-\(id).jpg")))
    }

    /// 在視窗的某個位置放下檔案，由那個位置登記接收拖放的檢視處理。
    private static func drop(_ files: [URL], at location: CGPoint) async {
        guard let window, let root = window.contentView?.superview else { return }
        let pasteboard = NSPasteboard(name: .init("com.hotsteed.qximg.selftest.drop"))
        pasteboard.clearContents()
        pasteboard.writeObjects(files as [NSURL])
        defer { pasteboard.releaseGlobally() }
        // SwiftUI 的接收檢視疊在內容上、不參與點擊；游標所在處最小的那一個就是最裡層的。
        func destinations(_ view: NSView) -> [NSView] {
            let here = !view.registeredDraggedTypes.isEmpty && !view.isHiddenOrHasHiddenAncestor && view.convert(view.bounds, to: nil).contains(location)
            return (here ? [view] : []) + view.subviews.flatMap(destinations)
        }
        let target = destinations(root).min { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
        guard let target else { return check("拖放：找得到接收的檢視", false) }
        let info = SimulatedDrag(window: window, pasteboard: pasteboard, location: location)
        _ = target.draggingEntered(info)
        _ = target.draggingUpdated(info)
        if target.prepareForDragOperation(info) { _ = target.performDragOperation(info) }
        target.concludeDragOperation(info)
        await pause(200)
    }

    // MARK: 資料夾分頁

    private static func testFolderTab(_ samples: URL, _ work: URL) async {
        let root = makeFolder(work.appendingPathComponent("tree"), ["top.jpg"], samples)
        for name in ["f10", "f2", "zz", ".hidden", "x.app"] {
            try? manager.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        _ = makeFolder(root.appendingPathComponent("f2"), ["in1.jpg", "in2.jpg"], samples)
        app.setPanel(.folders)
        await open(root.appendingPathComponent("top.jpg"))
        let parent = String(localized: "Enclosing Folder"), header = String(localized: "Recent Folders")
        func top() -> [String] { Array(rowTitles.prefix { $0 != header }) }
        check("資料夾分頁：上層與子資料夾，自然排序，不列隱藏的與套件", await waitUntil { top() == [parent, "f2", "f10", "zz"] }, "\(rowTitles)")
        check("資料夾分頁：有最近的資料夾", rowTitles.contains(header) && rowTitles.last != header, "\(rowTitles)")
        check("資料夾分頁：上方是一路往上到磁碟", app.folderBrowser.ancestors.first?.name == "tree" && app.folderBrowser.ancestors.count > 2)
        await clickRow(titled: "f2")
        check("點子資料夾：清單是裡面的圖，顯示第一張", names == ["in1.jpg", "in2.jpg"] && isShowing("in1.jpg"), status)
        check("沒有子資料夾：說明", await waitUntil { top() == [parent, String(localized: "No folders in here")] }, "\(rowTitles)")
        await clickRow(titled: parent)
        check("點上層資料夾：回到上一層", await waitUntil { top().contains("f10") } && isShowing("top.jpg"), "\(rowTitles) \(status)")
        await clickRow(titled: "zz")
        check("點沒有圖片的資料夾：切過去並說明", app.emptyKind == .noImages(folder: "zz") && canvas.contents == nil, status)
        check("沒有圖片的資料夾：仍可往上", await waitUntil { top().first == parent }, "\(rowTitles)")
        await clickRow(titled: parent)
        check("從沒有圖片的資料夾回來", await waitUntil { isShowing("top.jpg") }, status)

        let locked = root.appendingPathComponent("f10")
        chmod(locked.path, 0)
        _ = await waitUntil { top().contains("f10") }
        await clickRow(titled: "f10")
        check("點讀不到的資料夾：切過去並說明", await waitUntil { app.emptyKind == .unreadable(folder: "f10") && top().contains(String(localized: "Can’t read this folder")) }, "\(rowTitles) \(status)")
        chmod(locked.path, 0o755)
        await clickRow(titled: parent)
        _ = await waitUntil { isShowing("top.jpg") }
        try? manager.createDirectory(at: root.appendingPathComponent("新的"), withIntermediateDirectories: true)
        check("資料夾分頁：外部新增的子資料夾會出現", await waitUntil(timeout: 1.5) { top().contains("新的") }, "\(rowTitles)")
        await open(samples.appendingPathComponent("naming/img1.png"), samples.appendingPathComponent("orientation/o1.jpg"))
        check("清單來自多個檔案：顯示目前這張所在的資料夾", await waitUntil { app.folderBrowser.folder?.lastPathComponent == "naming" }
              && press(KeyShortcuts.Key.right), "\(app.folderBrowser.folder?.path ?? "nil")")
        check("換到別處的圖：資料夾跟著換", await waitUntil { app.folderBrowser.folder?.lastPathComponent == "orientation" })
    }

    // MARK: 歷史

    private static func testHistory(_ samples: URL, _ work: URL) async {
        let names = ["h1-\(id).jpg", "h2-\(id).jpg", "h3-\(id).jpg"]
        let folder = makeFolder(work.appendingPathComponent("history"), names, samples)
        app.history.clear()
        app.setPanel(.history)
        check("歷史分頁（空的）：不是清單", await waitUntil { app.history.entries.isEmpty && table == nil })
        func titles() -> [String] { app.history.entries.map(\.name) }
        await open(folder.appendingPathComponent(names[0]))
        press(KeyShortcuts.Key.right)
        press(KeyShortcuts.Key.right)
        await DebugHarness.settle()
        check("歷史：開檔會記錄，← → 不記錄", titles() == [names[0]] && isShowing(names[2]), "\(titles())")
        await open(folder)
        await open(folder.appendingPathComponent(names[1]))
        await open(folder.appendingPathComponent(names[0]))
        check("歷史：最新的在最上面，同一個只留一筆，資料夾記資料夾", titles() == [names[0], names[1], "history"] && app.history.entries[2].isFolder, "\(titles())")
        check("歷史分頁：列出同樣的項目", await waitUntil { rowTitles == [names[0], names[1], "history"] }, "\(rowTitles)")
        check("歷史分頁：次要資訊是所在的資料夾", (table?.view(atColumn: 0, row: 0, makeIfNecessary: true) as? PanelCell)?.text.detail == "history")
        await clickRow(1)
        check("點一筆：等於再開一次，移到最上面", await waitUntil { isShowing(names[1]) && titles().first == names[1] }, "\(titles()) \(status)")
        await open(samples.appendingPathComponent("naming/notes.txt"))
        check("歷史：不能開的檔案不記錄", titles().count == 3, "\(titles())")

        try? manager.removeItem(at: folder.appendingPathComponent(names[0]))
        app.setPanel(.workspace)
        await pause(100)
        app.setPanel(.history)
        guard let row = titles().firstIndex(of: names[0]) else { return check("歷史：還留著不在的那一筆", false, "\(titles())") }
        check("項目不在了：顯示成淡色", await waitUntil { (table?.view(atColumn: 0, row: row, makeIfNecessary: true)?.alphaValue ?? 1) < 0.6 })
        let number = app.openNumber
        await clickRow(row)
        check("點不在的項目：說明並從歷史移除", await waitUntil { !titles().contains(names[0]) } && message == String(localized: "This item is no longer there")
              && app.openNumber == number, "\(titles()) \(message)")
        app.history.remove(app.history.entries[0])
        check("從歷史移除：檔案還在", titles().count == 1 && exists(folder.appendingPathComponent(names[1])))
        app.history.clear()
        check("清除歷史：只清紀錄", await waitUntil { table == nil } && titles().isEmpty && exists(folder.appendingPathComponent(names[2])))
        app.setPanel(nil)
    }

    // MARK: 網格

    private static var gridView: GridCollectionView? { find(GridCollectionView.self) }
    private static var gridScroll: GridScrollView? { find(GridScrollView.self) }
    private static func isVisibleInGrid(_ index: Int) -> Bool {
        guard let layout = gridView?.collectionViewLayout as? GridLayout, let scroll = gridScroll else { return false }
        return scroll.contentView.bounds.contains(layout.geometry.frame(at: index))
    }

    private static func gridEvent(_ type: NSEvent.EventType, _ point: CGPoint, _ modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) -> NSEvent? {
        guard let gridView, let window else { return nil }
        return NSEvent.mouseEvent(with: type, location: gridView.convert(point, to: nil), modifierFlags: modifiers,
                                  timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                  eventNumber: 0, clickCount: clicks, pressure: 1)
    }
    private static func gridCenter(_ index: Int) -> CGPoint {
        guard let layout = gridView?.collectionViewLayout as? GridLayout else { return .zero }
        let frame = layout.geometry.frame(at: index)
        return CGPoint(x: frame.midX, y: frame.midY)
    }
    private static func clickGrid(_ index: Int, _ modifiers: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        if let down = gridEvent(.leftMouseDown, gridCenter(index), modifiers, clicks: clicks) { gridView?.mouseDown(with: down) }
        if let up = gridEvent(.leftMouseUp, gridCenter(index), modifiers, clicks: clicks) { gridView?.mouseUp(with: up) }
    }

    private static func testGrid(_ samples: URL, _ work: URL) async {
        let names = (0..<48).map { String(format: "g%02d-\(id).jpg", $0) }
        let folder = makeFolder(work.appendingPathComponent("grid"), names, samples)
        let inbox = makeFolder(work.appendingPathComponent("grid-inbox"), [], samples)
        await use(inbox)
        app.gridSize = .medium
        await open(folder.appendingPathComponent(names[30]))
        _ = await waitUntil { app.pipeline.statistics.queued + app.pipeline.statistics.running == 0 }
        let decodes = app.pipeline.screenDecodeCount, contents = canvas.contents, size = canvas.frame.size
        let key = KeyShortcuts.Key.self

        check("G：進入網格", press(key.g, "g") && app.isGridVisible)
        check("進入網格：捲到並選取目前那一張", await waitUntil { gridView?.selectionIndexPaths == [IndexPath(item: 30, section: 0)] && isVisibleInGrid(30) }, "\(app.gridSelection.map { $0 })")
        check("網格：副標題", app.subtitle == String(localized: "\(1) of \(48) images selected"), app.subtitle)
        check("網格：看得到的都有縮圖", await waitUntil { gridView.map { view in !view.visibleItems().isEmpty && view.visibleItems().allSatisfy { ($0 as? GridItem)?.image != nil } } == true })
        press(key.g, "g")
        await pause(100)
        check("G：回到單張，沒有重新解碼，畫布沒有變動", !app.isGridVisible && app.pipeline.screenDecodeCount == decodes && canvas.contents === contents
              && canvas.frame.size == size && isShowing(names[30]), status)

        // 滑鼠
        press(key.g, "g")
        _ = await waitUntil { gridView != nil && isVisibleInGrid(30) }
        gridScroll?.contentView.setBoundsOrigin(.zero)
        await pause(50)
        clickGrid(1)
        check("單擊：只選那一張", app.gridSelection == [1], "\(app.gridSelection.map { $0 })")
        clickGrid(4, .shift)
        check("⇧ 加單擊：選範圍", app.gridSelection == [1, 2, 3, 4] && gridView?.selectionIndexPaths.count == 4 || app.gridSelection == [1, 2, 3, 4], "\(app.gridSelection.map { $0 })")
        clickGrid(2, .command)
        check("⌘ 加單擊：增減", app.gridSelection == [1, 3, 4], "\(app.gridSelection.map { $0 })")
        check("多選：副標題的張數", app.subtitle == String(localized: "\(3) of \(48) images selected"), app.subtitle)

        // 往外拖
        var dragged: [NSDraggingItem] = []
        var mask: NSDragOperation?
        app.startDrag = { _, items, _, source in dragged = items; mask = (source as? FileDrag) === FileDrag.shared ? .copy : nil }
        if let down = gridEvent(.leftMouseDown, gridCenter(3)) { gridView?.mouseDown(with: down) }
        if let drag = gridEvent(.leftMouseDragged, CGPoint(x: gridCenter(3).x + 20, y: gridCenter(3).y)) { gridView?.mouseDragged(with: drag) }
        check("拖選取的其中一張：整批往外拖，選取不變", dragged.count == 3 && dragged.allSatisfy { $0.item is NSURL } && mask == .copy && app.gridSelection == [1, 3, 4], "\(dragged.count)")
        app.startDrag = { _, _, _, _ in }
        clickGrid(3)
        check("按選取的其中一張後放開：只選那一張", app.gridSelection == [3])

        if let layout = gridView?.collectionViewLayout as? GridLayout {
            let last = layout.geometry.frame(at: 1)
            if let down = gridEvent(.leftMouseDown, CGPoint(x: 4, y: 4)) { gridView?.mouseDown(with: down) }
            for point in [CGPoint(x: last.midX, y: 60), CGPoint(x: last.midX, y: last.midY)] {
                if let drag = gridEvent(.leftMouseDragged, point) { gridView?.mouseDragged(with: drag) }
            }
            if let up = gridEvent(.leftMouseUp, CGPoint(x: last.midX, y: last.midY)) { gridView?.mouseUp(with: up) }
            await pause(100)
            check("從空白處拖曳：框選", app.gridSelection == [0, 1], "\(app.gridSelection.map { $0 })")
        }

        // 鍵盤
        clickGrid(1)
        press(key.right)
        check("→：移到下一張", app.gridSelection == [2] && app.index == 30, "\(app.gridSelection.map { $0 })")
        let columns = (gridView?.collectionViewLayout as? GridLayout)?.geometry.columns ?? 1
        press(key.down)
        check("↓：移到下一列", app.gridSelection == [2 + columns], "\(app.gridSelection.map { $0 }) \(columns)")
        press(key.up)
        press(key.right, "", .shift)
        press(key.right, "", .shift)
        press(key.left, "", .shift)
        check("⇧ 加方向鍵：擴充與縮回", app.gridSelection == [2, 3], "\(app.gridSelection.map { $0 })")
        press(key.end)
        check("End：最後一張，而且捲得到", await waitUntil { isVisibleInGrid(47) } && app.gridSelection == [47])
        check("⌘A：全選", press(0, "a", .command) && app.gridSelection.count == 48)
        check("Esc：取消選取", press(key.escape) && app.gridSelection.isEmpty && app.subtitle == String(localized: "\(48) images"), app.subtitle)

        // 縮圖大小
        check("⌘+：縮圖變大", press(key.equal, "+", [.command, .shift]) && app.gridSize == .large && stored("grid.size") as? Int == 3)
        press(key.equal, "=", .command)
        check("⌘+：到頭就停住", app.gridSize == .large)
        press(key.minus, "-", .command)
        press(key.minus, "-", .command)
        check("⌘-：縮圖變小並記住", app.gridSize == .small && stored("grid.size") as? Int == 1 && app.zoom == .fit)
        app.gridSize = .medium
        await pause(50)

        // 回到單張
        press(key.home)
        press(key.right)
        press(key.return)
        await DebugHarness.settle()
        check("Return：回到單張並顯示選取的那一張", !app.isGridVisible && isShowing(names[1]) && app.renameDraft == nil, status)
        press(key.g, "g")
        _ = await waitUntil { gridView != nil }
        press(key.right)
        press(key.space)
        await DebugHarness.settle()
        check("Space：回到單張並顯示選取的那一張", !app.isGridVisible && isShowing(names[2]), status)
        press(key.g, "g")
        _ = await waitUntil { gridView != nil && isVisibleInGrid(2) }
        clickGrid(5, clicks: 2)
        await DebugHarness.settle()
        check("點兩下：回到單張並顯示那一張", !app.isGridVisible && isShowing(names[5]), status)

        press(key.g, "g")
        _ = await waitUntil { gridView != nil && isVisibleInGrid(5) }
        press(key.end)
        await pause(50)
        let offset = gridScroll?.contentView.bounds.minY
        press(key.g, "g")
        await DebugHarness.settle()
        press(key.g, "g")
        await pause(150)
        check("回到單張後再進網格：捲動位置還在", (offset ?? 0) > 0 && gridScroll?.contentView.bounds.minY == offset, "\(offset ?? -1) → \(gridScroll?.contentView.bounds.minY ?? -1)")

        // 多選的檔案操作
        app.setGridSelection([0, 2, 4], anchor: 0, lead: 4)
        let chosen = [0, 2, 4].map { names[$0] }
        check("網格 ⌘D：全部複製，訊息有張數", await add() && listing(inbox) == chosen && message == String(localized: "Added \(3) images to the workspace"), "\(listing(inbox)) \(message)")
        app.setGridSelection([0, 1], anchor: 0, lead: 1)
        _ = await add()
        check("網格 ⌘D：一張已經在裡面時分開說明", listing(inbox).count == 4 && message.contains(String(localized: "\(1) already in the workspace")), message)
        _ = await undo()
        check("⌘Z：只還原那一次加入的", listing(inbox) == chosen, "\(listing(inbox))")
        _ = await undo()
        check("⌘Z：一次還原全部", listing(inbox).isEmpty)

        // 其中一張失敗
        app.setGridSelection([6, 7], anchor: 6, lead: 7)
        chmod(folder.appendingPathComponent(names[6]).path, 0)
        _ = await add()
        chmod(folder.appendingPathComponent(names[6]).path, 0o644)
        check("網格 ⌘D 部分失敗：其他張照樣加入，訊息說明", listing(inbox) == [names[7]] && message.contains(String(localized: "\(1) failed"))
              && app.toasts.first?.offersUndo == true, "\(listing(inbox)) \(message)")
        _ = await undo()

        app.setGridSelection([1, 3, 47], anchor: 1, lead: 47)
        check("網格 ⌘⌫：全部丟進垃圾桶", await run(press(51, "\u{7F}", .command)) && [1, 3, 47].allSatisfy { !exists(folder.appendingPathComponent(names[$0])) }
              && app.items.count == 45 && message == String(localized: "Moved \(3) images to the Trash"), "\(app.items.count) \(message)")
        check("⌘Z：一次放回全部並選取", await undo() && self.names == names && app.gridSelection == [1, 3, 47], "\(app.items.count) \(app.gridSelection.map { $0 })")
        check("網格 ⇧⌘D：全部搬移", await move() && listing(inbox) == [1, 3, 47].map { names[$0] } && app.items.count == 45, "\(listing(inbox))")
        check("⌘Z：全部搬回原位", await undo() && listing(inbox).isEmpty && self.names == names)
        await pause(400)
        app.setGridSelection(IndexSet(0..<20), anchor: 0, lead: 19)
        _ = await move()
        check("⌘Z（20 張）：清單的順序正確", await undo() && self.names == names, "\(self.names.count)")

        app.setGridSelection([1, 2], anchor: 1, lead: 2)
        press(8, "c", [.command, .option])
        check("網格 拷貝路徑：一行一個", app.pasteboard.string(forType: .string)?.split(separator: "\n").count == 2)
        var revealed = 0
        app.showInFinder = { revealed = $0.count }
        app.perform(.revealInFinder)
        app.showInFinder = { _ in }
        check("網格 在 Finder 顯示：所有選取的", revealed == 2)
        app.perform(.rename)
        check("網格 改名：選取好幾張時不執行", app.renameDraft == nil)
        clickGrid(2)
        app.perform(.rename)
        check("網格 改名：只選一張時是那一張", app.renameDraft?.item.name == names[2])
        app.renameDraft = nil
        _ = await waitUntil { window?.attachedSheet == nil }

        // 面板與網格並存；清單變動時選取跟著檔案
        app.setPanel(.workspace)
        await pause(100)
        check("面板開著時網格還在", app.isGridVisible && gridView != nil)
        app.setPanel(nil)
        app.setGridSelection([3], anchor: 3, lead: 3)
        try? manager.removeItem(at: folder.appendingPathComponent(names[0]))
        check("外部變動：選取跟著同一張", await waitUntil(timeout: 1.5) { app.items.count == 47 } && app.selectedItems.map(\.name) == [names[3]], "\(app.selectedItems.map(\.name))")
        await open(samples.appendingPathComponent("naming/img1.png"))
        check("網格開著時從外面開檔：回到單張", !app.isGridVisible && isShowing("img1.png"), status)

        // 縮圖列往外拖
        dragged = []
        app.startDrag = { _, items, _, _ in dragged = items }
        if let strip = find(FilmstripScrollView.self)?.documentView as? NSCollectionView, let window,
           let first = strip.visibleItems().compactMap({ $0 as? FilmstripItem }).first(where: \.isCurrent) {
            let center = strip.convert(CGPoint(x: first.view.frame.midX, y: first.view.frame.midY), to: nil)
            for (type, x) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 10)] {
                guard let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: center.x + x, y: center.y), modifierFlags: [], timestamp: 0,
                                                     windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                if type == .leftMouseDown { strip.mouseDown(with: event) } else { strip.mouseDragged(with: event) }
            }
        }
        check("縮圖列：可以往外拖", (dragged.first?.item as? NSURL)?.lastPathComponent == "img1.png", "\(dragged.count)")
        app.startDrag = { _, _, _, _ in }
    }

    private static func testLargeGrid(_ samples: URL, _ work: URL) async {
        let folder = work.appendingPathComponent("grid-10000", isDirectory: true)
        await fill(folder, with: samples.appendingPathComponent("basic/small_64x48.png"), count: 10_000)
        await open(folder.appendingPathComponent("05000.png"))
        app.perform(.toggleGrid)
        check("1 萬張的網格：捲到目前那一張", await waitUntil { gridView != nil && isVisibleInGrid(5000) })
        await pause(300)
        let created = gridView.map { $0.subviews.count } ?? 0
        check("1 萬張的網格：只建立看得到的項目", created > 0 && created < 300, "\(created)")
        app.perform(.clearSelection)
        app.perform(.toggleGrid)
    }
}
#endif
