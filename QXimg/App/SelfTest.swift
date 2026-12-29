#if DEBUG
import AppKit

/// 除錯版專用的自我測試：在真正的 App 裡，用程式把主要流程跑一遍並檢查結果。
///
/// 由 `Scripts/selftest.sh` 啟動。它會用 Finder「打開方式」的同一套機制把 `basic/small_64x48.png` 交給 App，
/// 另外用 `--open` 指定 `basic/photo_3000x2000.jpg`。樣本由 `Scripts/make-test-samples.sh` 產生。
/// 只在 `--selftest-work` 指定的資料夾裡寫檔。剪貼簿、Finder、對話框與視窗焦點都由 `DebugHarness` 換成替身。
/// 丟進垃圾桶的檔案名稱含有 UUID，結束時會放回或清掉。
///
/// 按鍵、滑鼠與滾輪都用合成的事件，走使用者操作時的同一條路徑。
@MainActor
enum SelfTest {
    private static var passed = 0
    private static var failed = 0
    static var canvas: ImageCanvasView!
    static var app: AppState { AppState.shared }
    static var window: NSWindow? { app.windowController.window }

    // MARK: - 工具

    static func check(_ name: String, _ condition: Bool, _ detail: @autoclosure () -> String = "") {
        if condition {
            passed += 1
            DebugHarness.log("PASS  \(name)")
        } else {
            failed += 1
            DebugHarness.log("FAIL  \(name)  \(detail())")
        }
    }

    static func waitUntil(timeout: Double = 6, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    /// 做了某件事之後等結果。
    static func after(_ action: Bool, timeout: Double = 6, _ condition: () -> Bool) async -> Bool {
        action ? await waitUntil(timeout: timeout, condition) : false
    }

    static func pause(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    /// 按一個鍵：先給單鍵快捷鍵，沒有處理才給主選單，和使用者按鍵時的順序相同。回傳有沒有被處理。
    @discardableResult
    static func press(_ key: UInt16, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = [], in target: NSWindow? = nil) -> Bool {
        guard let event = DebugHarness.keyEvent(characters, keyCode: key, modifiers: modifiers, window: target ?? window) else { return false }
        if KeyShortcuts.handle(event) { return true }
        guard modifiers.contains(.command) else { return false }
        // 選單比對的是鍵盤配置翻譯出來的字元，用系統層的事件產生，才和真的按鍵一樣。只交給自己的選單，不送進系統。
        guard let source = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true) else { return false }
        source.flags = CGEventFlags(rawValue: UInt64(modifiers.rawValue))
        guard let real = NSEvent(cgEvent: source) else { return false }
        return NSApp.mainMenu?.performKeyEquivalent(with: real) == true
    }

    /// ⌘Z 與 ⇧⌘Z，等檔案工作與畫面都結束。
    @discardableResult static func undo() async -> Bool { await finishWork(after: press(6, "z", .command)) }
    @discardableResult static func redo() async -> Bool { await finishWork(after: press(6, "Z", [.command, .shift])) }
    private static func finishWork(after handled: Bool) async -> Bool {
        await app.fileTask?.value
        await DebugHarness.settle()
        return handled
    }

    static func open(_ urls: URL...) async {
        app.open(urls: urls)
        await DebugHarness.settle()
    }

    static var names: [String] { app.items.map(\.name) }
    static var status: String {
        "index=\(app.index ?? -1)/\(app.items.count) current=\(app.current?.name ?? "nil") displayed=\(app.displayed?.item.name ?? "nil") zoom=\(app.zoom) scale=\(app.scale) toasts=\(app.toasts.map(\.message))"
    }

    static func isShowing(_ name: String) -> Bool {
        app.current?.name == name && app.displayed?.item.name == name && canvas.contents === app.displayed?.image.image
    }

    static func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.001) -> Bool { abs(a - b) <= tolerance }

