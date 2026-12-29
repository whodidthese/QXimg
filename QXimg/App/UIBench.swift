#if DEBUG
import AppKit

/// 在真正的 App 裡量測切換、開檔與記憶體，由 `Scripts/bench.sh ui` 執行並印出摘要。時間的單位是毫秒。
///
/// 切換經過 `AppState.show(at:)`，和按鍵走同一條路徑。「圖層更新」是畫布的圖層內容換成新圖的那一刻；
/// 「主執行緒忙的時間」另外包含 SwiftUI 更新標題與縮圖列、把圖層交給系統合成的時間。
/// 不能只量到第一次空出來：SwiftUI 的更新有時緊接著做，有時等到下一格畫面才做，量到的會是兩種完全不同的數字。
@MainActor
enum UIBench {
    struct Report: Encodable {
        struct Sample: Encodable {
            let name: String
            var times: [Double]
        }

        struct Folder: Encodable {
            let files: Int
            /// 各量 5 次：從開檔要求到第一張圖出現、到清單完成。
            var firstImage: [Double] = []
            var list: [Double] = []
        }

        struct Burst: Encodable {
            var lastImage = 0.0
            /// 過程中圖層更新了幾次，以及解碼了幾張螢幕等級的圖。
            var shown = 0
            var decoded = 0
        }

        var screenPixelSize = 0
        var preloaded: [Double] = []
        /// 切換之後 50 毫秒內，主執行緒總共忙了多久。
        var preloadedBusy: [Double] = []
        var uncached: [Sample] = []
        var folders: [Folder] = []
        /// MB，每切換 10 張記錄一次。第一個數字是開始之前。
        var memory: [Double] = []
        var bursts: [Burst] = []
        /// 放大到 100%、換成完整解析度的期間，主執行緒單次被佔住的最長時間。
        var fullResolution: [Sample] = []
        /// 各階段主執行緒單次被佔住的最長時間。
        var longestStall: [String: Double] = [:]
        var blankCount = 0
        /// 工作空間與網格（`--bench-part workspace`）。
        var workspace: Workspace?
        /// 編輯面板（`--bench-part edit`）。
        var edit: Edit?

        struct Edit: Encodable {
            /// 每一次旋轉到主執行緒空出來（圖層已經交給系統合成）。
            var rotate: [Double] = []
            var rotateZoomed: [Double] = []
            /// 拖曳期間解了幾張螢幕等級的圖。
            var decodesWhileDragging = 0
            /// 2400 萬像素的 JPEG，從 ⌘E 到檔案寫好。
            var export: [Double] = []
            /// K1 那一筆實際留下幾個點。
            var strokePoints = 0
            /// 馬賽克：每一次拖曳事件到畫面上是那個範圍（或更新的範圍）的預覽。
            var mosaicDelay: [Double] = []
            var mosaicDelayFull: [Double] = []
            /// 2400 萬像素加 20 個標記，從 ⌘C 到剪貼簿有內容。
            var copy: [Double] = []
        }

        struct Workspace: Encodable {
            /// 每一輪從 ⌘D 到複製完成，以及這段期間每次切換（沒有預載的圖）到圖層更新。
            var copy: [Double] = []
            var switching: [Double] = []
            /// 從指令到看得到的項目都建立、主執行緒空出來；以及到它們的縮圖都出現。
            var enterGrid: [Double] = []
            var gridThumbnails: [Double] = []
            var gridItems = 0
            /// MB：進入前，以及三種大小各捲完一輪。
            var gridMemory: [Double] = []
            /// 1000 個檔案的工作空間：第一次讀取，以及之後再打開面板。
            var openTab: [Double] = []
            var reopenTab: [Double] = []
        }
    }

    private static let clock = ContinuousClock()
    private static var app: AppState { AppState.shared }
    private static var report = Report()

