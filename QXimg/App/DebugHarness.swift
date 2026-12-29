#if DEBUG
import AppKit
import ImageIO

/// 除錯版專用：依命令列參數把 App 擺成指定的狀態，截一張視窗圖後結束；或跑一遍 `SelfTest`。
/// 用來在沒有人操作的情況下檢查畫面與流程。
///
/// 參數：
/// - `--isolated <資料夾>`：設定與資料寫到這個資料夾，不動到正式的使用紀錄（截圖、自我測試與量測都必須加）
/// - `--snapshot <png>`：截圖存檔位置，截完就結束
/// - `--selftest <樣本資料夾> --selftest-work <暫存資料夾>`：跑一遍 `SelfTest`，結果印到標準錯誤
/// - `--bench-decode <資料夾>`（可重複）`--bench-out <json>`：量測每張圖的解碼時間，寫成 JSON 後結束
/// - `--bench-export <資料夾> --bench-out <json>`：量測每張圖輸出成各種格式的時間與記憶體，寫成 JSON 後結束。
///   輸出的檔案寫在 JSON 旁邊，量完就刪掉
/// - `--visit <路徑>`（可重複）：在 `--open` 之前逐一打開，用來產生歷史
/// - `--open <路徑>`（可重複，檔案或資料夾）：全部當成一次開檔要求
/// - `--appearance dark|light`、`--window-size <寬>x<高>`（整個視窗，含標題列）
/// - `--delay <秒>`：開檔之後等多久才截圖，預設 1
/// - `--menu <txt>`：把選單的文字寫成文字檔
/// - `--bench-ui <樣本資料夾> --bench-work <暫存資料夾> --bench-out <json>`：量測切換、開檔與記憶體，見 `UIBench`
/// - `--bench-part closed|panel|workspace|edit`：量哪一部分，預設是 `closed`
///
/// 開檔之後依下列順序把 App 擺成要拍的狀態：
/// - `--show <檔名>`：切到這一張
/// - `--filmstrip on|off`、`--zoom <百分比>`、`--frame <第幾格>`（暫停在這一格）
/// - `--then-open <路徑>`：再開一次檔（用來拍不支援的檔案的訊息）
/// - `--trash on`：把目前這張丟進垃圾桶，拍完放回原位
/// - `--present info|rename|discard`（`discard` 是離開前詢問要不要放棄標記）；`--rename-to <名稱>`：在改名輸入框填入名稱並送出
/// - `--workspace <資料夾>`：選這個資料夾當工作空間（在開檔之前；不必存在）
/// - `--panel workspace|folders|history`：打開側邊面板的這個分頁
/// - `--add on`：把目前這張（網格裡是選取的）加入工作空間
/// - `--grid small|medium|large`、`--select <從 0 起算的位置，逗號分隔>`：進入網格並選取
/// - `--edit on`：打開編輯面板。接著依序套用：
///   `--rotate <順時針轉幾次，可以是負的>`、`--crop-ratio free|original|1:1|3:4|4:3|9:16|16:9`、
///   `--crop <x>,<y>,<寬>,<高>`（像素，只用在自由比例）、`--crop-drag on`（停在正在拖曳的樣子）、
///   `--markups on`（每種標記各一個，見 `MarkupSamples`）、`--markup-tool <工具>`、`--markup-select <從 0 起算第幾個>`、
///   `--text-input <文字>`（停在正在輸入文字的樣子，`/` 是換行）
/// - `--long-side <像素>`、`--percent <1 到 100>`、`--format jpeg|png|heic|avif|tiff`、`--quality <1 到 100>`：輸出設定
/// - `--export on`：匯出目前這張。會真的寫進 `--workspace` 的資料夾或原圖旁
/// - `--settings on|restart`：打開設定視窗，截圖改拍它；`restart` 是改了語言、出現「重新啟動」說明的樣子
/// - `--full-screen-look on`：全螢幕的配色，不真的進入全螢幕
///
/// 每個參數都要帶值。落單的參數會被 AppKit 當成要開啟的文件。
/// 介面語言用系統的啟動參數指定，不寫進設定：`-AppleLanguages "(zh-Hant)"`。
@MainActor
enum DebugHarness {
    private static let snapshot = AppEnvironment.value(after: "--snapshot")
    private static let selfTest = AppEnvironment.value(after: "--selftest")
    private static let benchFolders = AppEnvironment.values(after: "--bench-decode")
    private static let benchUI = AppEnvironment.value(after: "--bench-ui")
    private static let benchExport = AppEnvironment.value(after: "--bench-export")
    private static var hasWork: Bool {
        snapshot != nil || selfTest != nil || benchUI != nil || benchExport != nil || !benchFolders.isEmpty
    }

