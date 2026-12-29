#if DEBUG
import AppKit

/// 設定視窗、全螢幕的外觀、面板控制項的寬度，以及游標與倍率。
///
/// App 在背景時系統一律說沒有主要視窗，所以「設定視窗在最前面」是把 `AppState.keyWindow` 換成替身。
extension SelfTest {
    private static let id = String(UUID().uuidString.prefix(8))
    private static let manager = FileManager.default

    static func testSettings(_ samples: URL, _ work: URL) async {
        app.setPanel(nil)
        app.setEditPanel(false)
        app.toasts = []
        await testCursor(samples, work)
        await testSettingsWindow()
        await testLanguage(samples, work)
        await testAdvanceSetting(samples, work)
        await testSettingsInFront(samples, work)
        await testFullScreenLook(samples)
        await testControlWidths(samples, work)
        app.setPanel(nil)
        app.setEditPanel(false)
        app.setWorkspace(nil)
    }

    /// 最後一步：設定視窗還開著就關閉主視窗，App 要結束。`Scripts/selftest.sh` 在 App 結束後檢查歷史與匯出都寫完。
    static func openSettingsBeforeClosing(_ samples: URL) async {
        await openSettings()
        check("關閉主視窗之前：設定視窗開著，匯出還在進行", app.settingsWindow?.isVisible == true && window?.isVisible == true && app.pendingExports == 1)
        // 離結束不到半秒，要靠結束前的寫入才會在檔案裡。
        app.history.record(samples.appendingPathComponent("written-at-quit.png"), isFolder: false)
    }

    // MARK: 工具

    private static func listing(_ folder: URL) -> [String] { ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }

    /// 樣本的複本，檔名帶有 `id`。
    private static func makeFolder(_ work: URL, _ name: String, _ files: [(URL, String)] = []) -> URL {
        let folder = work.appendingPathComponent(name, isDirectory: true)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        for (source, name) in files { try? manager.copyItem(at: source, to: folder.appendingPathComponent(name)) }
        return folder
    }

    private static func views<T: NSView>(_ type: T.Type, in view: NSView?) -> [T] {
        guard let view else { return [] }
        return (view as? T).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    private static func openSettings() async {
        press(43, ",", .command)
        _ = await waitUntil { app.settingsWindow?.isVisible == true && settingsControls.count >= 2 }
    }

    /// 設定視窗裡可以用鍵盤移到的控制項，由上往下。SwiftUI 的控制項不是 `NSControl`，只找得到代表它們的檢視。
    private static var settingsControls: [NSView] {
        func proxies(_ view: NSView?) -> [NSView] {
            (view?.subviews ?? []).flatMap { (String(describing: type(of: $0)) == "KeyViewProxy" ? [$0] : []) + proxies($0) }
        }
        return proxies(app.settingsWindow?.contentView).sorted {
            $0.convert(CGPoint.zero, to: nil).y > $1.convert(CGPoint.zero, to: nil).y
        }
    }

    /// 送出完整的滑鼠單擊，由視窗決定誰收到。
    private static func click(_ point: CGPoint, in window: NSWindow?) async {
        func event(_ type: NSEvent.EventType) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        }
        // SwiftUI 的按鈕按下之後會自己從事件佇列等放開，所以放開要先排進佇列。
        if let up = event(.leftMouseUp) { NSApp.postEvent(up, atStart: false) }
        if let down = event(.leftMouseDown) { window?.sendEvent(down) }
        await pause(50)
    }