    /// - Parameter part: `closed` 是面板關著的 P1 到 P5；`panel` 是同樣的項目，但開著 1000 個檔案的工作空間分頁；
    ///   `workspace` 是加入、網格與工作空間分頁；`edit` 是拖曳裁切框、旋轉與匯出。
    static func run(part: String, samples: URL, work: URL, output: URL) async {
        guard let canvas = findCanvas() else { return DebugHarness.log("找不到畫布") }
        // 量測時 App 在背景。約半分鐘後系統會讓背景 App「小睡」，計時器變成每 30 到 60 毫秒才跑一次，
        // 看起來像主執行緒被佔住。使用者看圖時 App 在前景，沒有這回事。
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "量測")
        defer { ProcessInfo.processInfo.endActivity(activity) }
        report.screenPixelSize = Int(max(NSScreen.main?.frame.width ?? 0, NSScreen.main?.frame.height ?? 0)
            * (NSScreen.main?.backingScaleFactor ?? 1))
        do {
            let large = samples.appendingPathComponent("large"), basic = samples.appendingPathComponent("basic")
            if part == "workspace" {
                await workspace(large, basic, work, canvas)
                report.blankCount = canvas.blankCount
                return try JSONEncoder().encode(report).write(to: output)
            }
            if part == "edit" {
                await edit(large, work, canvas)
                report.blankCount = canvas.blankCount
                return try JSONEncoder().encode(report).write(to: output)
            }
            if part == "panel" {
                app.setWorkspace(try await links(to: contents(basic), 1000, in: work, "workspace"))
                app.setPanel(.workspace)
                await wait { app.workspace.items.count == 1000 }
                await waitForPreload()
            }
            await measureStalls("預載後切換") { await preloaded(try? await links(to: [basic.appendingPathComponent("photo_3000x2000.jpg")], 51, in: work, "p1"), canvas) }
            await measureStalls("沒有預載") { await uncached(large, basic, work, canvas) }
            await measureStalls("快速連續切換") { await burst(large, work, canvas) }
            await measureStalls("換成完整解析度") { await fullResolution(large, canvas) }
            await measureStalls("1 萬個檔案的資料夾") { await folders(basic, work, canvas) }
            await measureStalls("瀏覽 200 張") { await memory(large, work) }
            report.blankCount = canvas.blankCount
            try JSONEncoder().encode(report).write(to: output)
        } catch {
            DebugHarness.log("量測失敗：\(error)")
        }
    }

    static func findCanvas() -> ImageCanvasView? {
        func find(_ view: NSView) -> ImageCanvasView? {
            (view as? ImageCanvasView) ?? view.subviews.lazy.compactMap(find).first
        }
        return app.windowController.window?.contentView.flatMap(find)
    }

    /// P1：等前後都預載好再切換，連續 50 次。
    private static func preloaded(_ folder: URL?, _ canvas: ImageCanvasView) async {
        guard let folder else { return }
        await open(folder)
        for _ in 0..<50 {
            await waitForPreload()
            let start = clock.now
            var updated: ContinuousClock.Instant?
            canvas.onContents = { updated = updated ?? clock.now }
            app.step(1)
            var busy = 0.0, began: ContinuousClock.Instant? = start
            let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue
            let observer = CFRunLoopObserverCreateWithHandler(nil, activities, true, 3_000_000) { _, activity in
                if activity == .afterWaiting { began = clock.now } else if let from = began {
                    busy += milliseconds(from, clock.now)
                    began = nil
                }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            await wait { updated != nil }
            try? await clock.sleep(until: start + .milliseconds(50), tolerance: .zero)
            CFRunLoopObserverInvalidate(observer)
            report.preloaded.append(milliseconds(start, updated ?? clock.now))
            report.preloadedBusy.append(busy)
        }
        canvas.onContents = nil
    }

    /// P2：跳到遠處沒有預載的圖，每一張 5 次。中間隔著很多小圖，離開後快取就會淘汰。
    private static func uncached(_ large: URL, _ basic: URL, _ work: URL, _ canvas: ImageCanvasView) async {
        let photo = basic.appendingPathComponent("photo_3000x2000.jpg")
        for file in contents(large) + [photo] {
            guard let folder = try? await links(to: [basic.appendingPathComponent("small_64x48.png")], 20, in: work, "p2-" + file.lastPathComponent),
                  (try? FileManager.default.linkItem(at: file, to: folder.appendingPathComponent("z." + file.pathExtension))) != nil
            else { continue }
            await open(folder)
            var sample = Report.Sample(name: file.lastPathComponent, times: [])
            for _ in 0..<5 {
                app.show(at: 0)
                await DebugHarness.settle()
                await waitForPreload()
                let start = clock.now
                var updated: ContinuousClock.Instant?
                canvas.onContents = { updated = updated ?? clock.now }
                app.show(at: app.items.count - 1)
                await wait { updated != nil }
                sample.times.append(milliseconds(start, updated ?? clock.now))
            }
            canvas.onContents = nil
            report.uncached.append(sample)
        }
    }

    /// 每 30 毫秒切換一次，連續 40 張，都沒有預載過。用三種大圖混合，每輪換一批路徑。
    private static func burst(_ large: URL, _ work: URL, _ canvas: ImageCanvasView) async {
        for round in 0..<5 {
            guard let folder = try? await links(to: contents(large), 60, in: work, "burst-\(round)") else { return }
            await open(folder)
            await waitForPreload()
            var result = Report.Burst()
            let decodedBefore = app.pipeline.screenDecodeCount
            canvas.onContents = { result.shown += 1 }
            var next = clock.now
            for _ in 0..<40 {
                next = next + .milliseconds(30)
                try? await clock.sleep(until: next, tolerance: .zero)
                app.step(1)
            }
            let start = clock.now
            await wait { app.displayed?.item == app.current }
            result.lastImage = milliseconds(start, clock.now)
            canvas.onContents = nil
            result.decoded = app.pipeline.screenDecodeCount - decodedBefore
            report.bursts.append(result)
            await waitForPreload()
        }
    }

    private static func fullResolution(_ large: URL, _ canvas: ImageCanvasView) async {
        await open(large)
        for index in app.items.indices {
            app.show(at: index)
            await DebugHarness.settle()
            await waitForPreload()
            let before = longest
            longest = 0
            var isUpdated = false
            canvas.onContents = { isUpdated = true }
            app.setZoom(.scale(1))
            await wait { isUpdated }
            canvas.onContents = nil
            // 圖層交給系統合成的工作可能分散在換圖之後的幾輪。
            try? await clock.sleep(for: .milliseconds(300))
            report.fullResolution.append(.init(name: app.current?.name ?? "", times: [longest]))
            longest = max(longest, before)
        }
    }

    /// P4：同一張圖放在 10 個與 1 萬個檔案的資料夾裡。
    private static func folders(_ basic: URL, _ work: URL, _ canvas: ImageCanvasView) async {
        for count in [10, 10_000] {
            guard let folder = try? await links(to: [basic.appendingPathComponent("photo_3000x2000.jpg")], count, in: work, "p4-\(count)") else { return }
            var result = Report.Folder(files: count)
            let files = [2, 4, 6, 8, 9].map { folder.appendingPathComponent(name($0, "jpg")) }
            for file in files {
                await open(basic)
                await waitForPreload()
                let start = clock.now
                var updated: ContinuousClock.Instant?
                canvas.onContents = { updated = updated ?? clock.now }
                app.open(urls: [file])
                var listed: ContinuousClock.Instant?
                await wait {
                    if listed == nil, !app.isOpening { listed = clock.now }
                    return updated != nil && listed != nil
                }
                result.firstImage.append(milliseconds(start, updated ?? clock.now))
                result.list.append(milliseconds(start, listed ?? clock.now))
                canvas.onContents = nil
            }
            report.folders.append(result)
        }
    }

    /// P5：200 個不同的路徑依序看過一輪。
    private static func memory(_ large: URL, _ work: URL) async {
        guard let folder = try? await links(to: contents(large), 200, in: work, "p5") else { return }
        report.memory.append(footprint())
        await open(folder)
        for index in 1..<200 {
            app.step(1)
            await DebugHarness.settle()
            if index % 10 == 9 { report.memory.append(footprint()) }
        }
    }

    // MARK: 工作空間與網格

    private static func workspace(_ large: URL, _ basic: URL, _ work: URL, _ canvas: ImageCanvasView) async {
        var result = Report.Workspace()
        await copying(large, basic, work, canvas, &result)
        await grid(basic, work, &result)
        await tab(basic, work, &result)
        report.workspace = result
    }

    /// ⌘D 複製 200 MB 的檔案時一直切換圖片。不用 clone，內容真的會寫一遍。
    private static func copying(_ large: URL, _ basic: URL, _ work: URL, _ canvas: ImageCanvasView, _ result: inout Report.Workspace) async {
        guard let folder = try? await links(to: contents(basic), 60, in: work, "copy-from"),
              let inbox = try? await links(to: [], 0, in: work, "copy-inbox"),
              (try? await inflate(basic.appendingPathComponent("photo_3000x2000.jpg"), to: folder.appendingPathComponent("00000-big.jpg"))) != nil else { return }
        app.setWorkspace(inbox)
        await open(folder)
        var switching: [Double] = []
        for _ in 0..<3 {
            app.show(at: app.items.firstIndex { $0.name == "00000-big.jpg" } ?? 0)
            await DebugHarness.settle()
            await waitForPreload()
            var isDone = false, copied = clock.now
            let start = clock.now
            await measureStalls("⌘D 複製 200 MB", keepsLongest: true) {
                FileTransfer.$allowsClone.withValue(false) { app.perform(.addToWorkspace) }
                let task = app.fileTask
                Task { await task?.value; copied = clock.now; isDone = true }
                var index = 5
                while !isDone, index < app.items.count {
                    let begin = clock.now
                    var updated: ContinuousClock.Instant?
                    canvas.onContents = { updated = updated ?? clock.now }
                    app.show(at: index)
                    await wait { updated != nil || isDone && app.displayed?.item == app.current }
                    if let updated { switching.append(milliseconds(begin, updated)) }
                    index += 5
                }
                await wait { isDone }
            }
            canvas.onContents = nil
            result.copy.append(milliseconds(start, copied))
            app.perform(.undo)
            await app.fileTask?.value
        }
        result.switching = switching
    }

    /// 把檔案補到 200 MB。JPEG 結尾之後的內容不影響解碼。
    @concurrent private static func inflate(_ source: URL, to target: URL) async throws {
        try FileManager.default.copyItem(at: source, to: target)
        let handle = try FileHandle(forWritingTo: target)
        defer { try? handle.close() }
        try handle.seekToEnd()
        var block = Data(count: 1 << 20)
        for index in 0..<200 {
            block[0] = UInt8(index)
            try handle.write(contentsOf: block)
        }
    }

    private static func grid(_ basic: URL, _ work: URL, _ result: inout Report.Workspace) async {
        let sources = ["photo_3000x2000.jpg", "alpha_800x600.png", "photo.heic", "wide_p3.png"].map(basic.appendingPathComponent)
        guard let folder = try? await links(to: sources, 10_000, in: work, "grid") else { return }
        await open(folder)
        await waitForPreload()
        result.gridMemory.append(footprint())
        func collection() -> NSCollectionView? { find(GridCollectionView.self) }
        func isReady() -> Bool { collection().map { !$0.visibleItems().isEmpty } == true }
        func hasPictures() -> Bool { collection().map { view in !view.visibleItems().isEmpty && view.visibleItems().allSatisfy { ($0 as? GridItem)?.image != nil } } == true }
        for position in [0, 2500, 5000, 7500, 9999] {
            app.show(at: position)
            await DebugHarness.settle()
            await waitForPreload()
            await measureStalls("進入 1 萬張的網格", keepsLongest: true) {
                let start = clock.now
                app.perform(.toggleGrid)
                await wait { isReady() }
                await nextIdle()
                result.enterGrid.append(milliseconds(start, clock.now))
                await wait(timeout: 20) { hasPictures() }
                result.gridThumbnails.append(milliseconds(start, clock.now))
            }
            if position != 9999 { app.perform(.toggleGrid); await nextIdle() }
        }
        guard let view = collection(), let scroll = view.enclosingScrollView else { return }
        // 三種大小都捲 6 秒，每 1/60 秒捲 120 點，約是快速滑動觸控板的速度。
        // 第一輪從頭開始，之後每一輪換一段，看記憶體會不會一直往上。
        for (round, size) in (0..<5).flatMap({ round in [GridSize.small, .medium, .large].map { (round, $0) } }) {
            app.gridSize = size
            await nextIdle()
            let top = view.frame.height * Double(round) / 5
            scroll.contentView.scroll(to: CGPoint(x: 0, y: top))
            await nextIdle()
            await measureStalls("連續捲動網格", keepsLongest: true) {
                var next = clock.now
                for step in 1...360 {
                    next = next + .microseconds(16_667)
                    try? await clock.sleep(until: next, tolerance: .zero)
                    scroll.contentView.scroll(to: CGPoint(x: 0, y: top + Double(step) * 120))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
            result.gridItems = max(result.gridItems, view.subviews.count)
            result.gridMemory.append(footprint())
            // 跳到最後，再跳回中間。
            await measureStalls("跳到遠處的網格", keepsLongest: true) {
                for fraction in [1.0, 0.5, 0.75, 0.25] {
                    scroll.contentView.scroll(to: CGPoint(x: 0, y: (view.frame.height - scroll.contentView.bounds.height) * fraction))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    await nextIdle()
                    try? await clock.sleep(for: .milliseconds(200))
                }
            }
        }
        app.gridSize = .medium
        app.perform(.toggleGrid)
    }

    private static func tab(_ basic: URL, _ work: URL, _ result: inout Report.Workspace) async {
        await open(basic)
        func isReady() -> Bool {
            guard let table = find(PanelTableView.self) else { return false }
            return table.numberOfRows == 1000 && table.rows(in: table.visibleRect).length > 0
        }
        for round in 0..<5 {
            guard let folder = try? await links(to: contents(basic), 1000, in: work, "tab-\(round)") else { return }
            app.setPanel(nil)
            app.setWorkspace(folder)
            await nextIdle()
            await measureStalls("打開 1000 個檔案的工作空間", keepsLongest: true) {
                let start = clock.now
                app.setPanel(.workspace)
                await wait { isReady() }
                await nextIdle()
                result.openTab.append(milliseconds(start, clock.now))
                app.setPanel(nil)
                await nextIdle()
                let again = clock.now
                app.setPanel(.workspace)
                await wait { isReady() }
                await nextIdle()
                result.reopenTab.append(milliseconds(again, clock.now))
            }
        }
        if let table = find(PanelTableView.self), let scroll = table.enclosingScrollView {
            await measureStalls("捲動工作空間分頁") {
                var next = clock.now
                for step in 1...240 {
                    next = next + .microseconds(16_667)
                    try? await clock.sleep(until: next, tolerance: .zero)
                    scroll.contentView.scroll(to: CGPoint(x: 0, y: Double(step) * 120))
                    scroll.reflectScrolledClipView(scroll.contentView)
                }
            }
        }
    }

    // MARK: 編輯

    private static func edit(_ large: URL, _ work: URL, _ canvas: ImageCanvasView) async {
        var result = Report.Edit()
        await open(large.appendingPathComponent("large_8000x6000.jpg"))
        app.setEditPanel(true)
        await waitForPreload()
        await wait { app.exportPreview != nil }
        await nextIdle()

        // E1：每 1/120 秒一個滑鼠事件，繞著圈拖角落、拖邊與移動，各 3 秒。
        func mouse(_ type: NSEvent.EventType, _ point: CGPoint) {
            guard let window = canvas.window, let event = NSEvent.mouseEvent(
                with: type, location: canvas.convert(point, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { return }
            switch type {
            case .leftMouseDown: canvas.mouseDown(with: event)
            case .leftMouseDragged: canvas.mouseDragged(with: event)
            default: canvas.mouseUp(with: event)
            }
        }
        func drag() async {
            for (ratio, x, y) in [(CropRatio.free, 0.0, 1.0), (.landscape16x9, 1.0, 0.0), (.free, 1.0, 0.5), (.free, 0.5, 0.5)] {
                app.setCropRatio(ratio)
                await nextIdle()
                guard let frame = canvas.cropGeometry?.frame else { return }
                let start = CGPoint(x: frame.minX + frame.width * x, y: frame.minY + frame.height * y)
                mouse(.leftMouseDown, start)
                var next = clock.now
                for step in 0..<360 {
                    next = next + .microseconds(8_333)
                    try? await clock.sleep(until: next, tolerance: .zero)
                    let angle = Double(step) / 30
                    mouse(.leftMouseDragged, CGPoint(x: start.x + (cos(angle) - 1) * 120 * (x - 0.25), y: start.y + sin(angle) * 90))
                }
                mouse(.leftMouseUp, start)
            }
        }
        let decodes = app.pipeline.screenDecodeCount
        await measureStalls("E1 拖曳裁切框", keepsLongest: true) { await drag() }
        app.setZoom(.scale(1))
        await wait { canvas.contents?.width == 8000 }
        await nextIdle()
        try? await clock.sleep(for: .milliseconds(500))
        app.setZoom(.fit)
        await nextIdle()
        await measureStalls("E1 拖曳裁切框（完整解析度）", keepsLongest: true) { await drag() }
        result.decodesWhileDragging = app.pipeline.screenDecodeCount - decodes

        // E2
        func rotate() async -> [Double] {
            var times: [Double] = []
            for index in 0..<20 {
                try? await clock.sleep(for: .milliseconds(50))
                let start = clock.now
                app.perform(index % 5 == 4 ? .rotateLeft : .rotateRight)
                await nextIdle()
                times.append(milliseconds(start, clock.now))
            }
            return times
        }
        await measureStalls("E2 旋轉") { result.rotate = await rotate() }
        app.setZoom(.scale(1))
        await nextIdle()
        await measureStalls("E2 旋轉（放大到 100%）") { result.rotateZoomed = await rotate() }

        // E3：測試圖沒有 2400 萬像素的 JPEG，先從 4800 萬像素的那張裁一塊。
        guard let inbox = try? await links(to: [], 0, in: work, "export"), let source = try? await photo(large, in: work) else { return }
        app.setWorkspace(inbox)
        await open(source)
        await waitForPreload()
        await measureStalls("E3 匯出 2400 萬像素的 JPEG", keepsLongest: true) {
            for _ in 0..<5 {
                let start = clock.now
                app.perform(.export)
                await app.fileTask?.value
                result.export.append(milliseconds(start, clock.now))
            }
        }
        await open(large.appendingPathComponent("large_8000x6000.jpg"))
        app.editSettings.format = .format(.png)
        await measureStalls("E3 匯出 4800 萬像素的 PNG") {
            app.perform(.export)
            await app.fileTask?.value
        }
        await markup(canvas, mouse, &result)

        // ⌘C 排在最後。拷貝大圖之後約 30 秒，主執行緒常有一次 13 到 20 毫秒的停頓，排在前面會落在 K1 裡（見 measurements.md）。
        await open(source)
        await waitForPreload()
        if let edit = app.edit { app.change(to: ExportBench.sampleMarkups(canvas: edit.canvasSize).reduce(edit) { $0.adding($1) }, from: edit) }
        await nextIdle()
        await measureStalls("⌘C 2400 萬像素加 20 個標記") {
            for _ in 0..<5 {
                let start = clock.now, count = app.pasteboard.changeCount
                app.perform(.copyImage)
                await app.fileTask?.value
                if app.pasteboard.changeCount != count { result.copy.append(milliseconds(start, clock.now)) }
            }
            await nextIdle()
        }
        report.edit = result
    }

    /// K1 到 K3。滑鼠事件每 1/120 秒一個。
    private static func markup(_ canvas: ImageCanvasView, _ mouse: (NSEvent.EventType, CGPoint) -> Void, _ result: inout Report.Edit) async {
        await waitForPreload()
        app.setZoom(.fit)
        app.setCropRatio(.free)
        app.resetCrop()
        await nextIdle()
        guard let size = app.edit?.canvasSize else { return }
        func location(_ pixel: CGPoint) -> CGPoint {
            guard let rect = canvas.geometry?.imageRect(origin: canvas.clipView.bounds.origin, at: canvas.scale) else { return .zero }
            return CGPoint(x: rect.minX + pixel.x / Double(size.width) * rect.width, y: rect.maxY - pixel.y / Double(size.height) * rect.height)
        }
        func pace(_ count: Int, _ step: (Int) -> Void) async {
            var next = clock.now
            for index in 0..<count {
                next = next + .microseconds(8_333)
                try? await clock.sleep(until: next, tolerance: .zero)
                step(index)
            }
        }

        // K1：一筆超過 2000 個點。靠得太近的點不會留下，所以多畫一些。
        app.setMarkupTool(.pen)
        let stroke = MarkupSamples.stroke(points: 2101, in: size).map(location)
        await measureStalls("K1 手繪 2000 多個點") {
            mouse(.leftMouseDown, stroke[0])
            await pace(stroke.count - 1) { mouse(.leftMouseDragged, stroke[$0 + 1]) }
            mouse(.leftMouseUp, stroke[stroke.count - 1])
            await nextIdle()
        }
        if case .pen(let points)? = app.edit?.markups.last?.shape { result.strokePoints = points.count }

        // K3：從左上往右下拉出一個馬賽克，最大約佔畫面四分之一。
        func mosaic() async -> [Double] {
            app.setMarkupTool(.mosaic)
            var waiting: [(rect: CropRect, time: ContinuousClock.Instant)] = [], delays: [Double] = []
            canvas.markupRenderer.onMosaic = { rect in
                guard let index = waiting.lastIndex(where: { $0.rect == rect }) else { return }
                delays += waiting[...index].map { milliseconds($0.time, clock.now) }
                waiting.removeSubrange(...index)
            }
            let start = CGPoint(x: canvas.bounds.width * 0.25, y: canvas.bounds.height * 0.75)
            mouse(.leftMouseDown, start)
            await pace(360) { index in
                let t = 0.55 + 0.45 * sin(Double(index) / 30)
                mouse(.leftMouseDragged, CGPoint(x: start.x + canvas.bounds.width * 0.5 * t, y: start.y - canvas.bounds.height * 0.5 * t))
                if case .mosaic(let rect)? = app.markupDrag?.markup?.shape, waiting.last?.rect != rect { waiting.append((rect, clock.now)) }
            }
            await wait(timeout: 2) { waiting.isEmpty }
            // 一直沒有出現的不能漏掉。
            delays += waiting.map { milliseconds($0.time, clock.now) }
            mouse(.leftMouseUp, start)
            canvas.markupRenderer.onMosaic = nil
            await nextIdle()
            return delays
        }
        await measureStalls("K3 拖曳馬賽克") { result.mosaicDelay = await mosaic() }
        app.setZoom(.scale(1))
        await wait { canvas.contents?.width == 8000 }
        try? await clock.sleep(for: .milliseconds(500))
        app.setZoom(.fit)
        await nextIdle()
        await measureStalls("K3 拖曳馬賽克（完整解析度）") { result.mosaicDelayFull = await mosaic() }

        // K2：再加到 100 個，八種都有。
        app.setMarkupTool(.select)
        while let edit = app.edit, edit.markups.count < 100 {
            let samples = MarkupSamples.all(in: size), room = 100 - edit.markups.count, shift = Double(edit.markups.count) * 6
            let new = samples.prefix(room).map { $0.moved(by: CGSize(width: shift, height: shift), in: size) }
            app.change(to: new.reduce(edit) { $0.adding(Markup(shape: $1.shape, style: $1.style ?? MarkupStyle())) }, from: edit)
        }
        await wait { canvas.markupRenderer.mosaicFrames.values.allSatisfy(\.isCurrent) }
        await nextIdle()
        let middle = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
        await measureStalls("K2 100 個標記，縮放") {
            await pace(360) { index in canvas.magnify(by: exp(cos(Double(index) / 30) * 0.05), at: middle) }
        }
        app.setZoom(.scale(1))
        await nextIdle()
        await measureStalls("K2 100 個標記，捲動") {
            await pace(360) { index in
                canvas.clipView.setBoundsOrigin(CGPoint(x: canvas.clipView.bounds.origin.x + cos(Double(index) / 30) * 20,
                                                        y: canvas.clipView.bounds.origin.y + sin(Double(index) / 30) * 20))
                canvas.scrollView.reflectScrolledClipView(canvas.clipView)
            }
        }
        app.setZoom(.fit)
        await nextIdle()
        await measureStalls("K2 100 個標記，拖曳裁切框") {
            guard let frame = canvas.cropGeometry?.frame else { return }
            let start = CGPoint(x: frame.minX, y: frame.maxY)
            mouse(.leftMouseDown, start)
            await pace(360) { index in
                let angle = Double(index) / 30
                mouse(.leftMouseDragged, CGPoint(x: start.x + (1 - cos(angle)) * 90, y: start.y - (1 - cos(angle)) * 60 + sin(angle) * 20))
            }
            mouse(.leftMouseUp, start)
        }
        await measureStalls("K2 100 個標記，移動一個") {
            guard let markup = app.edit?.markups.last else { return }
            let start = location(CGPoint(x: markup.frame.midX, y: markup.frame.midY))
            mouse(.leftMouseDown, start)
            await pace(240) { index in mouse(.leftMouseDragged, CGPoint(x: start.x + sin(Double(index) / 30) * 80, y: start.y)) }
            mouse(.leftMouseUp, start)
        }

        // 打字：已經有 200 個字，再一個一個打 60 個。
        for (name, content) in [("十行", String(repeating: "標記 markup 文字 200 個。\n", count: 10)), ("一行", String(repeating: "標記 markup 文字 200 個。", count: 11))] {
            for (percent, zoom) in [("符合視窗", ZoomMode.fit), ("400%", .scale(4))] {
                app.setZoom(zoom)
                app.setMarkupTool(.text)
                await nextIdle()
                app.beginTextInput(at: CGPoint(x: size.width / 2, y: size.height / 2), scale: 0.001)
                guard let editor = canvas.textEditor?.textView else { continue }
                editor.insertText(String(content.prefix(200)), replacementRange: editor.selectedRange())
                await nextIdle()
                await measureStalls("打字 200 個字（\(name)，\(percent)）") {
                    for index in 0..<60 {
                        editor.insertText(index % 2 == 0 ? "字" : "a", replacementRange: editor.selectedRange())
                        try? await clock.sleep(for: .milliseconds(25))
                    }
                    await nextIdle()
                }
                app.endTextInput()
                app.undoChange()
                await nextIdle()
            }
        }
    }

    @concurrent private static func photo(_ large: URL, in work: URL) async throws -> URL {
        let original = large.appendingPathComponent("large_8000x6000.jpg"), url = work.appendingPathComponent("photo_6000x4000.jpg")
        var plan = ExportPlan(source: try await ExportSource.load(path: original.path), edit: nil, settings: ExportSettings())
        plan.crop = CropRect(x: 1000, y: 1000, width: 6000, height: 4000)
        plan.outputSize = PixelSize(width: 6000, height: 4000)
        try await ImageExporter.write(plan, from: original.path, to: url)
        return url
    }

    private static func find<T: NSView>(_ type: T.Type) -> T? {
        func search(_ view: NSView) -> T? { (view as? T) ?? view.subviews.lazy.compactMap(search).first }
        return app.windowController.window?.contentView.flatMap(search)
    }

    // MARK: 工具

    /// 目前這個階段主執行緒單次被佔住的最長時間。
    private static var longest = 0.0

    /// 每 2 毫秒排一次工作，記下最長的延遲。
    /// - Parameter keepsLongest: 同一個名稱量好幾次時，留最長的那一次。
    private static func measureStalls(_ name: String, keepsLongest: Bool = false, _ work: () async -> Void) async {
        longest = 0
        var last = clock.now
        let timer = Timer(timeInterval: 0.002, repeats: true) { _ in
            MainActor.assumeIsolated {
                let now = clock.now
                longest = max(longest, milliseconds(last, now) - 2)
                last = now
            }
        }
        timer.tolerance = 0
        RunLoop.main.add(timer, forMode: .common)
        await work()
        timer.invalidate()
        report.longestStall[name] = keepsLongest ? max(longest, report.longestStall[name] ?? 0) : longest
        DebugHarness.log("量測完成：\(name)")
    }

    private static func milliseconds(_ start: ContinuousClock.Instant, _ end: ContinuousClock.Instant) -> Double {
        (end - start) / .milliseconds(1)
    }

    private static func wait(timeout: Double = 10, _ condition: () -> Bool) async {
        let deadline = clock.now + .seconds(timeout)
        while !condition(), clock.now < deadline { try? await clock.sleep(for: .microseconds(500), tolerance: .zero) }
    }

    /// 等主執行緒把這一輪的畫面更新做完。
    private static func nextIdle() async {
        await withCheckedContinuation { continuation in
            // 排在 Core Animation 提交（順序 2000000）之後。
            let observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 3_000_000) { _, _ in
                continuation.resume()
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    private static func open(_ url: URL) async {
        app.open(urls: [url])
        await DebugHarness.settle()
    }

    private static func waitForPreload() async {
        await wait { let s = app.pipeline.statistics; return s.queued == 0 && s.running == 0 }
    }

    private static func contents(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .sorted { $0.path < $1.path }
    }

    nonisolated private static func name(_ index: Int, _ fileExtension: String) -> String { String(format: "%05d.%@", index, fileExtension) }

    /// 用硬連結做出很多不同路徑的檔案，不佔磁碟空間。
    /// 在背景做，才不會算進主執行緒被佔住的時間。
    @concurrent private static func links(to files: [URL], _ count: Int, in work: URL, _ folder: String) async throws -> URL {
        let target = work.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for index in 0..<count {
            let file = files[index % files.count]
            try FileManager.default.linkItem(at: file, to: target.appendingPathComponent(name(index, file.pathExtension)))
        }
        return target
    }

    private static func footprint() -> Double {
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return status == 0 ? Double(usage.ri_phys_footprint) / 1_048_576 : 0
    }
}
#endif