    /// 超過這個時間還沒結束就強制結束，呼叫的腳本才不會一直等下去。
    private static let timeout = 180.0

    /// 在 App 建立視窗、開始處理開檔要求之前呼叫。
    static func prepare() {
        guard hasWork else { return }
        guard AppEnvironment.isolatedRoot != nil else {
            // 沒有隔離就會讀寫除錯版平常的設定。
            fail("截圖、自我測試與量測必須搭配 --isolated")
        }
        if benchUI != nil, AppEnvironment.value(after: "--bench-work") == nil { fail("--bench-ui 必須搭配 --bench-work") }
        if benchUI != nil || benchExport != nil || !benchFolders.isEmpty, AppEnvironment.value(after: "--bench-out") == nil {
            fail("量測必須搭配 --bench-out")
        }
        if selfTest != nil, AppEnvironment.value(after: "--selftest-work") == nil {
            fail("自我測試必須搭配 --selftest-work")
        }
        isolateFromUser()
        let limit = benchUI == nil && benchExport == nil ? timeout : 420
        // 不放在主執行緒：主執行緒卡住（例如系統的權限詢問）正是要處理的情況。
        DispatchQueue.global().asyncAfter(deadline: .now() + limit) {
            fail("超過 \(Int(limit)) 秒沒有結束，強制結束")
        }
    }

    /// 測試不可以動到使用者的剪貼簿、Finder、視窗焦點，也不可以跳出對話框。
    private static func isolateFromUser() {
        let app = AppState.shared
        app.pasteboard = NSPasteboard(name: .init("com.hotsteed.qximg.debug.\(getpid())"))
        app.bringToFront = { _ in }
        app.showInFinder = { _ in }
        app.runOpenPanel = { _ in nil }
        app.chooseFolder = { _ in nil }
        app.runSavePanel = { _, _, done in done(nil) }
        app.startDrag = { _, _, _, _ in }
        app.relaunch = { _ in }
        app.askToDiscard = { _, answer in answer(true) }
    }