    private static func click(_ view: NSView?) async {
        guard let view else { return }
        await click(view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil), in: view.window)
    }

    /// 執行 `action` 打開選單，看過內容就關掉。
    private static func menu(_ action: () async -> Void) async -> NSMenu? {
        let spy = MenuSpy()
        await action()
        _ = await waitUntil(timeout: 3) { spy.menu != nil }
        // 選單開著時主執行緒停在它自己的事件迴圈裡。取消之後還要有一個事件，迴圈才會醒來結束。
        let isClosed = await waitUntil(timeout: 3) {
            guard RunLoop.main.currentMode == .eventTracking else { return true }
            spy.menu?.cancelTrackingWithoutAnimation()
            NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                               subtype: 0, data1: 0, data2: 0).map { NSApp.postEvent($0, atStart: false) }
            return false
        }
        if !isClosed { check("選單：關得掉", false) }
        return spy.menu
    }

    private static func languageMenu() async -> NSMenu? { await menu { await click(settingsControls.first) } }

    /// 「立即重新啟動」不在鍵盤可以移到的控制項裡，用排版的位置：下緣往上是留白 20、核取方塊 17、間隔 20，再來是按鈕。
    private static func clickRestart() async { await click(CGPoint(x: 60, y: 69), in: app.settingsWindow) }

    /// 在語言選單選一項。
    private static func chooseLanguage(_ title: String) async {
        guard let menu = await languageMenu(), let index = menu.items.firstIndex(where: { $0.title == title }) else {
            return check("語言選單：有「\(title)」", false)
        }
        menu.performActionForItem(at: index)
        await pause(100)
    }

    /// 工作空間分頁標題選單裡的開關。
    private static func advanceItem() async -> (menu: NSMenu, index: Int)? {
        guard let content = window?.contentView, let tabs = views(FittingSegmentedControl.self, in: content).first else { return nil }
        // 標題在分頁按鈕的下面一行，靠左。
        let frame = tabs.convert(tabs.bounds, to: nil)
        guard let menu = await menu({ await click(CGPoint(x: frame.minX + 30, y: frame.minY - 24), in: window) }),
              let index = menu.items.firstIndex(where: { $0.title == String(localized: "Go to Next Image After Adding") }) else { return nil }
        return (menu, index)
    }

    /// 設定視窗現在的樣子。
    private static func settingsPicture() -> Data? {
        guard let view = app.settingsWindow?.contentView, let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        return bitmap.tiffRepresentation
    }

    private static func storedLanguage() -> [String]? {
        UserDefaults.standard.persistentDomain(forName: AppEnvironment.defaultsDomain)?["AppleLanguages"] as? [String]
    }

    // MARK: 游標與倍率

    /// 平移到一半圖片換掉或不見時，手掌游標要還原。
    private static func testCursor(_ samples: URL, _ work: URL) async {
        let photo = samples.appendingPathComponent("basic/photo_3000x2000.jpg")
        let folder = makeFolder(work, "cursor", [(photo, "c1-\(id).jpg")]), file = folder.appendingPathComponent("c1-\(id).jpg")
        let changes: [(String, URL, () -> Void)] = [
            ("換圖", photo, { app.perform(.next) }),
            ("圖片不見了", file, { try? manager.removeItem(at: file) }),
        ]
        for (name, url, change) in changes {
            await open(url)
            press(KeyShortcuts.Key.two)
            let middle = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), before = NSCursor.current, shown = app.displayed?.item
            mouse(.leftMouseDown, at: middle)
            check("平移：游標是握住的手", NSCursor.current === NSCursor.closedHand)
            change()
            check("平移途中\(name)：游標還原", await waitUntil(timeout: 3) { app.displayed?.item != shown && NSCursor.current === before }, "\(NSCursor.current) \(status)")
            mouse(.leftMouseUp, at: middle)
            check("平移途中\(name)：之後放開滑鼠也沒有影響", NSCursor.current === before)
        }
        check("沒有圖片：倍率是空的", app.current == nil && app.scaleText.isEmpty, app.scaleText)
        await open(photo)
        check("有圖片：倍率是百分比", app.scaleText.contains("%"), app.scaleText)
    }

    // MARK: 設定視窗

    private static func testSettingsWindow() async {
        check("⌘,：打開設定視窗", await after(press(43, ",", .command)) { app.settingsWindow?.isVisible == true && settingsControls.count == 2 },
              "\(settingsControls.count) 個控制項")
        guard let settings = app.settingsWindow else { return }
        func count() -> Int { NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) && $0 !== window }.count }
        check("設定視窗：不能調整大小", !settings.styleMask.contains(.resizable) && settings !== window)
        press(43, ",", .command)
        await pause(200)
        check("⌘, 再按一次：還是同一個視窗", count() == 1 && app.settingsWindow === settings, "\(count())")
        let left = settingsControls.compactMap { $0.convert($0.bounds, to: nil).minX }
        check("設定視窗：控制項靠左，沒有超出視窗", left.last == 20 && settingsControls.allSatisfy { $0.convert($0.bounds, to: nil).maxX <= settings.frame.width - 20 }, "\(left)")
    }

    private static func testLanguage(_ samples: URL, _ work: URL) async {
        await open(samples.appendingPathComponent("naming/img1.png"))
        let atLaunch = app.language.atLaunch, height = app.settingsWindow?.frame.height ?? 0
        let system = String(localized: "Follow System")
        let titles = await languageMenu()?.items.filter { !$0.isSeparatorItem }.map(\.title)
        check("語言選單：五個選項", titles == [system, "English", "繁體中文", "简体中文", "日本語"], "\(titles ?? [])")
        check("語言：一開始沒有「重新啟動」", !app.language.needsRestart && settingsControls.count == 2)

        await chooseLanguage("日本語")
        check("選日文：寫進設定", storedLanguage() == ["ja"] && app.language.current == .japanese, "\(storedLanguage() ?? [])")
        check("選日文：沒有寫進正式的設定", (Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) })?["AppleLanguages"] == nil)
        // 說明是文字，看不到控制項，用視窗變高來確認。
        check("選日文：出現說明與按鈕", await waitUntil { (app.settingsWindow?.frame.height ?? 0) > height + 30 },
              "\(height) → \(app.settingsWindow?.frame.height ?? 0)")

        let relaunch = app.relaunch
        var asked: [String?] = []
        app.relaunch = { asked.append($0) }
        await clickRestart()
        check("立即重新啟動：帶著目前這張圖", await waitUntil(timeout: 2) { asked.count == 1 } && asked == [app.displayed?.item.path] && isShowing("img1.png"), "\(asked)")
        await open(makeFolder(work, "settings-empty"))
        await clickRestart()
        check("立即重新啟動（沒有圖）：不帶路徑", await waitUntil(timeout: 2) { asked.count == 2 } && asked.last == .some(nil), "\(asked)")

        await open(samples.appendingPathComponent("naming/img1.png"))
        app.perform(.rename)
        _ = await waitUntil { window?.attachedSheet != nil }
        app.restart()
        check("重新啟動：主視窗上的對話框先取消", await waitUntil(timeout: 3) { asked.count == 3 } && window?.attachedSheet == nil && app.renameDraft == nil)
        app.relaunch = relaunch

        await chooseLanguage(atLaunch?.nativeName ?? system)
        check("選回啟動時的語言：說明消失", await waitUntil { settingsControls.count == 2 && abs((app.settingsWindow?.frame.height ?? 0) - height) < 3 } && !app.language.needsRestart, "\(height) \(app.settingsWindow?.frame.height ?? 0) \(settingsControls.count)")
        await chooseLanguage("English")
        await chooseLanguage(system)
        check("選跟隨系統：設定裡不留下語言", storedLanguage() == nil && app.language.current == nil, "\(storedLanguage() ?? [])")
        app.language.choose(atLaunch)
    }

    private static func testAdvanceSetting(_ samples: URL, _ work: URL) async {
        let photo = samples.appendingPathComponent("orientation/o1.jpg")
        let folder = makeFolder(work, "advance", (1...4).map { (photo, "s\($0)-\(id).jpg") }), inbox = makeFolder(work, "advance-inbox")
        await open(folder.appendingPathComponent("s1-\(id).jpg"))
        app.setWorkspace(inbox)
        app.setPanel(.workspace)
        await pause(300)
        let off = settingsPicture()
        check("加入後跳到下一張：預設關，兩邊都是", await advanceItem().map { $0.menu.items[$0.index].state == .off } == true && !app.settings.advancesAfterAdding)

        await click(settingsControls.last)
        check("設定視窗打開「加入後跳到下一張」：側邊面板的選單跟著勾選", await waitUntil(timeout: 2) { app.settings.advancesAfterAdding })
        let item = await advanceItem()
        check("側邊面板的選單：已勾選", item.map { $0.menu.items[$0.index].state == .on } == true)
        check("設定視窗：核取方塊有變", await waitUntil(timeout: 2) { settingsPicture() != off })
        press(2, "d", .command)
        await app.fileTask?.value
        await DebugHarness.settle()
        check("設定打開：加入後到下一張", listing(inbox) == ["s1-\(id).jpg"] && isShowing("s2-\(id).jpg"), "\(listing(inbox)) \(status)")

        if let item { item.menu.performActionForItem(at: item.index) }
        check("側邊面板的選單取消勾選：設定跟著變", await waitUntil(timeout: 2) { !app.settings.advancesAfterAdding })
        check("側邊面板的選單取消勾選：設定視窗的核取方塊也取消", await waitUntil(timeout: 2) { settingsPicture() == off })
        press(2, "d", .command)
        await app.fileTask?.value
        await DebugHarness.settle()
        check("設定關閉：加入後停在同一張", listing(inbox).count == 2 && isShowing("s2-\(id).jpg"), "\(listing(inbox)) \(status)")
        app.setPanel(nil)
    }

    /// 設定視窗在最前面：檢視類的指令照常，會動到檔案的不執行。
    private static func testSettingsInFront(_ samples: URL, _ work: URL) async {
        let photo = samples.appendingPathComponent("orientation/o1.jpg"), names = (1...3).map { "f\($0)-\(id).jpg" }
        let folder = makeFolder(work, "front", names.map { (photo, $0) }), inbox = makeFolder(work, "front-inbox")
        app.setWorkspace(inbox)
        await open(folder.appendingPathComponent(names[0]))
        // 先留下一筆可以還原、一筆可以重做的變更。
        for _ in 0..<2 {
            press(2, "d", .command)
            await app.fileTask?.value
            app.perform(.next)
            await DebugHarness.settle()
        }
        app.perform(.undo)
        await app.fileTask?.value
        await DebugHarness.settle()
        let added = listing(inbox)
        check("設定視窗在前面（準備）：有可以還原與重做的變更", added == [names[0]] && app.undoManager.canUndo && app.undoManager.canRedo, "\(added)")
        app.toasts = []
        // 自動更新列出的清單先穩定下來。
        await pause(300)

        let settings = app.settingsWindow, keyWindow = app.keyWindow
        app.keyWindow = { settings }
        defer { app.keyWindow = keyWindow }
        var asked = 0
        app.runSavePanel = { _, _, done in asked += 1; done(nil) }
        defer { app.runSavePanel = { _, _, done in done(nil) } }
        app.pasteboard.clearContents()
        app.pasteboard.writeObjects([samples.appendingPathComponent("basic/small_64x48.png") as NSURL])
        let before = status, number = app.openNumber

        for (name, key, characters) in [("→", KeyShortcuts.Key.right, ""), ("Space", KeyShortcuts.Key.space, " "),
                                        ("Return", KeyShortcuts.Key.return, "\r"), ("G", KeyShortcuts.Key.g, "g")] {
            check("設定視窗在前面：\(name) 不作用", !press(key, characters, in: settings) && status == before && !app.isGridVisible
                  && app.renameDraft == nil && window?.attachedSheet == nil, status)
        }
        let files: [(String, UInt16, String, NSEvent.ModifierFlags)] = [
            ("⌘⌫", 51, "\u{8}", .command), ("⌘D", 2, "d", .command), ("⇧⌘D", 2, "D", [.command, .shift]), ("⌘E", 14, "e", .command),
            ("⇧⌘S", 1, "S", [.command, .shift]), ("⌘Z", 6, "z", .command), ("⇧⌘Z", 6, "Z", [.command, .shift]),
            ("⌘X", 7, "x", .command), ("⌘V", 9, "v", .command),
        ]
        for (name, key, characters, modifiers) in files {
            press(key, characters, modifiers, in: settings)
            await app.fileTask?.value
            await DebugHarness.settle()
            check("設定視窗在前面：\(name) 不動檔案、清單與訊息", listing(folder) == names && listing(inbox) == added && status == before && app.toasts.isEmpty
                  && app.openNumber == number && app.pendingExports == 0 && asked == 0, "\(listing(folder)) \(listing(inbox)) \(status)")
        }
        app.perform(.rename)
        check("設定視窗在前面：選單的重新命名不作用", app.renameDraft == nil && window?.attachedSheet == nil)

        let scale = app.scale
        check("設定視窗在前面：⌘+ 照常放大", press(24, "+", [.command, .shift], in: settings) && app.scale > scale, status)
        let larger = app.scale
        check("設定視窗在前面：⌘= 也是", press(KeyShortcuts.Key.equal, "=", .command, in: settings) && app.scale > larger, status)
        check("設定視窗在前面：⌘2 照常切換側邊面板", press(19, "2", .command, in: settings) && app.isPanelVisible)
        app.setPanel(nil)

        // 背景的 App 沒有主要視窗，選單找不到對象，所以分開檢查選單項目與視窗的動作。
        let close = allItems(NSApp.mainMenu).filter { $0.keyEquivalent == "w" && $0.keyEquivalentModifierMask == .command }
        check("⌘W：關閉最前面的視窗", close.count == 1 && close.first?.action == #selector(NSWindow.performClose(_:)) && close.first?.target == nil)
        let onClose = app.windowController.onClose
        var closed = 0
        app.windowController.onClose = { closed += 1 }
        settings?.performClose(nil)
        await pause(300)
        check("關閉設定視窗：主視窗與 App 還在", settings?.isVisible != true && window?.isVisible == true && closed == 0)
        app.windowController.onClose = onClose

        app.keyWindow = keyWindow
        app.perform(.undo)
        await app.fileTask?.value
        check("回到主視窗：⌘Z 又能用", listing(inbox).isEmpty, "\(listing(inbox))")
        app.setWorkspace(nil)
        app.setZoom(.fit)
    }

    // MARK: 全螢幕的外觀

    private static func testFullScreenLook(_ samples: URL) async {
        await open(samples.appendingPathComponent("basic/photo_3000x2000.jpg"))
        app.setPanel(.folders)
        app.setEditPanel(true)
        await pause(300)
        let original = app.baseAppearance
        defer { app.baseAppearance = original }
        func parts() -> [(String, NSView?)] {
            let content = window?.contentView, materials = views(NSVisualEffectView.self, in: content).filter { $0.material == .sidebar }
            return [("視窗", content?.superview), ("內容", content), ("縮圖列", find(FilmstripScrollView.self)), ("畫布", canvas)]
                + materials.enumerated().map { ("面板 \($0.offset + 1)", $0.element) }
        }
        func looks() -> [String: Bool] {
            Dictionary(parts().map { ($0.0, $0.1?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua) }, uniquingKeysWith: { a, _ in a })
        }
        for (name, isDark) in [("淺色", false), ("深色", true)] {
            let (this, other) = (NSAppearance(named: isDark ? .darkAqua : .aqua), NSAppearance(named: isDark ? .aqua : .darkAqua))
            func all(_ dark: Bool, black: Bool? = nil) async -> Bool {
                await waitUntil(timeout: 2) { canvas.isBlack == (black ?? canvas.isBlack) && looks().count == 6 && looks().values.allSatisfy { $0 == dark } }
            }
            app.baseAppearance = this
            check("系統是\(name)：平常跟著系統", await all(isDark), "\(looks())")
            app.isFullScreen = true
            check("系統是\(name)：全螢幕時每一部分都是深色，背景是黑色", await all(true, black: true), "\(looks())")
            app.isFullScreen = false
            check("系統是\(name)：離開全螢幕後回到系統的外觀", await all(isDark, black: false), "\(looks())")
            app.isFullScreen = true
            app.baseAppearance = other
            await pause(100)
            check("系統是\(name)：全螢幕中換系統的外觀，仍是深色", await all(true), "\(looks())")
            app.isFullScreen = false
            check("系統是\(name)：換了之後離開全螢幕，是新的外觀", await all(!isDark), "\(looks())")
        }
        app.baseAppearance = nil
        check("外觀：平常沒有指定，由系統決定", NSApp.appearance == nil)
    }

    // MARK: 控制項的寬度

    private static func testControlWidths(_ samples: URL, _ work: URL) async {
        app.setPanel(.history)
        app.setEditPanel(true)
        await pause(200)
        let segments = views(FittingSegmentedControl.self, in: window?.contentView).sorted { $0.convert(CGPoint.zero, to: nil).x < $1.convert(CGPoint.zero, to: nil).x }
        func isEqual(_ control: NSSegmentedControl) -> Bool {
            control.segmentCount == 3 && control.segmentDistribution == .fillEqually && (0..<3).allSatisfy { control.width(forSegment: $0) == 0 }
        }
        guard segments.count == 3 else { return check("面板：三個分段按鈕", false, "\(segments.count)") }
        // 編輯面板的兩個由上而下是標記的大小、輸出尺寸。
        let tabs = segments[0], editing = segments[1...].sorted { $0.convert(CGPoint.zero, to: nil).y > $1.convert(CGPoint.zero, to: nil).y }
        let sizes = editing[1]
        check("標記的大小：和輸出尺寸一樣寬、三格等寬", near(editing[0].frame.width, sizes.frame.width, 0.5) && isEqual(editing[0]) && editing[0].selectedSegment == 1,
              "\(editing[0].frame.width)")
        // 面板寬 300，右邊 1 是分隔線，左右各留 12。
        let expected = Layout.panelWidth - 1 - 24
        check("側邊面板的分頁：滿寬、三格等寬", near(tabs.frame.width, expected, 0.5) && isEqual(tabs), "\(tabs.frame.width) 應為 \(expected)")
        check("側邊面板的分頁：選到目前這一頁", tabs.selectedSegment == 2)
        tabs.selectedSegment = 1
        tabs.sendAction(tabs.action, to: tabs.target)
        check("側邊面板的分頁：按了會切換", app.panelTab == .folders)

        let content = (sizes.enclosingScrollView?.contentSize.width ?? 0) - 32
        check("輸出尺寸：和面板內容一樣寬、三格等寬", near(sizes.frame.width, content, 0.5) && isEqual(sizes) && content > 200, "\(sizes.frame.width) 應為 \(content)")
        check("輸出尺寸：用小的控制項", sizes.controlSize == .small && sizes.font?.pointSize == NSFont.systemFontSize(for: .small), "\(sizes.controlSize.rawValue) \(sizes.font?.pointSize ?? 0)")
        guard let menu = views(NSPopUpButton.self, in: sizes.enclosingScrollView).first else { return check("格式選單：在面板裡", false) }
        check("格式選單：和面板內容一樣寬", near(menu.frame.width, content, 0.5) && near(menu.convert(CGPoint.zero, to: nil).x, sizes.convert(CGPoint.zero, to: nil).x, 0.5),
              "\(menu.frame.width) 應為 \(content)")
        let titles = menu.itemArray.filter { !$0.isSeparatorItem }.map(\.title)
        check("格式選單：選項", titles == [String(localized: "Same as Original")] + OutputFormat.writable.map(\.name), "\(titles)")
        if let index = menu.itemArray.firstIndex(where: { $0.title == OutputFormat.png.name }) {
            menu.selectItem(at: index)
            menu.sendAction(menu.action, to: menu.target)
            check("格式選單：選了會套用", app.editSettings.format == .format(.png))
            app.editSettings.format = .original
            check("格式選單：設定改了跟著變", await waitUntil(timeout: 2) { menu.titleOfSelectedItem == String(localized: "Same as Original") })
        }

        // 比現在的語言更長的文字
        let long = FittingSegmentedControl()
        long.segmentDistribution = .fillEqually
        long.controlSize = .small
        long.setTitles(["オリジナル寸法", "長辺を指定", "パーセント"])
        long.setFrameSize(CGSize(width: 247, height: 20))
        check("分段按鈕：文字太長時縮小字級，不變寬", (long.font?.pointSize ?? 0) < NSFont.systemFontSize(for: .small) && long.fittingSize.width <= 247,
              "\(long.font?.pointSize ?? 0) \(long.fittingSize)")
        app.setEditPanel(false)
        app.setPanel(nil)
    }
}

/// 記下打開的選單。SwiftUI 的選單要到打開時才建立內容，只有這樣看得到真正的選項。
@MainActor
private final class MenuSpy: NSObject {
    private(set) var menu: NSMenu?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(opened), name: NSMenu.didBeginTrackingNotification, object: nil)
    }

    @objc private func opened(_ notification: Notification) { menu = notification.object as? NSMenu }
}
#endif