    /// 圖層內容裡某一點的顏色，(0, 0) 是左上角，(1, 1) 是右下角。
    private static func color(_ x: Double, _ y: Double) -> [Int] {
        guard let image = canvas.contents else { return [] }
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            let px = (Double(image.width) * x).rounded(.down), py = (Double(image.height) * (1 - y)).rounded(.down)
            context?.draw(image, in: CGRect(x: -px, y: -py, width: Double(image.width), height: Double(image.height)))
        }
        return bytes.prefix(3).map(Int.init)
    }

    private static func isClose(_ a: [Int], _ b: [Int]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 40 } }

    /// 畫布上某一點底下是圖片的哪個位置（0 到 1）。
    private static func imagePoint(at location: CGPoint) -> CGPoint {
        guard let geometry = canvas.geometry else { return .zero }
        let origin = canvas.clipView.bounds.origin
        return CGPoint(x: (origin.x + location.x / canvas.scale) / geometry.documentSize.width,
                       y: (origin.y + location.y / canvas.scale) / geometry.documentSize.height)
    }
    private static var middle: CGPoint { CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY) }
    private static func isSamePoint(_ a: CGPoint, _ b: CGPoint, _ tolerance: Double = 0.002) -> Bool {
        near(a.x, b.x, tolerance) && near(a.y, b.y, tolerance)
    }

    /// 送出滑鼠事件給那個位置最上層的檢視，浮在上面的東西擋住畫布的話就會測出來。
    static func mouse(_ type: NSEvent.EventType, at point: CGPoint, clicks: Int = 1, time: Double = 0, modifiers: NSEvent.ModifierFlags = []) {
        let location = canvas.convert(point, to: nil)
        guard let window, let event = NSEvent.mouseEvent(
            with: type, location: location, modifierFlags: modifiers, timestamp: ProcessInfo.processInfo.systemUptime + time,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1),
            let root = window.contentView?.superview else { return }
        // 按下之後的事件都送給收到按下的那個檢視。
        if type == .leftMouseDown { mouseTarget = root.hitTest(root.convert(location, from: nil)) }
        switch type {
        case .leftMouseDown: mouseTarget?.mouseDown(with: event)
        case .leftMouseDragged: mouseTarget?.mouseDragged(with: event)
        default: mouseTarget?.mouseUp(with: event)
        }
    }
    private static var mouseTarget: NSView?

    /// `phase` 是 nil 時是一般的滑鼠滾輪。
    static func scroll(x: Int32 = 0, y: Int32 = 0, phase: Int64? = nil, command: Bool = false) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: phase == nil ? .line : .pixel, wheelCount: 2,
                                  wheel1: y, wheel2: x, wheel3: 0) else { return }
        if let phase { event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase) }
        event.flags = command ? .maskCommand : []
        if let event = NSEvent(cgEvent: event) { canvas.scrollView.scrollWheel(with: event) }
    }

    static func find<T: NSView>(_ type: T.Type, in view: NSView? = window?.contentView) -> T? {
        guard let view else { return nil }
        return (view as? T) ?? view.subviews.lazy.compactMap { find(type, in: $0) }.first
    }

    /// 在背景把 `file` 用硬連結做成很多個檔案。
    @concurrent static func fill(_ folder: URL, with file: URL, count: Int) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<count {
            try? FileManager.default.linkItem(at: file, to: folder.appendingPathComponent(String(format: "%05d.", index) + file.pathExtension))
        }
    }

    // MARK: - 主流程

    static func run(samples: URL, work: URL, opened: [URL]) async {
        // 背景 App 一段時間後計時器會被系統放慢，動畫與等待的時間就不準。
        let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "自我測試")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        let manager = FileManager.default
        try? manager.removeItem(at: work)
        try? manager.createDirectory(at: work, withIntermediateDirectories: true)
        app.didTrash = { trashedFiles.insert($0.trashed) }

        check("視窗：已經出現", await waitUntil { window?.isVisible == true })
        guard let found = UIBench.findCanvas() else {
            check("畫布：在視窗裡", false)
            return finish()
        }
        canvas = found
        check("從 Finder 啟動：顯示那張圖", await waitUntil { isShowing("small_64x48.png") && !app.isOpening }, status)
        check("從 Finder 啟動：清單是同一個資料夾的圖片", app.items.count == 8, status)
        if let window { testWindow(window) }

        /// 複製一份樣本，測試可以任意改動。
        func copy(_ folder: String, as name: String) -> URL {
            let target = work.appendingPathComponent(name, isDirectory: true)
            try? manager.copyItem(at: samples.appendingPathComponent(folder), to: target)
            return target
        }
        await testOpening(samples, work, opened)
        await testNavigation(samples, work)
        await testZoom(samples)
        await testGestures(samples)
        await testAnimation(samples)
        await testWatching(copy("naming", as: "watched"), samples)
        await testRename(copy("naming", as: "rename"))
        await testTrash(copy("naming", as: "trash"))
        await testClipboard(samples)
        await testInterface(samples, work)
        await testWorkspaceFeatures(samples, work)
        await testEditing(samples, work)
        await testMarkup(samples, work)
        await testMarkupText(samples, work)
        await testMarkupLeaving(samples, work)
        await testMarkupCopy(samples, work)
        await testSettings(samples, work)
        check("不出現空白：整個過程圖層內容沒有被清掉過", canvas.blankCount == 0, "\(canvas.blankCount)")
        await exportBeforeQuitting(samples, work)
        await openSettingsBeforeClosing(samples)
        // 真的關一次：放棄標記，匯出做完之後 App 結束。
        await markBeforeClosing()
        finish()
    }

    /// 測試期間每一個丟進垃圾桶的檔案。結束時還在的全部清掉。
    static var trashedFiles: Set<URL> = []

    private static func finish() {
        dropBoard.releaseGlobally()
        let left = trashedFiles.filter { FileManager.default.fileExists(atPath: $0.path) }
        for url in left { try? FileManager.default.removeItem(at: url) }
        check("垃圾桶：測試檔全部清掉", trashedFiles.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) }, "\(trashedFiles)")
        DebugHarness.log("SELFTEST \(passed) passed, \(failed) failed")
    }

    private static func testWindow(_ window: NSWindow) {
        let content = window.contentLayoutRect.size
        check("視窗：不小於最小尺寸",
              content.width >= Layout.minContentSize.width && content.height >= Layout.minContentSize.height, "\(content)")
        let limit = window.contentMinSize
        check("視窗：使用者不能縮得比最小尺寸更小",
              limit.width >= Layout.minContentSize.width && limit.height >= Layout.minContentSize.height, "\(limit)")
        check("視窗：可以調整大小", window.styleMask.contains(.resizable))
        if let screen = window.screen?.visibleFrame {
            let expected = WindowController.defaultFrame(in: screen, minimum: .zero)
            check("視窗：第一次啟動佔螢幕七成並置中", abs(window.frame.minX - expected.minX) <= 1
                  && abs(window.frame.minY - expected.minY) <= 1
                  && abs(window.frame.width - expected.width) <= 1
                  && abs(window.frame.height - expected.height) <= 1, "\(window.frame) 應為 \(expected)")
        }
        testWindowMemory(window)
    }

    /// 移動視窗後，設定要寫進隔離的位置，而且下次啟動擺得回來。
    private static func testWindowMemory(_ window: NSWindow) {
        let original = window.frame
        let moved = CGRect(x: original.minX + 30, y: original.minY + 20,
                           width: original.width - 100, height: original.height - 60)
        window.setFrame(moved, display: true)
        let stored = AppEnvironment.defaults.string(forKey: WindowController.frameKey)
        check("視窗：記住位置與大小", stored == NSStringFromRect(moved), "\(stored ?? "nil") 應為 \(moved)")

        let another = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 400),
                               styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        another.isReleasedWhenClosed = false
        let controller = WindowController()
        controller.attach(another)
        check("視窗：下次啟動回到上次的位置與大小", another.frame == moved, "\(another.frame) 應為 \(moved)")
        another.close()

        let screens = [CGRect(x: 0, y: 0, width: 1920, height: 1050)]
        check("視窗：上次的螢幕不在了就用預設位置",
              WindowController.restoredFrame(CGRect(x: 2500, y: 100, width: 800, height: 600),
                                             minimum: Layout.minContentSize, screens: screens) == nil)

        AppEnvironment.defaults.synchronize()
        let root = AppEnvironment.isolatedRoot
        let file = root?.appendingPathComponent("defaults.plist")
        let written = file.flatMap { NSDictionary(contentsOf: $0) }?[WindowController.frameKey] as? String
        check("設定：寫在隔離的資料夾", written == NSStringFromRect(moved), "\(file?.path ?? "nil")：\(written ?? "nil")")
        let domain = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) }
        check("設定：沒有寫進正式的 defaults", domain?[WindowController.frameKey] == nil)
        window.setFrame(original, display: true)
    }

    // MARK: - 開啟

    private static func testOpening(_ samples: URL, _ work: URL, _ opened: [URL]) async {
        func sample(_ path: String) -> URL { samples.appendingPathComponent(path) }

        app.open(urls: opened)
        await DebugHarness.settle()
        check("已有清單時再開檔：換成新的圖", isShowing("photo_3000x2000.jpg"), status)
        check("標題與副標題", window?.title == "photo_3000x2000.jpg"
              && app.subtitle.hasPrefix("3 / 8 · 3,000 × 2,000 · "), "\(window?.title ?? "") \(app.subtitle)")

        await open(sample("naming/img2.png"))
        let naming: Set = ["img1.png", "img2.png", "img10.png", "圖片 一.png", "a b.png", "IMG_0003.JPG", "broken.jpg"]
        check("開一個檔案：清單是資料夾裡的所有圖片", isShowing("img2.png") && Set(names) == naming, "\(names)")
        let order = ["img1.png", "img2.png", "img10.png"].compactMap(names.firstIndex)
        check("清單：自然排序", order == order.sorted() && order.count == 3, "\(names)")

        await open(sample("naming/img10.png"), sample("naming/img1.png"), sample("naming/a b.png"))
        check("開多個檔案：只有這些，顯示排序後的第一個", names == ["a b.png", "img1.png", "img10.png"] && isShowing("a b.png"), "\(names)")

        await open(sample("orientation"))
        check("開資料夾：顯示第一張", app.items.count == 8 && isShowing("o1.jpg"), status)

        await open(sample("animated"), sample("naming/img1.png"), sample("animated/anim.gif"))
        check("資料夾加檔案：合併並去除重複", names == ["anim.gif", "anim.png", "img1.png", "still.gif"] && isShowing("anim.gif"), "\(names)")

        await open(sample("naming/img1.png"))
        let before = canvas.contents
        await open(sample("naming/notes.txt"))
        check("不支援的檔案：顯示訊息，畫面與清單不變",
              app.toasts.map(\.message) == [String(localized: "Couldn’t open: \("notes.txt")")] && canvas.contents === before
              && isShowing("img1.png") && app.items.count == 7, status)
        await open(sample("naming/notes.txt"), sample("naming/img2.png"))
        check("一張圖加一個文字檔：等於只開那張圖", isShowing("img2.png") && app.items.count == 7 && app.toasts.count == 1, status)

        let number = app.openNumber
        app.open(urls: [])
        check("空的要求：不理會", app.openNumber == number)

        await open(sample("naming/.hidden.png"))
        check("直接打開隱藏檔：顯示並留在清單", isShowing(".hidden.png") && app.items.count == 8, status)
        await pause(400)
        check("直接打開隱藏檔：重新列資料夾之後還在", isShowing(".hidden.png") && app.items.count == 8, status)

        await open(sample("naming/broken.jpg"))
        check("內容壞掉的檔案：顯示無法顯示的狀態", app.failure?.item.name == "broken.jpg" && app.failure?.error == .corrupted
              && canvas.contents == nil, status)
        press(KeyShortcuts.Key.right)
        await DebugHarness.settle()
        check("內容壞掉的檔案：仍可切換", app.failure == nil && isShowing("IMG_0003.JPG"), status)

        let empty = work.appendingPathComponent("empty", isDirectory: true)
        try? FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        await open(empty)
        check("沒有圖片的資料夾：空狀態並說明", app.emptyKind == .noImages(folder: "empty") && canvas.contents == nil
              && window?.title == "QXimg", status)

        let many = work.appendingPathComponent("many", isDirectory: true)
        await fill(many, with: sample("basic/small_64x48.png"), count: 5000)
        var wasOpening: Bool?
        canvas.onContents = { wasOpening = wasOpening ?? app.isOpening }
        await open(many.appendingPathComponent("02500.png"))
        canvas.onContents = nil
        check("開一個檔案：資料夾還沒列完就顯示", wasOpening == true && app.items.count == 5000 && app.index == 2500, status)
        await pause(500)
        check("縮圖列：只替看得到的項目產生縮圖", (1...80).contains(app.pipeline.statistics.thumbnails), "\(app.pipeline.statistics)")

        var panels: [NSOpenPanel] = []
        app.runOpenPanel = { panels.append($0); return nil }
        let count = app.openNumber
        check("⌘O：叫出打開對話框", press(31, "o", .command) && panels.count == 1, "\(panels.count)")
        if let panel = panels.first {
            check("打開對話框：可選圖片與資料夾，可多選",
                  panel.canChooseFiles && panel.canChooseDirectories && panel.allowsMultipleSelection
                  && panel.allowedContentTypes == [.image, .folder])
        }
        check("打開對話框：按取消不會開檔", app.openNumber == count)
        app.runOpenPanel = { _ in nil }

        await testDrop(["naming/img10.png", "naming/圖片 一.png", "naming/a b.png"].map(sample))
        var fronted = 0
        app.bringToFront = { _ in fronted += 1 }
        await open(sample("naming/img1.png"))
        check("開檔：視窗帶到最前面", fronted == 1)
        app.bringToFront = { _ in }
    }

    /// 用模擬的拖曳把檔案丟進視窗，走 SwiftUI 接收拖放的同一段程式。
    private static func testDrop(_ files: [URL]) async {
        let count = app.openNumber
        check("拖放：畫布上接受檔案", drop(files))
        _ = await waitUntil { app.openNumber > count }
        await DebugHarness.settle()
        check("拖放：多個檔案一次全部收到", app.openNumber == count + 1 && names == ["圖片 一.png", "a b.png", "img10.png"].sorted {
            $0.localizedStandardCompare($1) == .orderedAscending }, "\(names)")
    }

    /// 檔案是之後才讀的，所以到最後才放掉。
    private static let dropBoard = NSPasteboard(name: .init("com.hotsteed.qximg.selftest"))

    /// 回傳視窗有沒有接受。開檔在之後的主佇列工作裡。
    static func drop(_ files: [URL]) -> Bool {
        guard let window, let content = window.contentView else { return false }
        let pasteboard = dropBoard
        pasteboard.clearContents()
        pasteboard.writeObjects(files as [NSURL])

        func destination(_ view: NSView) -> NSView? {
            if !view.registeredDraggedTypes.isEmpty { return view }
            return view.subviews.lazy.compactMap(destination).first
        }
        guard let target = destination(content.superview ?? content) else { return false }
        let info = SimulatedDrag(window: window, pasteboard: pasteboard, location: CGPoint(x: 20, y: 120))
        _ = target.draggingEntered(info)
        _ = target.draggingUpdated(info)
        let accepted = target.prepareForDragOperation(info) && target.performDragOperation(info)
        target.concludeDragOperation(info)
        return accepted
    }

    // MARK: - 切換

    private static func testNavigation(_ samples: URL, _ work: URL) async {
        await open(samples.appendingPathComponent("orientation"))
        press(KeyShortcuts.Key.right)
        await DebugHarness.settle()
        check("→：下一張", isShowing("o2.jpg"), status)
        press(KeyShortcuts.Key.end)
        await DebugHarness.settle()
        check("End：最後一張", isShowing("o8.jpg"), status)
        check("→：到頭不循環，按鍵有被接收（不會發出聲音）", press(KeyShortcuts.Key.right) && app.index == 7, status)
        press(KeyShortcuts.Key.left)
        await DebugHarness.settle()
        check("←：上一張", isShowing("o7.jpg"), status)
        press(KeyShortcuts.Key.home)
        await DebugHarness.settle()
        check("Home：第一張", isShowing("o1.jpg"), status)
        press(KeyShortcuts.Key.left)
        check("←：到頭不循環", app.index == 0, status)

        press(KeyShortcuts.Key.two)
        press(KeyShortcuts.Key.right)
        await DebugHarness.settle()
        check("切換後回到符合視窗", app.zoom == .fit && isShowing("o2.jpg"), status)

        // 八個方向套用後看起來都相同。
        var wrong: [String] = []
        for index in 0..<8 {
            app.show(at: index)
            await DebugHarness.settle()
            let corners = [color(0.1, 0.1), color(0.9, 0.1), color(0.1, 0.9), color(0.9, 0.9)]
            let expected = [[255, 0, 0], [0, 255, 0], [0, 0, 255], [255, 255, 255]]
            let size = canvas.geometry?.pixelSize
            if size != PixelSize(width: 300, height: 200) || !zip(corners, expected).allSatisfy(isClose) {
                wrong.append("\(app.current?.name ?? "") \(size as Any) \(corners)")
            }
        }
        check("方向：o1 到 o8 尺寸相同，左上角是紅色", wrong.isEmpty, "\(wrong)")

        // 40 張不同的大圖，用按鍵連續切換 30 次。
        let burst = work.appendingPathComponent("burst", isDirectory: true)
        await fill(burst, with: samples.appendingPathComponent("basic/photo_3000x2000.jpg"), count: 40)
        await open(burst.appendingPathComponent("00000.jpg"))
        for _ in 0..<30 {
            press(KeyShortcuts.Key.right)
            await pause(5)
        }
        check("連續切換：新圖好之前維持舊圖", canvas.contents != nil && app.displayed != nil, status)
        await DebugHarness.settle()
        check("連續快速切換 30 次：最後是停下的那一張", app.index == 30 && isShowing("00030.jpg"), status)
        _ = await waitUntil { app.pipeline.statistics.queued + app.pipeline.statistics.running == 0 }
        let around = (28...32).filter { app.pipeline.cachedImage(for: ImageRef(app.items[$0]), level: .screen) != nil }
        check("預載：前後各兩張都好了", around.count == 5, "\(around)")
        press(KeyShortcuts.Key.right)
        check("預載過的圖：按鍵當下就換好", isShowing("00031.jpg"), status)
        check("載入時間短：沒有出現進度指示", !app.isLoadingSlowly)
    }

    // MARK: - 縮放

    private static func testZoom(_ samples: URL) async {
        await open(samples.appendingPathComponent("basic/photo_3000x2000.jpg"))
        let backing = Double(window?.backingScaleFactor ?? 1)
        func fit() -> Double { min(1, canvas.bounds.width * backing / 3000, canvas.bounds.height * backing / 2000) }
        check("符合視窗：大圖縮到畫布內", app.zoom == .fit && near(canvas.scale, fit()) && canvas.scale < 1, "\(canvas.scale) 應為 \(fit())")

        press(KeyShortcuts.Key.one)
        check("1：100%", near(canvas.scale, 1) && app.scale == canvas.scale && app.zoom == .scale(1), status)
        press(KeyShortcuts.Key.zero)
        check("0：符合視窗", near(canvas.scale, fit()) && app.zoom == .fit, status)
        press(KeyShortcuts.Key.two)
        check("2：200%", near(canvas.scale, 2), status)
        check("200%：平滑顯示", !canvas.isPixelated)
        check("⌘0：100%", press(KeyShortcuts.Key.zero, "0", .command) && near(canvas.scale, 1), status)
        check("⌘9：符合視窗", press(25, "9", .command) && near(canvas.scale, fit()), status)
        press(KeyShortcuts.Key.one)
        press(KeyShortcuts.Key.equal)
        check("=：放大一級", near(canvas.scale, 1.5), status)
        press(KeyShortcuts.Key.minus)
        press(KeyShortcuts.Key.minus)
        check("-：縮小一級", near(canvas.scale, 0.67), status)
        check("⌘+：放大一級", press(KeyShortcuts.Key.equal, "+", [.command, .shift]) && near(canvas.scale, 1), status)
        check("⌘=：放大一級", press(KeyShortcuts.Key.equal, "=", .command) && near(canvas.scale, 1.5), status)
        check("⌘-：縮小一級", press(KeyShortcuts.Key.minus, "-", .command) && near(canvas.scale, 1), status)
        press(KeyShortcuts.Key.two)
        press(KeyShortcuts.Key.equal)
        check("300%：平滑顯示", near(canvas.scale, 3) && !canvas.isPixelated, status)
        press(KeyShortcuts.Key.equal)
        check("400% 以上：顯示像素格", near(canvas.scale, 4) && canvas.isPixelated, status)
        for _ in 0..<20 { press(KeyShortcuts.Key.equal) }
        check("倍率上限 3200%", near(canvas.scale, 32), status)
        for _ in 0..<20 { press(KeyShortcuts.Key.minus) }
        check("倍率下限 5%", near(canvas.scale, 0.05), status)
        check("縮小回來：恢復平滑顯示", !canvas.isPixelated)

        // 完整解析度：換之前與換之後，畫面中心對應的圖片位置相同。
        await open(samples.appendingPathComponent("large/large_8000x6000.jpg"))
        let small = canvas.contents
        canvas.setZoom(.scale(0.5), at: CGPoint(x: canvas.bounds.width * 0.8, y: canvas.bounds.height * 0.3))
        let center = imagePoint(at: middle)
        check("放大當下先維持螢幕等級的影像", canvas.contents === small && small.map { $0.width < 8000 } == true)
        check("放大超過螢幕等級：換成完整解析度", await waitUntil { canvas.contents?.width == 8000 }, "\(canvas.contents?.width ?? 0)")
        check("換成完整解析度：畫面位置不動", isSamePoint(imagePoint(at: middle), center, 0.0001) && near(canvas.scale, 0.5),
              "\(center) → \(imagePoint(at: middle))")

        // 視窗大小改變。
        if let window {
            let original = window.frame
            func resize(_ width: Double, _ height: Double) async {
                window.setFrame(CGRect(x: original.minX, y: original.minY, width: width, height: height), display: true)
                window.contentView?.layoutSubtreeIfNeeded()
                await pause(50)
            }
            let before = imagePoint(at: middle)
            await resize(900, 640)
            check("視窗改變大小：固定倍率維持倍率與中心", near(canvas.scale, 0.5) && isSamePoint(imagePoint(at: middle), before), "\(before) → \(imagePoint(at: middle))")
            press(KeyShortcuts.Key.zero)
            await resize(800, 560)
            let expected = min(canvas.bounds.width * backing / 8000, canvas.bounds.height * backing / 6000)
            check("視窗改變大小：符合視窗重新計算", near(canvas.scale, expected), "\(canvas.scale) 應為 \(expected)")
            await resize(original.width, original.height)
        }

        await open(samples.appendingPathComponent("large/huge_20000x1200.png"))
        press(KeyShortcuts.Key.one)
        check("超過 16384 像素的圖：以縮小後的版本顯示", await waitUntil { canvas.contents?.width == 16384 }, "\(canvas.contents?.width ?? 0)")

        await open(samples.appendingPathComponent("basic/small_64x48.png"))
        check("符合視窗：小圖維持 100%", app.zoom == .fit && near(canvas.scale, 1), status)
        let origin = canvas.clipView.bounds.origin
        check("小圖：置中並對齊像素", near(origin.x, (64 / backing - canvas.bounds.width) / 2, 0.51) && origin.x == origin.x.rounded()
              && near(origin.y, (48 / backing - canvas.bounds.height) / 2, 0.51), "\(origin)")
    }

    // MARK: - 手勢

    private static func testGestures(_ samples: URL) async {
        await open(samples.appendingPathComponent("basic/photo_3000x2000.jpg"))
        let spot = CGPoint(x: canvas.bounds.width * 0.7, y: canvas.bounds.height * 0.6)
        let target = imagePoint(at: spot)
        mouse(.leftMouseDown, at: spot, clicks: 2)
        check("點兩下：換成 100%，點的位置不動", near(canvas.scale, 1) && isSamePoint(imagePoint(at: spot), target), "\(target) → \(imagePoint(at: spot))")
        mouse(.leftMouseDown, at: spot, clicks: 2)
        check("再點兩下：回到符合視窗", app.zoom == .fit, status)

        canvas.magnify(by: 3, at: spot)
        check("捏合：以游標位置為中心", isSamePoint(imagePoint(at: spot), target) && canvas.scale > 0.5, "\(target) → \(imagePoint(at: spot))")
        let zoomed = canvas.scale
        scroll(y: 3, command: true)
        check("⌘ 加滾輪：放大", canvas.scale > zoomed, status)

        press(KeyShortcuts.Key.two)
        let index = app.index
        let start = canvas.clipView.bounds.origin
        scroll(y: -3)
        await pause(300)
        check("圖片超出畫布時：滾輪是平移，不切換", app.index == index && canvas.clipView.bounds.origin != start, status)

        let held = imagePoint(at: middle)
        mouse(.leftMouseDown, at: middle)
        let moved = CGPoint(x: middle.x + 120, y: middle.y + 60)
        for step in 1...6 { mouse(.leftMouseDragged, at: CGPoint(x: middle.x + 20 * Double(step), y: middle.y + 10 * Double(step)), time: 0.01 * Double(step)) }
        check("滑鼠拖曳：圖片跟著游標", isSamePoint(imagePoint(at: moved), held), "\(held) → \(imagePoint(at: moved))")
        let released = canvas.clipView.bounds.origin
        mouse(.leftMouseUp, at: moved, time: 0.065)
        await pause(200)
        check("滑鼠拖曳：放開後有慣性", canvas.clipView.bounds.origin.x < released.x - 1, "\(released) → \(canvas.clipView.bounds.origin)")

        await pause(1200)
        mouse(.leftMouseDown, at: middle)
        for step in 1...8 { mouse(.leftMouseDragged, at: CGPoint(x: middle.x + 1000 * Double(step), y: middle.y), time: 0.01 * Double(step)) }
        let stretched = canvas.clipView.bounds.origin.x
        mouse(.leftMouseUp, at: CGPoint(x: middle.x + 8000, y: middle.y), time: 0.5)
        check("滑鼠拖曳：拖出邊界有阻力", stretched < 0 && stretched * canvas.scale > -canvas.bounds.width, "\(stretched)")
        check("滑鼠拖曳：放開後彈回邊界", await waitUntil(timeout: 2) { abs(canvas.clipView.bounds.origin.x) < 0.01 }, "\(canvas.clipView.bounds.origin)")

        press(KeyShortcuts.Key.zero)
        await pause(50)
        let at = app.index ?? 0
        scroll(y: -1)
        await DebugHarness.settle()
        check("滑鼠滾輪往下：下一張", app.index == at + 1, status)
        scroll(y: 1)
        await DebugHarness.settle()
        check("滑鼠滾輪往上：上一張", app.index == at, status)

        scroll(phase: 1)
        for _ in 0..<10 { scroll(x: -30, phase: 2) }
        scroll(phase: 4)
        await DebugHarness.settle()
        check("兩指左滑：一次手勢只到下一張", app.index == at + 1, status)
        scroll(phase: 1)
        for _ in 0..<4 { scroll(y: -30, phase: 2) }
        scroll(phase: 4)
        check("兩指上下滑：不切換", app.index == at + 1, status)
    }

    // MARK: - 動畫

    private static func testAnimation(_ samples: URL) async {
        for (name, count) in [("anim.gif", 10), ("anim.png", 8)] {
            await open(samples.appendingPathComponent("animated/" + name))
            guard let animation = app.animation else {
                check("動畫 \(name)：開啟即播放", false, status)
                continue
            }
            var seen: Set<Int> = []
            _ = await waitUntil { seen.insert(animation.frame); return seen.count == count }
            check("動畫 \(name)：自動播放，每一格都出現", seen.count == count && animation.frameCount == count, "\(seen.sorted())")
            check("動畫 \(name)：畫面是目前這一格", canvas.contents === animation.image && animation.isPlaying)
        }
        guard let animation = app.animation else { return }
        press(KeyShortcuts.Key.period)
        check(".：播放中不換格", animation.isPlaying)
        press(KeyShortcuts.Key.space)
        let paused = animation.frame
        await pause(500)
        check("空白鍵：暫停", !animation.isPlaying && animation.frame == paused)
        press(KeyShortcuts.Key.period)
        check(".：下一格", await waitUntil { animation.frame == (paused + 1) % 8 }, "\(paused) → \(animation.frame)")
        for _ in 0..<3 { press(KeyShortcuts.Key.comma) }
        check(",：連按三次退三格", await waitUntil { animation.frame == (paused + 6) % 8 }, "\(paused) → \(animation.frame)")
        check("換格：畫面跟著換", canvas.contents === animation.image)
        press(KeyShortcuts.Key.two)
        check("動畫：放大後換格不影響倍率", near(canvas.scale, 2))
        let resumed = animation.frame
        press(KeyShortcuts.Key.space)
        check("空白鍵：繼續播放", await waitUntil { animation.isPlaying && animation.frame != resumed })

        await open(samples.appendingPathComponent("animated/still.gif"))
        check("只有一格的 GIF：沒有控制列", isShowing("still.gif") && app.animation == nil)
        let frame = animation.frame
        await pause(300)
        check("換到別張圖：前一個動畫停止", !animation.isPlaying && animation.frame == frame && isShowing("still.gif"))
        check("靜態圖按空白鍵：不發出聲音", press(KeyShortcuts.Key.space))
    }

    // MARK: - 資料夾變動

    private static func testWatching(_ folder: URL, _ samples: URL) async {
        let manager = FileManager.default
        func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        await open(file("img2.png"))
        await pause(300)
        let shown = canvas.contents, index = app.index ?? 0

        try? manager.copyItem(at: file("img1.png"), to: file("a a.png"))
        check("外部新增檔案：總數更新", await waitUntil(timeout: 1) { app.items.count == 8 }, status)
        check("外部新增檔案：畫面不變，位置跟著", canvas.contents === shown && app.index == index + 1 && isShowing("img2.png"), status)

        try? manager.removeItem(at: file("img2.png"))
        check("外部刪掉目前的圖：顯示下一張", await waitUntil(timeout: 1) { isShowing("img10.png") } && app.items.count == 7, status)

        press(KeyShortcuts.Key.two)
        try? Data(contentsOf: samples.appendingPathComponent("orientation/o1.jpg")).write(to: file("img10.png"))
        check("外部改寫目前的圖：重新載入", await waitUntil(timeout: 1.5) { canvas.contents?.width == 300 && isClose(color(0.1, 0.1), [255, 0, 0]) }, status)

        for name in names { try? manager.removeItem(at: file(name)) }
        check("圖片全部被刪掉：回到空狀態", await waitUntil(timeout: 1.5) { app.items.isEmpty && canvas.contents == nil
            && app.emptyKind == .noImages(folder: "watched") }, status)
        try? manager.copyItem(at: samples.appendingPathComponent("naming/img1.png"), to: file("new.png"))
        check("空的資料夾出現圖片：自動顯示", await waitUntil(timeout: 1.5) { isShowing("new.png") }, status)
    }

    // MARK: - 改名

    static var editor: NSTextView? { window?.attachedSheet?.firstResponder as? NSTextView }

    static func typeText(_ text: String) {
        editor?.selectAll(nil)
        editor?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    private static func testRename(_ folder: URL) async {
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) }
        await open(folder.appendingPathComponent("img2.png"))
        await pause(300)
        let shown = canvas.contents, index = app.index

        press(KeyShortcuts.Key.return)
        check("Return：出現改名輸入框", await waitUntil { editor != nil }, status)
        check("改名：選取副檔名以外的部分", await waitUntil { editor?.string == "img2.png" && editor?.selectedRange() == NSRange(location: 0, length: 4) },
              "\(editor?.string ?? "nil") \(editor?.selectedRange() ?? NSRange())")
        check("有對話框時：單鍵快捷鍵不作用", !press(KeyShortcuts.Key.right) && app.index == index)
        app.perform(.next)
        check("有對話框時：選單的切換不作用", app.index == index)

        for (name, problem) in [(" ", FileNameProblem.empty), ("a/b.png", .invalidCharacter("/")), ("a:b.png", .invalidCharacter(":")), (".x.png", .leadingDot)] {
            typeText(name)
            app.submitRename()
            check("改名：「\(name)」不能用並顯示原因", app.renameDraft?.problem == problem && app.renameDraft?.message == problem.message
                  && exists("img2.png"), "\(app.renameDraft as Any)")
        }
        typeText("img1.png")
        editor?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        check("改名：撞名時不執行並顯示原因", await waitUntil { app.renameDraft?.failure == .destinationExists }
              && exists("img1.png") && exists("img2.png") && app.renameDraft?.message != nil, "\(app.renameDraft as Any)")
        typeText("zz.png")
        check("改名：改動文字後清掉原因", app.renameDraft?.message == nil)
        editor?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        check("改名：成功", await waitUntil { app.current?.name == "zz.png" && window?.attachedSheet == nil } && exists("zz.png") && !exists("img2.png"), status)
        check("改名：清單重排", app.index == 5 && names[5] == "zz.png" || names.firstIndex(of: "zz.png") == app.index && app.index != index, "\(names)")
        check("改名：畫面仍是同一張", canvas.contents === shown && app.displayed?.item == app.current, status)
        await pause(500)
        check("改名：監看的通知不會讓畫面換掉", canvas.contents === shown && app.items.count == 7 && app.current?.name == "zz.png", status)
        check("⌘Z：改回原名", await after(press(6, "z", .command)) { app.current?.name == "img2.png" } && exists("img2.png") && !exists("zz.png"), status)
        check("⇧⌘Z：重做改名", await after(press(6, "Z", [.command, .shift])) { app.current?.name == "zz.png" } && exists("zz.png"), status)
        await pause(400)
        check("復原與重做：畫面都沒有換掉", canvas.contents === shown, status)

        press(KeyShortcuts.Key.return)
        _ = await waitUntil { editor != nil }
        // 這時復原紀錄裡有剛才的改名。欄位裡的 ⌘Z 只還原打的字，不可以還原到檔案。
        typeText("typed.png")
        let undid = press(6, "z", .command)
        await app.fileTask?.value
        await pause(300)
        check("改名欄位裡 ⌘Z：還原打的字，不動到檔案", undid && editor?.string == "zz.png" && app.current?.name == "zz.png" && exists("zz.png") && !exists("img2.png")
              && app.undoManager.canUndo, "\(editor?.string ?? "nil") \(status)")
        editor?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        check("Esc：取消改名", await waitUntil { window?.attachedSheet == nil } && app.renameDraft == nil && exists("zz.png"))
    }

    // MARK: - 垃圾桶

    private static func testTrash(_ folder: URL) async {
        let manager = FileManager.default
        let id = UUID().uuidString
        let name = "img5-\(id).png", last = "zz-\(id).png"
        func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
        func exists(_ name: String) -> Bool { manager.fileExists(atPath: file(name).path) }
        for target in [name, last] { try? manager.copyItem(at: file("img1.png"), to: file(target)) }
        /// 測試期間丟進垃圾桶的位置，結束時確認都清掉了。
        var trashed: Set<URL> = []
        func note() {
            trashed.formUnion(trashedFiles.filter { $0.lastPathComponent.contains(id) })
        }

        await open(file(name))
        await pause(300)
        check("⌘⌫：丟到垃圾桶", await after(press(51, "\u{7F}", .command)) { !exists(name) && !app.isChangingFile }, status)
        note()
        await DebugHarness.settle()
        check("丟掉後：顯示下一張", isShowing("img10.png") && !names.contains(name), status)
        check("丟掉後：訊息附「還原」", app.toasts.count == 1 && app.toasts.first?.offersUndo == true, status)
        await pause(400)
        app.perform(.undo)
        check("還原：檔案回到原位並重新出現在清單", await waitUntil { exists(name) && isShowing(name) } && app.items.count == 9, status)
        check("還原後：訊息上的「還原」收掉", !app.toasts.contains(where: \.offersUndo))
        await pause(400)
        check("⇧⌘Z：再丟一次", await after(press(6, "Z", [.command, .shift])) { !exists(name) && !names.contains(name) }, status)
        await app.fileTask?.value
        note()

        // 原位置已經有同名的檔案時，放回失敗，檔案留在垃圾桶，之後的重做也不可以動到別的檔案。
        try? Data("別的檔案".utf8).write(to: file(name))
        app.toasts = []
        press(6, "z", .command)
        await app.fileTask?.value
        check("放回時原位置有同名檔：失敗並說明", app.toasts.first?.isError == true
              && (try? Data(contentsOf: file(name))) == Data("別的檔案".utf8) && trashed.contains { manager.fileExists(atPath: $0.path) }, status)
        press(6, "Z", [.command, .shift])
        await app.fileTask?.value
        check("放回失敗之後重做：不會丟掉別的檔案", exists(name))
        try? manager.removeItem(at: file(name))

        await open(file(last))
        await pause(300)
        app.perform(.moveToTrash)
        app.perform(.moveToTrash)
        await app.fileTask?.value
        note()
        await DebugHarness.settle()
        check("丟掉最後一張：顯示上一張，連按兩次只丟一張", !exists(last) && app.index == app.items.count - 1
              && app.displayed?.item == app.current && app.items.count == 7, status)
        press(6, "z", .command)
        check("還原最後一張", await waitUntil { exists(last) && isShowing(last) }, status)

        note()
        for url in trashed { try? manager.removeItem(at: url) }
        check("垃圾桶：沒有留下測試檔", !trashed.isEmpty && trashed.allSatisfy { !manager.fileExists(atPath: $0.path) })
    }

    // MARK: - 剪貼簿

    private static func testClipboard(_ samples: URL) async {
        let board = app.pasteboard
        check("自我測試：用的不是使用者的剪貼簿", board.name != .general)
        let image = samples.appendingPathComponent("naming/img1.png")
        await open(image)
        check("⌘C：拷貝圖片", press(8, "c", .command))
        check("⌘C：檔案立刻在剪貼簿", (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])
            .map { $0.count == 1 && FileNaming.isSameFile($0[0], image) } == true)
        check("⌘C：圖片資料", await waitUntil { board.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:))?.pixelsWide == 320 }
              && board.string(forType: .fileURL) != nil)
        check("⌥⌘C：拷貝路徑", press(8, "c", [.command, .option]) && board.string(forType: .string) == app.current?.path, board.string(forType: .string) ?? "nil")

        board.clearContents()
        board.writeObjects([samples.appendingPathComponent("orientation/o3.jpg") as NSURL])
        press(9, "v", .command)
        await DebugHarness.settle()
        check("⌘V：剪貼簿裡的檔案", isShowing("o3.jpg") && app.items.count == 8, status)
        board.clearContents()
        board.setString("'\(samples.path)/naming/a b.png'\n", forType: .string)
        press(9, "v", .command)
        await DebugHarness.settle()
        check("⌘V：路徑文字", isShowing("a b.png"), status)
        board.clearContents()
        board.setString("只是一段文字", forType: .string)
        let number = app.openNumber
        press(9, "v", .command)
        check("⌘V：不相干的文字，只顯示訊息", app.openNumber == number && app.toasts.first?.isError == true && isShowing("a b.png"), status)
        let escaped = AppState.fileURLs(fromText: "/a/b\\ c\\(1\\).png\nfile:///x/y%20z.png\n~/q.png\nabc").map(\.path)
        check("路徑文字：跳脫字元、網址與家目錄", escaped == ["/a/b c(1).png", "/x/y z.png", NSHomeDirectory() + "/q.png"], "\(escaped)")

        var revealed: [URL] = []
        app.showInFinder = { revealed = $0 }
        check("⇧⌘R：在 Finder 顯示", press(15, "R", [.command, .shift]) && revealed.map(\.lastPathComponent) == ["a b.png"])
        app.showInFinder = { _ in }
        check("右鍵選單：五個檔案操作", FileMenu.make(app).items.filter { !$0.isSeparatorItem }.count == 5)
    }

    // MARK: - 介面

    /// 縮圖還在解碼時清單變了、視窗寬度變了，或項目捲出去又回來，最後看得到的都要有縮圖。
    private static func testThumbnailsWhileLoading(_ samples: URL, _ work: URL) async {
        guard let window else { return }
        let frame = window.frame
        func isComplete() -> Bool {
            guard let collection = find(FilmstripScrollView.self)?.documentView as? NSCollectionView else { return false }
            let items = collection.visibleItems()
            return !items.isEmpty && items.allSatisfy { ($0 as? FilmstripItem)?.image != nil }
        }
        var missing: [String] = []
        for round in 0..<6 {
            // 每一輪都是新的路徑，縮圖不會在快取裡。
            let folder = work.appendingPathComponent("loading-\(round)", isDirectory: true)
            await fill(folder, with: samples.appendingPathComponent("large/large_5000x5000.png"), count: 40)
            await open(folder.appendingPathComponent("00000.png"))
            switch round % 3 {
            case 0:
                try? FileManager.default.copyItem(at: samples.appendingPathComponent("basic/small_64x48.png"), to: folder.appendingPathComponent("00000a.png"))
                _ = await waitUntil { app.items.count == 41 }
            case 1:
                for width in [700.0, 1100, 900] {
                    window.setFrame(NSRect(x: frame.minX, y: frame.minY, width: width, height: frame.height), display: true)
                    await pause(30)
                }
            default:
                for index in [39, 0, 39, 0] {
                    app.show(at: index)
                    await pause(30)
                }
            }
            if await !waitUntil(timeout: 15, isComplete) { missing.append("\(round)") }
        }
        window.setFrame(frame, display: true)
        check("縮圖列：載入途中有變動，看得到的最後都有縮圖", missing.isEmpty, "沒有補上的回合：\(missing)")
    }

    private static func testInterface(_ samples: URL, _ work: URL) async {
        // 縮圖列
        await open(work.appendingPathComponent("many/00000.png"))
        await pause(200)
        app.show(at: 4000)
        await DebugHarness.settle()
        await pause(400)
        if let strip = find(FilmstripScrollView.self), let collection = strip.documentView as? NSCollectionView,
           let layout = collection.collectionViewLayout as? FilmstripLayout {
            check("縮圖列：目前的圖在可見範圍內", strip.contentView.bounds.contains(layout.frame(at: 4000)), "\(strip.contentView.bounds) \(layout.frame(at: 4000))")
            let current = collection.visibleItems().compactMap { $0 as? FilmstripItem }.filter(\.isCurrent)
            check("縮圖列：只有目前的圖有外框", current.count == 1 && current.first.flatMap(collection.indexPath(for:))?.item == 4000)
            check("縮圖列：看得到的都有縮圖", await waitUntil { collection.visibleItems().allSatisfy { ($0 as? FilmstripItem)?.image != nil } })
            check("縮圖列：高度 72，和畫布一樣寬", near(strip.frame.height, 72) && strip.contentView.bounds.width == canvas.bounds.width, "\(strip.frame) \(strip.contentView.bounds)")
        } else {
            check("縮圖列：在視窗裡", false)
        }
        await testThumbnailsWhileLoading(samples, work)
        check("⌥⌘T：關閉縮圖列", press(17, "t", [.command, .option]) && !app.isFilmstripVisible)
        check("縮圖列關閉：畫布變高", await waitUntil { find(FilmstripScrollView.self) == nil && app.zoom == .fit })
        AppEnvironment.defaults.synchronize()
        let stored = AppEnvironment.isolatedRoot.flatMap { NSDictionary(contentsOf: $0.appendingPathComponent("defaults.plist")) }?["view.filmstrip"] as? Bool
        check("縮圖列：開關會記住", stored == false, "\(stored as Any)")
        press(17, "t", [.command, .option])
        check("⌥⌘T：再按一次打開", app.isFilmstripEnabled && app.isFilmstripVisible)
        await open(samples.appendingPathComponent("naming/nested/inner.png"))
        check("縮圖列：只有一張時隱藏", app.items.count == 1 && !app.isFilmstripVisible, status)

        // 資訊
        await open(samples.appendingPathComponent("basic/wide_p3.png"))
        check("⌘I：打開資訊", await after(press(34, "i", .command) && app.isInfoVisible) { app.info != nil })
        let values = Dictionary(app.infoSections.joined().map { ($0.label, $0.value) }, uniquingKeysWith: { a, _ in a })
        check("資訊：內容", values[String(localized: "Dimensions")] == "600 × 400" && values[String(localized: "Name")] == "wide_p3.png"
              && values[String(localized: "Color profile")] == "Display P3" && values[String(localized: "Frames")] == nil, "\(values)")
        check("資訊：彈出視窗有出現", await waitUntil { NSApp.windows.contains { $0.isVisible && String(describing: type(of: $0)).contains("Popover") } })
        press(KeyShortcuts.Key.left)
        check("資訊：切換圖片後跟著換", await waitUntil { app.info?.pixelSize == app.displayed?.image.pixelSize && app.current?.name == "small_64x48.png" }, status)
        app.perform(.toggleInfo)
        check("⌘I：再按一次關閉", !app.isInfoVisible)

        // 在文字欄位打字
        let field = NSTextField(string: "")
        window?.contentView?.addSubview(field)
        window?.makeFirstResponder(field)
        let index = app.index
        check("在輸入框打字：單鍵快捷鍵不作用", window?.firstResponder is NSText && !press(KeyShortcuts.Key.left) && !press(KeyShortcuts.Key.two)
              && app.index == index && app.zoom == .fit, status)
        window?.makeFirstResponder(nil)
        field.removeFromSuperview()

        // 選單
        let menuItems = allItems(NSApp.mainMenu)
        func item(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> [NSMenuItem] {
            menuItems.filter { $0.keyEquivalent == key && $0.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == modifiers }
        }
        check("⌃⌘F：選單有全螢幕，而且只有一個", item("f", [.command, .control]).count == 1)
        check("編輯與匯出的快捷鍵：各只有一個選單項目", ["1", "e", "l", "r"].allSatisfy { item($0, .command).count == 1 }
              && item("s", [.command, .shift]).count == 1)
        check("側邊面板與工作空間的快捷鍵：各只有一個選單項目", ["2", "3", "4", "d"].allSatisfy { item($0, .command).count == 1 }
              && item("d", [.command, .shift]).count == 1)
        app.isFullScreen = true
        check("全螢幕：背景是黑色", await waitUntil { canvas.isBlack })
        app.isFullScreen = false

        // 訊息
        app.show([Toast(message: "test")])
        await pause(3500)
        let isStillVisible = app.toasts.count == 1
        check("訊息：約 4 秒後消失", await after(isStillVisible, timeout: 1.5) { app.toasts.isEmpty })
    }

    static func allItems(_ menu: NSMenu?) -> [NSMenuItem] {
        (menu?.items ?? []).flatMap { [$0] + allItems($0.submenu) }
    }
}

/// 模擬從 Finder 拖檔案進來時，AppKit 交給檢視的資訊。
@MainActor
final class SimulatedDrag: NSObject, @MainActor NSDraggingInfo {
    let draggingDestinationWindow: NSWindow?
    let draggingPasteboard: NSPasteboard
    let draggingLocation: NSPoint
    let draggingSourceOperationMask: NSDragOperation = [.copy, .generic, .link]
    let draggingSource: Any? = nil
    let draggingSequenceNumber = 1
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    let springLoadingHighlight: NSSpringLoadingHighlight = .none
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }

    init(window: NSWindow, pasteboard: NSPasteboard, location: NSPoint) {
        draggingDestinationWindow = window
        draggingPasteboard = pasteboard
        draggingLocation = location
    }

    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
}
#endif