    static func runIfRequested() {
        if let appearance = AppEnvironment.value(after: "--appearance") {
            AppState.shared.baseAppearance = NSAppearance(named: appearance == "dark" ? .darkAqua : .aqua)
        }
        let files = AppEnvironment.values(after: "--open").map { URL(fileURLWithPath: $0) }
        guard hasWork else {
            if !files.isEmpty { AppState.shared.open(urls: files) }
            return
        }

        Task { @MainActor in
            // 等 SwiftUI 把視窗與選單建好。
            try? await Task.sleep(for: .milliseconds(600))
            // 自我測試要先檢查系統交給 App 的檔案，--open 的檔案由它自己打開。
            if snapshot != nil, let folder = AppEnvironment.value(after: "--workspace") {
                AppState.shared.setWorkspace(URL(fileURLWithPath: folder, isDirectory: true))
            }
            // 歷史要有好幾筆時，先逐一打開 --visit 的項目。
            for path in AppEnvironment.values(after: "--visit") {
                AppState.shared.open(urls: [URL(fileURLWithPath: path)])
                await settle()
            }
            if !files.isEmpty, selfTest == nil { AppState.shared.open(urls: files) }

            if let samples = selfTest, let work = AppEnvironment.value(after: "--selftest-work") {
                await SelfTest.run(samples: URL(fileURLWithPath: samples, isDirectory: true),
                                   work: URL(fileURLWithPath: work, isDirectory: true),
                                   opened: files)
            } else if !benchFolders.isEmpty, let output = AppEnvironment.value(after: "--bench-out") {
                let sizes = NSScreen.screens.map { max($0.frame.width, $0.frame.height) * $0.backingScaleFactor }
                await DecodeBench.run(folders: benchFolders.map { URL(fileURLWithPath: $0, isDirectory: true) },
                                      screenPixelSize: Int(sizes.max() ?? 1920), output: URL(fileURLWithPath: output))
            } else if let benchExport, let output = AppEnvironment.value(after: "--bench-out") {
                await ExportBench.run(folder: URL(fileURLWithPath: benchExport, isDirectory: true), output: URL(fileURLWithPath: output))
            } else if let benchUI, let work = AppEnvironment.value(after: "--bench-work"),
                      let output = AppEnvironment.value(after: "--bench-out") {
                await UIBench.run(part: AppEnvironment.value(after: "--bench-part") ?? "closed", samples: URL(fileURLWithPath: benchUI, isDirectory: true),
                                  work: URL(fileURLWithPath: work, isDirectory: true), output: URL(fileURLWithPath: output))
            } else if let snapshot {
                await takeSnapshot(to: URL(fileURLWithPath: snapshot))
            }
            AppState.shared.pasteboard.releaseGlobally()
            // 有對話框時系統不讓 App 結束。
            AppState.shared.renameDraft = nil
            if snapshot != nil, let window = AppState.shared.windowController.window, let sheet = window.attachedSheet { window.endSheet(sheet) }
            while AppState.shared.windowController.window?.attachedSheet != nil { try? await Task.sleep(for: .milliseconds(20)) }
            if selfTest != nil {
                // 自我測試的結束方式是關閉主視窗，這時設定視窗還開著。
                DispatchQueue.global().asyncAfter(deadline: .now() + 30) { fail("FAIL  關閉主視窗：App 沒有在 30 秒內結束") }
                AppState.shared.windowController.window?.performClose(nil)
                return
            }
            // 結束前要等歷史寫好。這裡正在執行主佇列上的工作，直接呼叫的話，等待的工作永遠輪不到。
            RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        }
    }

    private static func takeSnapshot(to url: URL) async {
        let window = AppState.shared.windowController.window
        if let size = AppEnvironment.value(after: "--window-size") {
            let parts = size.split(separator: "x").compactMap { Double($0) }
            if parts.count == 2, let window {
                window.setFrame(CGRect(origin: window.frame.origin, size: CGSize(width: parts[0], height: parts[1])),
                                display: true)
            } else {
                log("看不懂 --window-size：\(size)")
            }
        }
        await arrange()
        await waitForThumbnails()
        let delay = AppEnvironment.value(after: "--delay").flatMap(Double.init) ?? 1
        try? await Task.sleep(for: .seconds(max(0.1, delay)))
        if let menu = AppEnvironment.value(after: "--menu") { dumpMenu(to: URL(fileURLWithPath: menu)) }
        capture(AppEnvironment.value(after: "--settings") == nil ? window : AppState.shared.settingsWindow, to: url)
        if AppEnvironment.value(after: "--trash") != nil {
            AppState.shared.perform(.undo)
            await AppState.shared.fileTask?.value
        }
    }

    /// 等開檔與載入都結束。
    static func settle(timeout: Double = 10) async {
        let app = AppState.shared
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
            if !app.isOpening, app.current == nil || app.displayed?.item == app.current || app.failure?.item == app.current { return }
        }
    }

    /// 等看得到的縮圖與預載都解碼完，拍出來的縮圖列才完整。縮圖的優先權低，Mac 很忙時要等好幾秒。
    private static func waitForThumbnails(timeout: Double = 30) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let work = AppState.shared.pipeline.statistics
            if work.queued + work.running == 0 { return }
            try? await Task.sleep(for: .milliseconds(20))
        }
        log("縮圖沒有在 \(timeout) 秒內解碼完：\(AppState.shared.pipeline.statistics)")
    }

    private static func arrange() async {
        let app = AppState.shared
        func value(_ name: String) -> String? { AppEnvironment.value(after: name) }
        await settle()
        if let name = value("--show"), let index = app.items.firstIndex(where: { $0.name == name }) {
            app.show(at: index)
            await settle()
        }
        if let tab = value("--panel").flatMap(PanelTab.init) { app.setPanel(tab) }
        if let filmstrip = value("--filmstrip") { app.setFilmstripEnabled(filmstrip == "on") }
        if value("--full-screen-look") != nil { app.isFullScreen = true }
        try? await Task.sleep(for: .milliseconds(100))
        if value("--edit") != nil {
            app.setEditPanel(true)
            arrangeEdit()
            // 等面板的版面與輸出結果都好。
            try? await Task.sleep(for: .milliseconds(200))
        }
        if let zoom = value("--zoom").flatMap(Double.init) { app.setZoom(.scale(zoom / 100)) }
        if let frame = value("--frame").flatMap(Int.init), let animation = app.animation {
            while animation.frameCount == 0 { try? await Task.sleep(for: .milliseconds(10)) }
            if animation.isPlaying { animation.toggle() }
            animation.show(frame - 1)
        }
        if let path = value("--then-open") {
            app.open(urls: [URL(fileURLWithPath: path)])
            await settle()
        }
        if value("--trash") != nil {
            app.perform(.moveToTrash)
            await app.fileTask?.value
            await settle()
        }
        if let grid = value("--grid") {
            app.gridSize = ["small": .small, "large": .large][grid] ?? .medium
            app.enterGrid()
            try? await Task.sleep(for: .milliseconds(200))
            if let selection = value("--select") {
                let indexes = IndexSet(selection.split(separator: ",").compactMap { Int($0) })
                app.setGridSelection(indexes, anchor: indexes.first, lead: indexes.first)
            }
        }
        if value("--add") != nil {
            app.perform(.addToWorkspace)
            await app.fileTask?.value
        }
        if value("--export") != nil {
            app.perform(.export)
            await app.fileTask?.value
        }
        if let settings = value("--settings") {
            SelfTest.press(43, ",", .command)
            while app.settingsWindow?.isVisible != true { try? await Task.sleep(for: .milliseconds(20)) }
            // 選和現在不同的語言。
            if settings == "restart" { app.language.choose(app.language.atLaunch == .japanese ? .english : .japanese) }
        }
        switch value("--present") {
        case "info": app.perform(.toggleInfo)
        case "rename":
            app.perform(.rename)
            if let name = value("--rename-to") {
                try? await Task.sleep(for: .milliseconds(500))
                app.windowController.window?.attachedSheet?.firstResponder?.selectAll(nil)
                (app.windowController.window?.attachedSheet?.firstResponder as? NSText)?.insertText(name)
                app.submitRename()
            }
        case "discard":
            // 真正的對話框，不是替身。
            if let window = app.windowController.window { DiscardAlert.ask(on: window) { _ in } }
            try? await Task.sleep(for: .milliseconds(500))
        default: break
        }
    }

    private static func arrangeEdit() {
        let app = AppState.shared, settings = app.editSettings
        func value(_ name: String) -> String? { AppEnvironment.value(after: name) }
        if let side = value("--long-side").flatMap(Int.init) { (settings.sizeMode, settings.longSide) = (.longSide, side) }
        if let percent = value("--percent").flatMap(Int.init) { (settings.sizeMode, settings.percent) = (.percent, percent) }
        if let format = value("--format").flatMap(FormatChoice.init) { settings.format = format }
        if let quality = value("--quality").flatMap(Int.init) { settings.quality = quality }
        if let turns = value("--rotate").flatMap(Int.init) { app.rotate(turns) }
        if let ratio = value("--crop-ratio").flatMap(CropRatio.init) { app.setCropRatio(ratio) }
        let crop = (value("--crop") ?? "").split(separator: ",").compactMap { Double($0) }
        if crop.count == 4, let canvas = app.edit?.canvasSize {
            // 從整張圖開始：先拖右下角決定大小，再移到位置上。
            for (drag, x, y) in [(CropDrag.resize(.bottomRight), crop[2] - Double(canvas.width), crop[3] - Double(canvas.height)),
                                 (.move, crop[0], crop[1])] where app.beginCropDrag() {
                app.dragCrop(drag, by: CGSize(width: x, height: y))
                app.endCropDrag()
            }
        }
        if value("--markups") != nil, let edit = app.edit {
            app.change(to: MarkupSamples.all(in: edit.canvasSize).reduce(edit) { $0.adding($1) }, from: edit)
        }
        if let tool = value("--markup-tool").flatMap(MarkupToolChoice.init) { app.setMarkupTool(tool) }
        if let index = value("--markup-select").flatMap(Int.init), let markups = app.edit?.markups, markups.indices.contains(index) {
            app.selectMarkup(markups[index])
        }
        if let text = value("--text-input"), let size = app.edit?.canvasSize {
            app.setMarkupTool(.text)
            app.beginTextInput(at: CGPoint(x: Double(size.width) * 0.36, y: Double(size.height) * 0.72), scale: 1)
            let editor = UIBench.findCanvas()?.textEditor?.textView
            editor?.insertText(text.replacing("/", with: "\n"), replacementRange: editor?.selectedRange() ?? NSRange())
        }
        if value("--crop-drag") != nil, let view = UIBench.findCanvas(), let frame = view.cropGeometry?.frame, let window = view.window,
           let event = NSEvent.mouseEvent(with: .leftMouseDown, location: view.convert(CGPoint(x: frame.midX, y: frame.midY), to: nil),
                                          modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            view.mouseDown(with: event)
        }
    }

    static func keyEvent(_ characters: String, keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                         window: NSWindow?) -> NSEvent? {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil,
            characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode)
    }

    nonisolated static func log(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }

    nonisolated private static func fail(_ text: String) -> Never {
        log(text)
        exit(2)
    }

    /// 列出選單的文字。選單不會出現在視窗截圖裡，用這份清單檢查翻譯。
    private static func dumpMenu(to url: URL) {
        var lines: [String] = []
        func walk(_ menu: NSMenu, depth: Int) {
            for item in menu.items {
                lines.append(String(repeating: "  ", count: depth) + (item.isSeparatorItem ? "---" : item.title))
                if let submenu = item.submenu { walk(submenu, depth: depth + 1) }
            }
        }
        NSApp.mainMenu.map { walk($0, depth: 0) }
        try? Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
    }

    private static func capture(_ window: NSWindow?, to url: URL) {
        guard let window, window.isVisible, let content = window.contentView else {
            let listing = NSApp.windows.map { "\(type(of: $0)) visible=\($0.isVisible) frame=\($0.frame)" }
            log("找不到可截圖的視窗：\(listing)")
            return
        }
        // 視窗、對話框與彈出視窗各是一個 NSWindow，依位置疊在同一張圖上。
        let others = NSApp.windows.filter { $0 !== window && $0.isVisible && $0.alphaValue > 0 && $0.contentView != nil
            && ($0 === window.attachedSheet || String(describing: type(of: $0)).contains("Popover")) }
        let area = others.reduce(window.frame) { $0.union($1.frame) }
        let view = content.superview ?? content
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(area.width), pixelsHigh: Int(area.height), bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            log("無法建立截圖用的點陣圖")
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(white: 0.5, alpha: 1).setFill()
        CGRect(origin: .zero, size: area.size).fill()
        NSGraphicsContext.restoreGraphicsState()
        for part in [window] + others {
            // 取視窗最外層的檢視，把標題列一起截進來。
            guard let view = part.contentView.map({ $0.superview ?? $0 }),
                  let layer = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: layer)
            let target = part.frame.offsetBy(dx: -area.minX, dy: -area.minY)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            if part !== window {
                // 半透明的材質截不到底色，補上視窗的底色，文字才看得清楚。
                view.effectiveAppearance.performAsCurrentDrawingAppearance { NSColor.windowBackgroundColor.setFill() }
                NSBezierPath(roundedRect: target.insetBy(dx: 1, dy: 1), xRadius: 12, yRadius: 12).fill()
            }
            layer.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        }
        do {
            guard let data = bitmap.representation(using: .png, properties: [:]) else {
                log("無法轉成 PNG")
                return
            }
            try data.write(to: url)
        } catch {
            log("截圖寫入失敗：\(error)")
            return
        }
        let size = window.contentLayoutRect.size
        log("snapshot \(Int(view.bounds.width))x\(Int(view.bounds.height)) content \(Int(size.width))x\(Int(size.height))")
    }
}

/// 逐張量測解碼時間，由 `Scripts/bench.sh decode` 執行並印成表格。
enum DecodeBench {
    struct Report: Encodable {
        struct Row: Encodable {
            let folder: String, name: String
            let megapixels: Double
            /// 毫秒，量 3 次的中位數。`legacy` 是前身 App 的做法：不縮小，把整張原圖解壓。
            let thumbnail: Double, screen: Double, full: Double
            var legacy: Double
        }

        let screenPixelSize: Int
        var rows: [Row] = []
        var failures: [String] = []
        /// 整個程序的記憶體尖峰（MB）。先量完所有圖的三個等級並記下第一個數字，之後才量舊做法。
        var peakMemory = 0.0
        var peakMemoryWithLegacy = 0.0
    }

    @concurrent static func run(folders: [URL], screenPixelSize: Int, output: URL) async {
        var report = Report(screenPixelSize: screenPixelSize)
        var paths: [String] = []
        let thumbnail = ImagePipeline.Configuration().thumbnailPixelSize
        for folder in folders {
            for item in (try? FolderListing.list(folder, pinned: nil, isImage: ImageFormat.canOpen)) ?? [] {
                func level(_ size: Int) throws -> Double {
                    try median { _ = try ImageDecoder.decode(path: item.path, maxPixelSize: size) }
                }
                do {
                    let size = try ImageDecoder.decode(path: item.path, maxPixelSize: thumbnail).pixelSize
                    report.rows.append(.init(
                        folder: folder.lastPathComponent, name: item.name,
                        megapixels: Double(size.width * size.height) / 1_000_000,
                        thumbnail: try level(thumbnail), screen: try level(screenPixelSize),
                        full: try level(ImageDecoder.maximumPixelSize), legacy: 0))
                    paths.append(item.path)
                } catch {
                    report.failures.append("\(item.name)：\(error)")
                }
            }
        }
        report.peakMemory = peakMemory()
        for (index, path) in paths.enumerated() {
            report.rows[index].legacy = median { legacyDecode(path) }
        }
        report.peakMemoryWithLegacy = peakMemory()
        do {
            try JSONEncoder().encode(report).write(to: output)
        } catch {
            DebugHarness.log("量測結果寫入失敗：\(error)")
        }
    }

    private static func legacyDecode(_ path: String) {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return }
        _ = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }

    private static func median(_ body: () throws -> Void) rethrows -> Double {
        let clock = ContinuousClock()
        let times = try (0..<3).map { _ in
            try autoreleasepool { try clock.measure(body) / .milliseconds(1) }
        }
        return times.sorted()[1]
    }

    private static func peakMemory() -> Double {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return status == 0 ? Double(usage.ri_lifetime_max_phys_footprint) / 1_048_576 : 0
    }
}

/// 量測輸出的時間與記憶體，由 `Scripts/bench.sh export` 執行並印成表格。
enum ExportBench {
    struct Report: Encodable {
        struct Row: Encodable {
            let name: String, job: String
            let megapixels: Double
            /// 毫秒，量 3 次的中位數。包含解碼、編碼與寫檔。
            let time: Double
            /// 期間整個程序的記憶體用量最高到多少（MB）。
            let peakMemory: Double
            /// 輸出的檔案大小（MB）。
            let fileSize: Double
        }

        var rows: [Row] = []
        var failures: [String] = []
        /// 開始之前的記憶體用量（MB）。
        var idleMemory = 0.0
        /// 標記的計算（毫秒），見 `measureMarkups`。
        var markups: [String: Double] = [:]
    }

    @concurrent static func run(folder: URL, output: URL) async {
        // App 在背景久了會被放慢，後面的數字會差好幾倍。
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "量測")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        var report = Report()
        report.idleMemory = memory()
        let work = output.deletingLastPathComponent().appendingPathComponent("export-bench", isDirectory: true)
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        var urls = ((try? FolderListing.list(folder, pinned: nil, isImage: ImageFormat.canOpen)) ?? []).map { URL(fileURLWithPath: $0.path) }

        // 規格 E3 用的是 2400 萬像素的 JPEG，測試圖沒有，從 4800 萬像素的那張裁一塊。
        if let large = urls.first(where: { $0.lastPathComponent == "large_8000x6000.jpg" }) {
            let url = work.appendingPathComponent("cropped_6000x4000.jpg")
            do {
                let source = try await ExportSource.load(path: large.path)
                var plan = ExportPlan(source: source, edit: nil, settings: ExportSettings())
                plan.crop = CropRect(x: 1000, y: 1000, width: 6000, height: 4000)
                plan.outputSize = PixelSize(width: 6000, height: 4000)
                try await ImageExporter.write(plan, from: large.path, to: url)
                urls.insert(url, at: 0)
            } catch {
                report.failures.append("\(url.lastPathComponent)：\(error)")
            }
        }

        for url in urls {
            do {
                let source = try await ExportSource.load(path: url.path)
                var jobs = OutputFormat.writable.map {
                    ($0.rawValue, ExportPlan(source: source, edit: nil, settings: ExportSettings(format: .format($0))))
                }
                let size = source.pixelSize
                let half = EditState(imageSize: size).dragging(.resize(.right), by: CGSize(width: -size.width / 2, height: 0))
                jobs.append(("half2048", ExportPlan(source: source, edit: half, settings: ExportSettings(size: .longSide(2048), format: .format(.jpeg)))))
                // 規格 K4。
                if url.lastPathComponent == "cropped_6000x4000.jpg" {
                    let edit = sampleMarkups(canvas: size).reduce(EditState(imageSize: size)) { $0.adding($1) }
                    jobs.insert(("markups20", ExportPlan(source: source, edit: edit, settings: ExportSettings(format: .format(.jpeg)))), at: 1)
                }
                for (name, plan) in jobs {
                    let result = try await measure(plan, url, in: work)
                    report.rows.append(.init(name: url.lastPathComponent, job: name, megapixels: Double(size.width * size.height) / 1_000_000,
                                             time: result.time, peakMemory: result.memory, fileSize: result.size))
                }
                if url.lastPathComponent == "cropped_6000x4000.jpg" { report.markups = try await measureMarkups(url) }
            } catch {
                report.failures.append("\(url.lastPathComponent)：\(error)")
            }
        }
        do {
            try JSONEncoder().encode(report).write(to: output)
        } catch {
            DebugHarness.log("量測結果寫入失敗：\(error)")
        }
    }

    /// 20 個標記：每一種工具都有，其中 2 個馬賽克、2 筆各 2000 個點的手繪。
    static func sampleMarkups(canvas: PixelSize) -> [Markup] {
        let width = Double(canvas.width), height = Double(canvas.height)
        func point(_ x: Double, _ y: Double) -> MarkupPoint { MarkupPoint(x: x * width, y: y * height) }
        func rect(_ x: Double, _ y: Double) -> MarkupRect { MarkupRect(point(x, y), point(x + 0.2, y + 0.2)) }
        /// 繞著整張圖來回的一筆，沒有精簡過。
        func scribble(_ phase: Double, _ count: Int) -> [MarkupPoint] {
            (0..<count).map { i in
                let t = Double(i) / Double(count)
                return point(0.05 + 0.9 * t, 0.5 + 0.4 * sin(t * 60 + phase))
            }
        }
        var shapes: [(MarkupShape, MarkupColor)] = [
            (.pen(scribble(0, 2000)), .red), (.pen(scribble(1.5, 2000)), .blue),
            (.mosaic(CropRect(x: canvas.width / 10, y: canvas.height / 10, width: canvas.width / 2, height: canvas.height / 2)), .red),
            (.mosaic(CropRect(x: canvas.width / 2, y: canvas.height / 2, width: canvas.width / 3, height: canvas.height / 3)), .red),
            (.highlighter(scribble(3, 200)), .yellow), (.highlighter([point(0.1, 0.8), point(0.9, 0.82)]), .yellow),
        ]
        for i in 0..<3 {
            let x = 0.1 + 0.25 * Double(i)
            shapes += [(.arrow(from: point(x, 0.1), to: point(x + 0.2, 0.4)), .red), (.line(from: point(x, 0.9), to: point(x + 0.2, 0.6)), .green),
                       (.rectangle(rect(x, 0.2)), .orange), (.ellipse(rect(x, 0.6)), .purple)]
        }
        let markups = shapes.map { Markup(shape: $0.0, style: MarkupStyle(color: $0.1)) }
        return markups + ["Hello 標記\n第二行", "日本語 😀🎉"].enumerated().compactMap {
            Markup.text($1, at: point(0.2, 0.3 + 0.3 * Double($0)).cgPoint, style: MarkupStyle(size: .large), canvas: canvas)
        }
    }

    /// 標記的計算：畫一筆、點擊判定、馬賽克的預覽。
    private static func measureMarkups(_ url: URL) async throws -> [String: Double] {
        let clock = ContinuousClock()
        func median(_ count: Int, _ body: () -> Void) -> Double {
            (0..<count).map { _ in clock.measure(body) / .milliseconds(1) }.sorted()[count / 2]
        }
        let decoded = try ImageDecoder.decode(path: url.path, maxPixelSize: ImageDecoder.maximumPixelSize)
        let canvas = decoded.pixelSize
        var result: [String: Double] = [:]

        // 每一步相隔比精簡的距離遠，2000 個點都會留下來。
        guard var draft = MarkupDraft(tool: .pen, at: CGPoint(x: 10, y: 10), style: MarkupStyle(), canvas: canvas) else { return [:] }
        for i in 1..<2000 { draft.move(to: CGPoint(x: 10 + Double(i % 1000) * 5, y: 10 + Double(i)), shift: false) }
        var step = 0.0
        result["addPoint"] = median(101) {
            step += 5
            draft.move(to: CGPoint(x: 10 + step, y: 2010), shift: false)
        }
        guard let stroke = draft.markup, case .pen(let points) = stroke.shape else { return [:] }
        result["points"] = Double(points.count)
        result["strokePath"] = median(21) { _ = StrokeCurve.path(points, lineWidth: 15) }

        // 100 個物件，其中 5 筆各 2000 個點；點在什麼都沒有的地方，全部都要檢查一次。
        let samples = sampleMarkups(canvas: canvas)
        var markups = Array(repeating: samples[0], count: 5)
        while markups.count < 100 { markups += samples.filter { $0.tool != .pen && $0.tool != .mosaic }.prefix(100 - markups.count) }
        let miss = CGPoint(x: Double(canvas.width) * 0.03, y: Double(canvas.height) * 0.5)
        result["hitTestObjects"] = Double(markups.count)
        result["hitTest"] = median(21) { if markups.hit(at: miss, scale: 0.3, canvas: canvas) != nil { DebugHarness.log("量測的位置不該點到東西") } }

        // 佔畫面四分之一的馬賽克。完整解析度與螢幕等級各量一次。
        let rect = CropRect(x: canvas.width / 5, y: canvas.height / 5, width: canvas.width / 2, height: canvas.height / 2)
        let screen = try ImageDecoder.decode(path: url.path, maxPixelSize: 1920)
        for (name, image) in [("mosaicPreviewFull", decoded.image), ("mosaicPreviewScreen", screen.image)] {
            var times: [Double] = []
            for _ in 0..<11 {
                let start = clock.now
                _ = await MosaicPreview.make(rect: rect, image: image, imageSize: canvas, rotation: .none)
                times.append((clock.now - start) / .milliseconds(1))
            }
            result[name] = times.sorted()[5]
        }
        return result
    }

    private static func measure(_ plan: ExportPlan, _ url: URL, in work: URL) async throws -> (time: Double, memory: Double, size: Double) {
        // 系統只記整個程序的最高值，不能歸零，所以自己取樣。
        let sampler = Task.detached {
            var peak = 0.0
            while !Task.isCancelled {
                peak = max(peak, memory())
                try? await Task.sleep(for: .milliseconds(3))
            }
            return peak
        }
        defer { sampler.cancel() }
        var times: [Double] = [], size = 0.0
        for _ in 0..<3 {
            let output = work.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: output) }
            let clock = ContinuousClock(), start = clock.now
            try await ImageExporter.write(plan, from: url.path, to: output)
            times.append((clock.now - start) / .milliseconds(1))
            size = Double(try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) / 1_048_576
        }
        sampler.cancel()
        return (times.sorted()[1], await sampler.value, size)
    }

    private static func memory() -> Double {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        return status == 0 ? Double(usage.ri_phys_footprint) / 1_048_576 : 0
    }
}
#endif
