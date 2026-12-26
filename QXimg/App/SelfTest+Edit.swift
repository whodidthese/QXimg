#if DEBUG
import AppKit
import ImageIO

/// 編輯面板、裁切、旋轉、匯出與另存。
///
/// 匯出的檔名都帶有 `id`，丟進垃圾桶的由 `AppState.didTrash` 記下，全部測完後清掉。
extension SelfTest {
    private static let id = String(UUID().uuidString.prefix(8))
    private static let manager = FileManager.default

    static func testEditing(_ samples: URL, _ work: URL) async {
        app.setWorkspace(nil)
        app.toasts = []
        await testEditPanelAndWindow(samples)
        await testCropping(samples)
        await testRotation(samples)
        await testEditFields(samples)
        await testEditAndGrid(samples)
        await testEditUndo(samples, work)
        await testExport(samples, work)
        await testExportAnimation(samples, work)
        await testSaveAs(samples, work)
        await testExportFailures(samples, work)
        await testCleaning(samples, work)
        app.setEditPanel(false)
        app.setWorkspace(nil)
    }

    /// 最後一步：按了匯出馬上結束 App。`Scripts/selftest.sh` 在 App 結束後檢查檔案有沒有寫完。
    static func exportBeforeQuitting(_ samples: URL, _ work: URL) async {
        let target = makeFolder(work, "quit")
        app.setWorkspace(target)
        await open(samples.appendingPathComponent("large/large_8000x6000.jpg"))
        app.editSettings.format = .format(.png)
        press(14, "e", .command)
        check("結束 App 前的匯出：還在進行", app.pendingExports == 1 && listing(target).allSatisfy { $0.hasPrefix(".") }, "\(listing(target))")
    }

    // MARK: 工具

    private static func makeFolder(_ work: URL, _ name: String, _ files: [(URL, String)] = []) -> URL {
        let folder = work.appendingPathComponent(name, isDirectory: true)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        for (source, name) in files { try? manager.copyItem(at: source, to: folder.appendingPathComponent(name)) }
        return folder
    }
    private static func data(_ url: URL) -> Data? { try? Data(contentsOf: url) }
    private static func exists(_ url: URL) -> Bool { manager.fileExists(atPath: url.path) }
    /// 包含隱藏檔。
    private static func listing(_ folder: URL) -> [String] { ((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).sorted() }
    private static var message: String { app.toasts.first?.message ?? "" }

    @discardableResult
    private static func run(_ handled: Bool) async -> Bool {
        await app.fileTask?.value
        await DebugHarness.settle()
        return handled
    }
    @discardableResult private static func undo() async -> Bool { await run(press(6, "z", .command)) }
    @discardableResult private static func redo() async -> Bool { await run(press(6, "Z", [.command, .shift])) }
    @discardableResult private static func export() async -> Bool { await run(press(14, "e", .command)) }
    /// ⇧⌘S 先在背景讀原檔的資訊才跳出對話框。
    @discardableResult private static func saveAs() async -> Bool {
        let handled = press(1, "S", [.command, .shift])
        _ = await waitUntil { !app.isPreparingSave }
        return await run(handled)
    }
    private static func rotateRight() -> Bool { press(15, "r", .command) }
    private static func rotateLeft() -> Bool { press(37, "l", .command) }

    private static func resetSettings() {
        let settings = app.editSettings
        (settings.sizeMode, settings.longSide, settings.percent, settings.format, settings.quality) = (.original, 2048, 50, .original, 90)
        settings.saveFolder = nil
    }

    private static var edit: EditState { app.edit ?? EditState(imageSize: PixelSize(width: 1, height: 1)) }
    private static var editStatus: String { "\(app.edit.map { "\($0.rotation) \($0.crop) \($0.ratio)" } ?? "nil") \(status)" }

    /// 框在圖片內、大小合理，而且符合比例。
    private static func isValid(_ state: EditState) -> Bool {
        let crop = state.crop, canvas = state.canvasSize
        guard crop.x >= 0, crop.y >= 0, crop.width >= 16, crop.height >= 16,
              crop.x + crop.width <= canvas.width, crop.y + crop.height <= canvas.height else { return false }
        return state.ratio.units.map { crop.width * $0.height == crop.height * $0.width } ?? true
    }

    /// 控制點（`nil` 是框的中央）在畫布上的位置。
    private static func point(_ handle: CropHandle?) -> CGPoint {
        guard let geometry = canvas.cropGeometry else { return .zero }
        guard let handle else { return CGPoint(x: geometry.frame.midX, y: geometry.frame.midY) }
        return CGPoint(x: geometry.frame.minX + geometry.frame.width * Double(handle.horizontal + 1) / 2,
                       y: geometry.frame.maxY - geometry.frame.height * Double(handle.vertical + 1) / 2)
    }

    /// 用滑鼠從 `start` 拖動。`y` 向下為正。
    private static func drag(from start: CGPoint, x: Double, y: Double, releases: Bool = true) {
        mouse(.leftMouseDown, at: start)
        for step in 1...4 { mouse(.leftMouseDragged, at: CGPoint(x: start.x + x * Double(step) / 4, y: start.y - y * Double(step) / 4)) }
        if releases { mouse(.leftMouseUp, at: CGPoint(x: start.x + x, y: start.y - y)) }
    }

    /// 畫面上實際畫出來的顏色，座標是畫布的點，左下角為原點。
    private static func screenColors(_ points: [CGPoint]) -> [String] {
        guard let bitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else { return [] }
        canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
        let scale = Double(bitmap.pixelsWide) / canvas.bounds.width
        return points.map { point in
            let color = bitmap.colorAt(x: Int(point.x * scale), y: Int((canvas.bounds.height - point.y) * scale))?.usingColorSpace(.sRGB)
            return name(color.map { [$0.redComponent, $0.greenComponent, $0.blueComponent].map { Int($0 * 255) } } ?? [])
        }
    }
    /// 四格測試圖的顏色名稱。
    nonisolated private static func name(_ color: [Int]) -> String {
        guard color.count >= 3 else { return "?" }
        return switch color.prefix(3).map({ $0 > 140 }) {
        case [true, false, false]: "red"
        case [false, true, false]: "green"
        case [false, false, true]: "blue"
        case [true, true, true]: "white"
        default: "\(color)"
        }
    }
    /// 圖片四個角附近的顏色：左上、右上、左下、右下。
    private static func corners() -> [String] {
        guard let rect = canvas.geometry?.imageRect(origin: canvas.clipView.bounds.origin, at: canvas.scale) else { return [] }
        return screenColors([(0.25, 0.75), (0.75, 0.75), (0.25, 0.25), (0.75, 0.25)].map {
            CGPoint(x: rect.minX + rect.width * $0.0, y: rect.minY + rect.height * $0.1)
        })
    }

    private struct Output {
        let size: PixelSize
        let type: String
        let image: CGImage
        let properties: [CFString: Any]

        /// 左上、右上、左下、右下附近的顏色。
        var corners: [String] { [(0.2, 0.2), (0.8, 0.2), (0.2, 0.8), (0.8, 0.8)].map { SelfTest.name(pixel($0.0, $0.1)) } }

        /// (0, 0) 是左上角。
        func pixel(_ x: Double, _ y: Double) -> [Int] {
            var bytes = [UInt8](repeating: 0, count: 4)
            bytes.withUnsafeMutableBytes { buffer in
                let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                context?.draw(image, in: CGRect(x: -(Double(image.width) * x).rounded(.down), y: -(Double(image.height) * (1 - y)).rounded(.down),
                                                width: Double(image.width), height: Double(image.height)))
            }
            return bytes.map(Int.init)
        }
    }
    private static func output(_ url: URL) -> Output? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return Output(size: PixelSize(width: image.width, height: image.height), type: CGImageSourceGetType(source) as String? ?? "", image: image,
                      properties: CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:])
    }

    // MARK: 面板與視窗

    private static func testEditPanelAndWindow(_ samples: URL) async {
        guard let window else { return }
        let original = window.frame, screen = window.screen?.visibleFrame ?? .zero
        await open(samples.appendingPathComponent("basic/photo_3000x2000.jpg"))
        _ = await waitUntil { app.pipeline.statistics.queued + app.pipeline.statistics.running == 0 }
        check("編輯面板：啟動時是關的", !app.isEditPanelVisible && app.edit == nil && !canvas.showsCropOverlay)

        // 畫布途中的每一個大小都記下來。
        var sizes: [CGSize] = []
        canvas.postsFrameChangedNotifications = true
        let observer = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: canvas, queue: nil) { _ in
            MainActor.assumeIsolated { sizes.append(canvas.frame.size) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        func rect(_ x: Double, _ width: Double) -> CGRect { CGRect(x: x, y: screen.minY + 40, width: width, height: 520) }
        func left() -> Double { canvas.convert(CGPoint.zero, to: nil).x + window.frame.minX }
        func side() { app.setPanel(app.isPanelVisible ? nil : .workspace) }
        func editing() { press(18, "1", .command) }

        /// 依序開關面板，檢查每一步的外框、畫布的大小與位置。
        func toggle(_ name: String, _ frame: CGRect, _ steps: [(action: () -> Void, expected: CGRect)], movesCanvas: Bool = false) async {
            window.setFrame(frame, display: true)
            await pause(80)
            let size = canvas.frame.size, position = left(), contents = canvas.contents, decodes = app.pipeline.screenDecodeCount
            for (index, step) in steps.enumerated() {
                sizes = []
                step.action()
                await pause(120)
                check("編輯面板\(name)：第 \(index + 1) 步的外框", window.frame == step.expected, "\(window.frame) 應為 \(step.expected)")
                check("編輯面板\(name)：第 \(index + 1) 步畫布的大小不變", canvas.frame.size == size && sizes.isEmpty, "\(size) → \(canvas.frame.size) 途中 \(sizes)")
                if !movesCanvas { check("編輯面板\(name)：第 \(index + 1) 步畫布的位置不動", near(left(), position, 0.5), "\(position) → \(left())") }
                let stored = AppEnvironment.defaults.string(forKey: WindowController.frameKey).map(NSRectFromString) ?? .zero
                check("編輯面板\(name)：第 \(index + 1) 步記住的大小不含面板", stored.size == frame.size, "\(stored)")
            }
            check("編輯面板\(name)：關閉後恢復原狀，沒有重新解碼", window.frame == frame && canvas.contents === contents
                  && app.pipeline.screenDecodeCount == decodes, "\(window.frame) 應為 \(frame)")
        }
        let x = screen.minX + 400, width = 700.0
        await toggle("（單獨）", rect(x, width), [(editing, rect(x, 980)), (editing, rect(x, width))])
        await toggle("（側邊、編輯，先關側邊）", rect(x, width),
                     [(side, rect(x - 300, 1000)), (editing, rect(x - 300, 1280)), (side, rect(x, 980)), (editing, rect(x, width))])
        await toggle("（編輯、側邊，先關側邊）", rect(x, width),
                     [(editing, rect(x, 980)), (side, rect(x - 300, 1280)), (side, rect(x, 980)), (editing, rect(x, width))])
        await toggle("（側邊、編輯，先關編輯）", rect(x, width),
                     [(side, rect(x - 300, 1000)), (editing, rect(x - 300, 1280)), (editing, rect(x - 300, 1000)), (side, rect(x, width))])
        let far = screen.maxX - width
        await toggle("（貼著螢幕右邊）", rect(far, width), [(editing, rect(far - 280, 980)), (editing, rect(far, width))], movesCanvas: true)
        await toggle("（貼著螢幕左邊，兩個都開）", rect(screen.minX, width),
                     [(side, rect(screen.minX, 1000)), (editing, rect(screen.minX, 1280)), (side, rect(screen.minX, 980)), (editing, rect(screen.minX, width))],
                     movesCanvas: true)

        // 和螢幕一樣寬：壓縮畫布。
        window.setFrame(rect(screen.minX, screen.width), display: true)
        await pause(80)
        let wide = canvas.frame.width
        editing()
        await pause(120)
        check("編輯面板（和螢幕一樣寬）：視窗不變，畫布讓出面板的寬度", window.frame == rect(screen.minX, screen.width)
              && near(canvas.frame.width, wide - 280, 0.5), "\(window.frame) \(canvas.frame)")
        editing()
        await pause(120)
        check("編輯面板（和螢幕一樣寬）：關閉後畫布恢復", near(canvas.frame.width, wide, 0.5))

        // 全螢幕裡打開的，回到一般視窗才加寬（用通知模擬）。
        window.setFrame(rect(x, width), display: true)
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        editing()
        check("編輯面板（全螢幕）：當下不改視窗大小", window.frame == rect(x, width), "\(window.frame)")
        await pause(50)
        window.setFrame(rect(x, width), display: true)
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        await pause(80)
        check("編輯面板（離開全螢幕）：補上寬度", window.frame == rect(x, 980), "\(window.frame)")

        // 「符合視窗」的留白
        let geometry = canvas.geometry
        check("編輯面板開著：「符合視窗」四周至少留 20 點", geometry.map { geometry in
            let image = geometry.imageRect(origin: canvas.clipView.bounds.origin, at: canvas.scale)
            return app.zoom == .fit && image.minX >= 19 && image.minY >= 19 && image.maxX <= canvas.bounds.width - 19 && image.maxY <= canvas.bounds.height - 19
                && (near(image.minX, 20, 1) || near(image.minY, 20, 1))
        } == true, "\(canvas.scale) \(canvas.bounds)")
        let scale = canvas.scale
        editing()
        await pause(80)
        check("編輯面板關閉：「符合視窗」回到貼齊邊緣，裁切框不見", canvas.scale > scale && !canvas.showsCropOverlay && app.edit == nil, "\(scale) → \(canvas.scale)")
        window.setFrame(original, display: true)
        await pause(80)
    }

    // MARK: 裁切

    private static func testCropping(_ samples: URL) async {
        await open(samples.appendingPathComponent("basic/photo_3000x2000.jpg"))
        app.setEditPanel(true)
        await pause(100)
        let blanks = canvas.blankCount, decodes = app.pipeline.screenDecodeCount
        check("裁切：一開始是整張圖", edit.crop == CropRect(x: 0, y: 0, width: 3000, height: 2000) && edit.ratio == .free && !edit.isCropped
              && canvas.showsCropOverlay, editStatus)
        let whole = edit

        // 自由比例：每一個控制點往內拖。
        for handle in CropHandle.allCases {
            app.perform(.resetCrop)
            let before = edit.crop
            drag(from: point(handle), x: -60 * Double(handle.horizontal), y: -45 * Double(handle.vertical))
            let after = edit.crop
            let movesX = after.width < before.width, movesY = after.height < before.height
            let keepsLeft = handle.horizontal < 0 ? after.x + after.width == before.x + before.width : after.x == before.x
            let keepsTop = handle.vertical < 0 ? after.y + after.height == before.y + before.height : after.y == before.y
            check("裁切（自由）：拖 \(handle)，只動那一邊", isValid(edit) && movesX == (handle.horizontal != 0) && movesY == (handle.vertical != 0)
                  && keepsLeft && keepsTop, "\(before) → \(after)")
        }
        // 位移換算成像素。
        app.perform(.resetCrop)
        let points = canvas.geometry?.pointsPerPixel(at: canvas.scale) ?? 1
        drag(from: point(.right), x: -100, y: 30)
        check("裁切：位移照倍率換成像素", near(Double(3000 - edit.crop.width), 100 / points, 1), "\(edit.crop) 倍率 \(points)")

        // 拖曳途中
        app.perform(.resetCrop)
        drag(from: point(.topLeft), x: 120, y: 90, releases: false)
        check("裁切：拖曳時顯示三等分線，面板的尺寸即時更新", canvas.showsThirds && edit.isCropped)
        let steps = app.editSteps.count
        check("裁切：拖曳中按 Esc 回到按下之前", press(KeyShortcuts.Key.escape) && edit.crop == whole.crop && !canvas.showsThirds && app.editSteps.count == steps, editStatus)
        mouse(.leftMouseDragged, at: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
        mouse(.leftMouseUp, at: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
        check("裁切：取消之後的移動沒有作用", edit.crop == whole.crop && app.editSteps.count == steps, editStatus)
        check("Esc：沒有在拖曳時不攔下來", !press(KeyShortcuts.Key.escape) && app.isEditPanelVisible)
        drag(from: point(.topLeft), x: 120, y: 90, releases: false)
        press(6, "z", .command)
        check("裁切：拖曳中按 ⌘Z 只取消這一次拖曳", edit.crop == whole.crop && app.editSteps.count == steps, editStatus)
        mouse(.leftMouseUp, at: .zero)

        // 移動
        drag(from: point(.topLeft), x: 150, y: 100)
        drag(from: point(.bottomRight), x: -100, y: -80)
        let small = edit.crop
        drag(from: point(nil), x: -40, y: 25)
        check("裁切：在框內拖是移動，大小不變", edit.crop.size == small.size && edit.crop.x < small.x && edit.crop.y > small.y && isValid(edit), "\(small) → \(edit.crop)")
        drag(from: point(nil), x: 5000, y: 5000)
        check("裁切：移動到底停在圖片邊緣", edit.crop.size == small.size && edit.crop.x + edit.crop.width == 3000 && edit.crop.y + edit.crop.height == 2000, "\(edit.crop)")
        check("裁切：控制點與框內的游標不同，框外沒有", canvas.cropDrag(at: point(.topLeft)) == .resize(.topLeft) && canvas.cropDrag(at: point(nil)) == .move
              && canvas.cropDrag(at: CGPoint(x: 2, y: 2)) == nil)

        // 固定比例
        for ratio in CropRatio.allCases {
            app.perform(.setCropRatio(ratio))
            app.perform(.resetCrop)
            check("比例 \(ratio.rawValue)：最大、置中", isValid(edit) && edit.ratio == ratio && abs(2 * edit.crop.x + edit.crop.width - 3000) <= 1
                  && abs(2 * edit.crop.y + edit.crop.height - 2000) <= 1, editStatus)
            guard ratio.units != nil else { continue }
            var failures: [String] = []
            for handle in CropHandle.allCases {
                app.perform(.resetCrop)
                let before = edit.crop
                drag(from: point(handle), x: -70 * Double(handle.horizontal), y: -70 * Double(handle.vertical))
                if !isValid(edit) || edit.crop.width >= before.width { failures.append("\(handle) \(before) → \(edit.crop)") }
            }
            check("比例 \(ratio.rawValue)：拖八個控制點都維持比例", failures.isEmpty, "\(failures)")
        }
        app.perform(.setCropRatio(.landscape16x9))
        app.perform(.resetCrop)
        check("16:9 的最大框是 2992 × 1683 之類的整數倍", edit.crop.width % 16 == 0 && edit.crop.height % 9 == 0, "\(edit.crop)")

        // 框外與整張圖：平移
        app.perform(.setCropRatio(.free))
        app.perform(.resetCrop)
        app.setZoom(.scale(1))
        await pause(50)
        let origin = canvas.clipView.bounds.origin, crop = edit.crop
        drag(from: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), x: -80, y: 0)
        check("裁切框就是整張圖、放大之後：在裡面拖是平移", canvas.clipView.bounds.origin.x > origin.x && edit.crop == crop, "\(origin) → \(canvas.clipView.bounds.origin)")
        app.setZoom(.fit)
        await pause(50)

        // 換圖
        app.perform(.setCropRatio(.square))
        app.perform(.rotateRight)
        await open(samples.appendingPathComponent("naming/img1.png"))
        let size = app.displayed?.image.pixelSize ?? PixelSize(width: 0, height: 0)
        check("換圖：旋轉歸零，框依記住的比例放到最大", edit.rotation == .none && edit.ratio == .square && edit.crop.size.width == min(size.width, size.height)
              && edit.imageSize == size && app.editSteps.isEmpty, editStatus)
        app.step(1)
        await DebugHarness.settle()
        check("換圖（→）：也是", edit.ratio == .square && edit.rotation == .none && app.editSteps.isEmpty && edit.imageSize == app.displayed?.image.pixelSize, editStatus)
        app.perform(.setCropRatio(.free))

        // 無法顯示的檔案、沒有圖片
        await open(samples.appendingPathComponent("naming/broken.jpg"))
        press(15, "r", .command)
        check("無法顯示的圖：沒有裁切框，旋轉不作用", app.edit == nil && !canvas.showsCropOverlay && app.failure != nil && app.pendingTurns == 0, editStatus)
        check("裁切：沒有重新解碼，沒有出現空白", canvas.blankCount == blanks, "\(decodes) → \(app.pipeline.screenDecodeCount)")
        app.setEditPanel(false)
    }

    // MARK: 旋轉

    private static func testRotation(_ samples: URL) async {
        await open(samples.appendingPathComponent("orientation/o1.jpg"))
        let blanks = canvas.blankCount
        check("旋轉之前：左上紅、右上綠、左下藍、右下白", corners() == ["red", "green", "blue", "white"], "\(corners())")
        check("⌘R：面板沒開時先打開再轉", rotateRight() && app.isEditPanelVisible && edit.rotation == .right90, editStatus)
        await pause(100)
        check("向右旋轉：畫面上的圖轉過了", corners() == ["blue", "red", "white", "green"], "\(corners())")
        check("向右旋轉：尺寸以轉過的計算", canvas.geometry?.pixelSize == PixelSize(width: 200, height: 300) && canvas.scale == 1, "\(String(describing: canvas.geometry))")
        check("向右旋轉：副標題仍是檔案的尺寸", app.subtitle.contains(PixelSize(width: 300, height: 200).text), app.subtitle)
        _ = rotateRight()
        check("轉兩次", corners() == ["white", "blue", "green", "red"], "\(corners())")
        _ = rotateRight()
        check("轉三次", corners() == ["green", "white", "red", "blue"], "\(corners())")
        _ = rotateRight()
        check("轉四次：回到原狀", corners() == ["red", "green", "blue", "white"] && edit == EditState(imageSize: edit.imageSize), editStatus)
        _ = rotateLeft()
        check("⌘L：向左旋轉", corners() == ["green", "white", "red", "blue"] && edit.rotation == .left90, "\(corners())")

        // 比例與框跟著轉
        await open(samples.appendingPathComponent("basic/photo_3000x2000.jpg"))
        app.perform(.setCropRatio(.landscape4x3))
        drag(from: point(.topLeft), x: 100, y: 60)
        let start = edit
        _ = rotateRight()
        check("旋轉：4:3 變 3:4，框跟著圖轉", edit.ratio == .portrait3x4 && edit.crop.size == start.crop.size.swapped && isValid(edit) && app.cropRatio == .portrait3x4, editStatus)
        let fit = min(1, (canvas.bounds.width - 40) * (window?.backingScaleFactor ?? 1) / 2000, (canvas.bounds.height - 40) * (window?.backingScaleFactor ?? 1) / 3000)
        check("旋轉：「符合視窗」以轉過的尺寸計算", app.zoom == .fit && near(canvas.scale, fit, 0.0001), "\(canvas.scale) 應為 \(fit)")
        for _ in 0..<3 { _ = rotateRight() }
        check("旋轉四次：框與比例完全相同", edit == start, editStatus)

        // 放大後的完整解析度
        app.perform(.setCropRatio(.free))
        await open(samples.appendingPathComponent("large/large_8000x6000.jpg"))
        _ = rotateRight()
        app.setZoom(.scale(1))
        check("旋轉後放大：換成完整解析度，尺寸仍是轉過的", await waitUntil(timeout: 10) { canvas.contents?.width == 8000 }
              && canvas.geometry?.pixelSize == PixelSize(width: 6000, height: 8000) && canvas.scale == 1, status)
        let ends = canvas.geometry.map { CanvasGeometry.scrollRange(document: $0.documentSize.width, viewport: canvas.bounds.width, scale: 1).upperBound } ?? 0
        check("旋轉後放大：邊界以轉過的尺寸計算", near(ends + canvas.bounds.width, 6000 / (window?.backingScaleFactor ?? 1), 1), "\(ends)")
        _ = rotateLeft()
        check("放大時旋轉：倍率不變", canvas.scale == 1 && canvas.geometry?.pixelSize == PixelSize(width: 8000, height: 6000))
        check("旋轉：途中沒有出現空白", canvas.blankCount == blanks, "\(canvas.blankCount - blanks)")
        app.setEditPanel(false)
        check("關閉面板：丟掉旋轉", app.edit == nil && canvas.edit == nil && app.editSteps.isEmpty)
    }

    // MARK: 輸入欄位

    private static func testEditFields(_ samples: URL) async {
        resetSettings()
        await open(samples.appendingPathComponent("basic/photo_3000x2000.jpg"))
        app.setEditPanel(true)
        app.editSettings.sizeMode = .longSide
        func field() -> NSTextField? {
            func search(_ view: NSView?) -> NSTextField? {
                guard let view else { return nil }
                if let field = view as? NSTextField, field.accessibilityLabel() == String(localized: "Long Side"), field.isEditable { return field }
                return view.subviews.lazy.compactMap { search($0) }.first
            }
            return search(window?.contentView)
        }
        guard await waitUntil({ field() != nil }), let field = field() else { return check("長邊：有輸入欄位", false) }
        // 分段按鈕由最長的文字決定寬度，太寬時會把整個面板往左撐，蓋到畫布。最窄的時候是右邊有一直顯示的捲軸。
        if let segments: NSSegmentedControl = find(NSSegmentedControl.self, in: window?.contentView) {
            let width = segments.fittingSize.width, limit = Layout.editPanelWidth - 33 - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            check("編輯面板：輸出尺寸的三個選項放得下", width <= limit, "\(width)，最多 \(limit)")
        } else {
            check("編輯面板：找得到輸出尺寸的選項", false)
        }
        func type(_ text: String) {
            window?.makeFirstResponder(field)
            (field.currentEditor() as? NSTextView)?.selectAll(nil)
            (field.currentEditor() as? NSTextView)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        type("12a0.0")
        check("長邊：只收數字，還沒按 Return 不套用", field.stringValue == "1200" && app.editSettings.longSide == 2048, field.stringValue)
        let index = app.index
        check("長邊：輸入中單鍵快捷鍵不作用", !press(KeyShortcuts.Key.right) && !press(KeyShortcuts.Key.two) && app.index == index && app.zoom == .fit)
        field.currentEditor()?.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        check("長邊：Return 套用並離開欄位", app.editSettings.longSide == 1200 && !(window?.firstResponder is NSText), "\(app.editSettings.longSide)")
        check("長邊：輸出結果跟著更新", await waitUntil { app.exportPreview?.outputSize == PixelSize(width: 1200, height: 800) }, "\(String(describing: app.exportPreview))")
        type("99999999999999999999999")
        window?.makeFirstResponder(canvas)
        check("長邊：離開欄位時套用，超過上限就夾到上限", app.editSettings.longSide == 200_000 && field.stringValue == "200000", field.stringValue)
        type("0")
        window?.makeFirstResponder(canvas)
        check("長邊：最小是 1", app.editSettings.longSide == 1)
        type("")
        window?.makeFirstResponder(canvas)
        check("長邊：清空等於沒有改", app.editSettings.longSide == 1 && field.stringValue == "1", field.stringValue)
        type("777")
        field.currentEditor()?.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        check("長邊：Esc 放棄", app.editSettings.longSide == 1 && field.stringValue == "1" && app.isEditPanelVisible, field.stringValue)
        check("輸入欄位：全形數字換成半形", NumberField.digits(in: "１２3 px") == "123")
        check("輸出的格式選單：只列系統能寫的", !OutputFormat.writable.isEmpty && OutputFormat.writable.contains(.jpeg) && !OutputFormat.png.hasQuality)
        resetSettings()
        app.setEditPanel(false)
    }

    // MARK: 網格

    private static func testEditAndGrid(_ samples: URL) async {
        await open(samples.appendingPathComponent("naming/img1.png"))
        app.setEditPanel(true)
        app.perform(.toggleGrid)
        check("進入網格：關掉編輯面板", app.isGridVisible && !app.isEditPanelVisible && app.edit == nil)
        let changes = app.fileChanges.count
        app.toasts = []
        var panels = 0
        app.runSavePanel = { _, _, done in panels += 1; done(nil) }
        await export()
        await saveAs()
        check("網格裡：匯出與另存不作用", app.fileChanges.count == changes && app.toasts.isEmpty && panels == 0)
        app.setGridSelection([3], anchor: 3, lead: 3)
        press(18, "1", .command)
        await DebugHarness.settle()
        check("網格裡打開編輯面板：離開網格並顯示選取的那一張", !app.isGridVisible && app.isEditPanelVisible && app.index == 3
              && edit.imageSize == app.displayed?.image.pixelSize, editStatus)
        app.setEditPanel(false)
        app.perform(.toggleGrid)
        app.setGridSelection([5], anchor: 5, lead: 5)
        _ = rotateRight()
        await DebugHarness.settle()
        check("網格裡旋轉：打開面板，選取的那一張出現後才轉", !app.isGridVisible && app.index == 5 && edit.rotation == .right90 && app.editSteps.count == 1, editStatus)
        app.setEditPanel(false)
    }

    // MARK: 復原

    private static func testEditUndo(_ samples: URL, _ work: URL) async {
        resetSettings()
        let photo = samples.appendingPathComponent("orientation/o1.jpg")
        let folder = makeFolder(work, "undo", [(photo, "u1-\(id).jpg"), (samples.appendingPathComponent("orientation/o2.jpg"), "u2-\(id).jpg")])
        let inbox = makeFolder(work, "undo-inbox")
        app.setWorkspace(inbox)
        await open(folder.appendingPathComponent("u1-\(id).jpg"))
        app.setEditPanel(true)
        let count = app.fileChanges.count
        func rename(to name: String) async {
            app.beginRename()
            app.renameDraft?.name = name
            app.submitRename()
            await app.fileTask?.value
            _ = await waitUntil { window?.attachedSheet == nil }
        }
        /// 目前的狀態：檔名、比例、旋轉、工作空間裡有幾個檔案。
        func snapshot() -> [String] { [app.current?.name ?? "", edit.ratio.rawValue, "\(edit.rotation.rawValue)", "\(edit.crop.size.width)", listing(inbox).joined(separator: ",")] }

        // 檔案、編輯交錯：換比例、改名、拖曳、加入、旋轉、匯出、重設。
        var states = [snapshot()]
        app.perform(.setCropRatio(.square)); states.append(snapshot())
        await rename(to: "u1b-\(id).jpg"); states.append(snapshot())
        check("改名：編輯狀態留著，輸出的檔名跟著換", await waitUntil { app.exportPreview?.fileName == "u1b-\(id).jpg" } && edit.ratio == .square, "\(app.exportPreview?.fileName ?? "nil")")
        drag(from: point(.topLeft), x: 40, y: 40); states.append(snapshot())
        await run(press(2, "d", .command)); states.append(snapshot())
        _ = rotateRight(); states.append(snapshot())
        await export(); states.append(snapshot())
        app.perform(.resetCrop); states.append(snapshot())
        check("交錯的操作：每一步都有改變", zip(states, states.dropFirst()).allSatisfy { $0 != $1 } && app.fileChanges.count == count + 3, "\(states)")
        for step in stride(from: states.count - 2, through: 0, by: -1) {
            await undo()
            check("交錯的操作：⌘Z 回到第 \(step) 步", snapshot() == states[step], "\(snapshot()) 應為 \(states[step])")
        }
        for step in 1..<states.count {
            await redo()
            check("交錯的操作：⇧⌘Z 到第 \(step) 步", snapshot() == states[step], "\(snapshot()) 應為 \(states[step])")
        }

        // 換圖：編輯的步驟不見了，檔案操作照原本的先後。
        app.step(1)
        await DebugHarness.settle()
        check("換圖：編輯的步驟全部移除", app.editSteps.isEmpty && app.fileChanges.count == count + 3, "\(app.editSteps.count)")
        let exported = listing(inbox)
        check("換圖後 ⌘Z 第一次：還原匯出", await undo() && listing(inbox).count == exported.count - 1 && listing(inbox) == ["u1b-\(id).jpg"], "\(listing(inbox))")
        check("換圖後 ⌘Z 第二次：還原加入", await undo() && listing(inbox).isEmpty && exists(folder.appendingPathComponent("u1b-\(id).jpg")), "\(listing(inbox))")
        check("換圖後 ⌘Z 第三次：還原改名", await undo() && exists(folder.appendingPathComponent("u1-\(id).jpg")), "\(listing(folder))")
        // 重做的紀錄裡夾著編輯時，換圖也只移除編輯。
        app.setEditPanel(false)
        for _ in 0..<3 { await redo() }
        check("換圖後 ⇧⌘Z 三次：檔案操作都回來", listing(inbox) == exported && exists(folder.appendingPathComponent("u1b-\(id).jpg")), "\(listing(inbox))")

        app.setEditPanel(true)
        let ratio = edit.ratio
        app.perform(.setCropRatio(ratio == .portrait9x16 ? .square : .portrait9x16))
        await undo()
        await undo()
        check("⌘Z 兩次：編輯一步、匯出一步", listing(inbox).count == exported.count - 1, "\(listing(inbox))")
        app.setEditPanel(false)
        check("重做紀錄裡夾著編輯，關掉面板後 ⇧⌘Z：只重做檔案操作", await redo() && listing(inbox) == exported, "\(listing(inbox))")
        for _ in 0..<3 { await undo() }
        check("最後全部還原", listing(inbox).isEmpty && listing(folder) == ["u1-\(id).jpg", "u2-\(id).jpg"], "\(listing(folder))")
        app.cropRatio = .free
        app.setWorkspace(nil)
    }

    // MARK: 匯出

    private static func testExport(_ samples: URL, _ work: URL) async {
        resetSettings()
        let name = "e1-\(id).jpg"
        let folder = makeFolder(work, "export", [(samples.appendingPathComponent("orientation/o6.jpg"), name),
                                                 (samples.appendingPathComponent("basic/alpha_800x600.png"), "e2-\(id).png")])
        let inbox = makeFolder(work, "export-inbox")
        let source = folder.appendingPathComponent(name), bytes = data(source)
        await open(source)

        // 面板關著、沒有工作空間
        app.toasts = []
        check("⌘E（沒有工作空間）：存在原圖旁，撞名加 -2", await export() && listing(folder).contains("e1-\(id)-2.jpg") && data(source) == bytes, "\(listing(folder))")
        let second = "e1-\(id)-2.jpg"
        check("⌘E：訊息是實際的檔名，附「還原」", message == String(localized: "Exported: \(second)") && app.toasts.first?.offersUndo == true, message)
        check("⌘E：畫面留在原圖，清單多一張", await waitUntil { app.items.count == 3 } && isShowing(name), status)
        let plain = output(folder.appendingPathComponent(second))
        check("⌘E：面板關著時是原圖的內容，方向已經套用", plain?.size == PixelSize(width: 300, height: 200) && plain?.type == "public.jpeg"
              && plain?.corners == ["red", "green", "blue", "white"], "\(String(describing: plain?.size)) \(plain?.corners ?? [])")
        check("⌘E：沒有方向與拍攝資訊", plain.map { ($0.properties[kCGImagePropertyOrientation] as? Int ?? 1) == 1 && $0.properties[kCGImagePropertyGPSDictionary] == nil
            && ($0.properties[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] == nil
            && ($0.properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFModel] == nil } == true, "\(plain?.properties ?? [:])")
        check("⌘Z：匯出的檔案進垃圾桶，原檔不動", await undo() && !exists(folder.appendingPathComponent(second)) && data(source) == bytes && isShowing(name), "\(listing(folder))")
        check("⇧⌘Z：放回來", await redo() && exists(folder.appendingPathComponent(second)) && isShowing(name), "\(listing(folder))")
        await undo()

        // 有工作空間、有編輯
        app.setWorkspace(inbox)
        app.setEditPanel(true)
        _ = rotateRight()
        app.perform(.setCropRatio(.square))
        app.editSettings.format = .format(.png)
        app.editSettings.sizeMode = .percent
        let state = edit
        check("輸出結果：和編輯與設定相符", await waitUntil { app.exportPreview?.format == .png } && app.exportPreview?.outputSize == PixelSize(width: state.crop.width / 2, height: state.crop.height / 2), "\(String(describing: app.exportPreview))")
        await export()
        let first = inbox.appendingPathComponent("e1-\(id).png"), result = output(first)
        check("⌘E（有工作空間）：存在那裡，格式與尺寸和面板相同", result?.type == "public.png" && result?.size == app.exportPreview?.outputSize, "\(listing(inbox)) \(String(describing: result?.size))")
        check("⌘E：轉過也裁過的內容", result?.corners == ["blue", "red", "white", "green"], "\(result?.corners ?? [])")
        check("⌘E：編輯狀態不變", edit == state)

        // 連按三次，中途換圖、改設定
        for _ in 0..<3 { press(14, "e", .command) }
        app.step(1)
        app.editSettings.format = .format(.tiff)
        await run(true)
        let three = (2...4).map { inbox.appendingPathComponent("e1-\(id)-\($0).png") }
        check("連按三次 ⌘E 再換圖：依序完成，三個檔案都是按下當時的內容", three.allSatisfy { output($0)?.corners == ["blue", "red", "white", "green"] }
              && listing(inbox).count == 4, "\(listing(inbox))")
        check("匯出結束：沒有留下進度指示", !app.isExportingSlowly && app.pendingExports == 0)

        // 透明的圖
        app.setEditPanel(false)
        app.cropRatio = .free
        await open(folder.appendingPathComponent("e2-\(id).png"))
        app.editSettings.sizeMode = .original
        app.editSettings.format = .format(.jpeg)
        await export()
        let flat = output(inbox.appendingPathComponent("e2-\(id).jpg"))
        check("透明的圖存成 JPEG：鋪白", flat?.size == PixelSize(width: 800, height: 600) && flat?.pixel(0.01, 0.01).prefix(3).allSatisfy { $0 > 250 } == true, "\(flat?.pixel(0.01, 0.01) ?? [])")

        // 超過 300 毫秒才顯示進度
        await open(samples.appendingPathComponent("large/large_8000x6000.jpg"))
        app.editSettings.format = .format(.png)
        press(14, "e", .command)
        let isQuiet = !app.isExportingSlowly
        check("匯出大圖：超過 300 毫秒才顯示進度，期間可以換圖", await waitUntil(timeout: 3) { app.isExportingSlowly } && isQuiet && app.pendingExports == 1)
        app.step(-1)
        await DebugHarness.settle()
        check("匯出大圖：期間換了圖", app.displayed?.item == app.current && app.current?.name != "large_8000x6000.jpg", status)
        await run(true)
        check("匯出大圖：完成後進度指示消失，匯出的是按下當時的圖", !app.isExportingSlowly && output(inbox.appendingPathComponent("large_8000x6000.png"))?.size == PixelSize(width: 8000, height: 6000))
        resetSettings()
        app.setWorkspace(nil)
    }

    private static func testExportAnimation(_ samples: URL, _ work: URL) async {
        let folder = makeFolder(work, "animation", [(samples.appendingPathComponent("animated/anim.gif"), "g1-\(id).gif")])
        let inbox = makeFolder(work, "animation-inbox")
        app.setWorkspace(inbox)
        await open(folder.appendingPathComponent("g1-\(id).gif"))
        check("動畫：開始播放", app.animation?.isPlaying == true)
        app.setEditPanel(true)
        check("動畫：打開面板時暫停", await waitUntil { app.animation?.frameCount == 10 } && app.animation?.isPlaying == false)
        app.animation?.show(4)
        check("動畫：換到第 5 格", await waitUntil { app.animation?.frame == 4 })
        app.perform(.nextFrame)
        check("動畫：, . 仍然可以換格", await waitUntil { app.animation?.frame == 5 })
        app.editSettings.format = .format(.png)
        await export()
        let result = output(inbox.appendingPathComponent("g1-\(id).png"))
        let decoder = try? await AnimationDecoder.open(path: folder.appendingPathComponent("g1-\(id).gif").path)
        func same(_ frame: Int) async -> Bool {
            guard let image = try? await decoder?.frame(at: frame), let result else { return false }
            let expected = Output(size: result.size, type: "", image: image, properties: [:])
            return (1..<20).allSatisfy { x in (1..<12).allSatisfy { y in
                let a = result.pixel(Double(x) / 20, Double(y) / 12), b = expected.pixel(Double(x) / 20, Double(y) / 12)
                return zip(a, b).allSatisfy { abs($0 - $1) < 6 }
            } }
        }
        let isShown = await same(5), isFirst = await same(0)
        check("動畫：匯出的是畫面上那一格，不是第一格", isShown && !isFirst, "\(isShown) \(isFirst) \(listing(inbox))")

        // 面板開著時換到動畫圖：也是暫停的，仍然可以換格。
        await open(samples.appendingPathComponent("animated/anim.png"))
        check("動畫：面板開著時換到動畫圖，暫停而且可以換格", await waitUntil { app.animation?.frameCount == 8 } && app.animation?.isPlaying == false)
        app.perform(.nextFrame)
        check("動畫：換格", await waitUntil { app.animation?.frame == 1 })
        app.setEditPanel(false)
        app.setWorkspace(nil)
        resetSettings()
    }

    // MARK: 另存

    private static func testSaveAs(_ samples: URL, _ work: URL) async {
        resetSettings()
        let name = "s1-\(id).jpg", photo = samples.appendingPathComponent("orientation/o1.jpg")
        let folder = makeFolder(work, "save", [(photo, name)]), target = makeFolder(work, "save-target")
        await open(folder.appendingPathComponent(name))
        var asked: [(name: String, folder: URL?)] = [], answer: URL?
        app.runSavePanel = { panel, _, done in
            asked.append((panel.nameFieldStringValue, panel.directoryURL))
            done(answer)
        }
        app.toasts = []
        check("⇧⌘S 取消：沒有任何檔案，也不記住資料夾", await saveAs() && asked.count == 1 && listing(folder) == [name] && listing(target).isEmpty
              && app.editSettings.saveFolder == nil && app.toasts.isEmpty, "\(asked)")
        check("⇧⌘S：預設檔名和匯出相同，位置是原圖旁", asked.last?.name == name && asked.last?.folder?.standardizedFileURL.path == folder.standardizedFileURL.path, "\(asked)")

        // 已存在的檔名
        let taken = target.appendingPathComponent("taken-\(id).jpg")
        try? Data("別的內容".utf8).write(to: taken)
        answer = taken
        await saveAs()
        let actual = "taken-\(id)-2.jpg"
        check("⇧⌘S 選到已存在的檔名：加編號，原本的檔案沒變", data(taken) == Data("別的內容".utf8) && output(target.appendingPathComponent(actual))?.size == PixelSize(width: 300, height: 200), "\(listing(target))")
        check("⇧⌘S：訊息寫出實際的檔名", message == String(localized: "Exported: \(actual)"), message)
        check("⇧⌘S：記住資料夾", app.editSettings.saveFolder?.path == target.path)

        // 副檔名
        answer = target.appendingPathComponent("wrong-\(id).png")
        await saveAs()
        check("⇧⌘S 副檔名不符：改成格式的", output(target.appendingPathComponent("wrong-\(id).jpg"))?.type == "public.jpeg" && !exists(target.appendingPathComponent("wrong-\(id).png")), "\(listing(target))")
        check("⇧⌘S 第二次：預設位置是上次的資料夾", asked.last?.folder?.standardizedFileURL.path == target.standardizedFileURL.path, "\(asked)")
        answer = target.appendingPathComponent("照片-\(id).v2")
        await saveAs()
        check("⇧⌘S 結尾不是圖片的副檔名：接在後面", exists(target.appendingPathComponent("照片-\(id).v2.jpg")), "\(listing(target))")
        check("⇧⌘S 之後 ⌘Z：檔案進垃圾桶", await undo() && !exists(target.appendingPathComponent("照片-\(id).v2.jpg")), "\(listing(target))")

        // 上次的資料夾不在了
        app.editSettings.saveFolder = work.appendingPathComponent("gone", isDirectory: true)
        answer = nil
        await saveAs()
        check("⇧⌘S 上次的資料夾不在了：回到匯出的位置", asked.last?.folder?.standardizedFileURL.path == folder.standardizedFileURL.path, "\(asked)")

        // 交給系統對話框的名稱：按下儲存時先避開已存在的檔案，系統就不會問要不要取代。
        let panel = NSSavePanel()
        panel.directoryURL = target
        app.saveNaming.format = .jpeg
        check("儲存對話框：確認時換成不撞名的名稱", app.saveNaming.panel(panel, userEnteredFilename: "taken-\(id).png", confirmed: true) == "taken-\(id)-3.jpg"
              && app.saveNaming.panel(panel, userEnteredFilename: "taken-\(id).png", confirmed: false) == "taken-\(id).png",
              app.saveNaming.panel(panel, userEnteredFilename: "taken-\(id).png", confirmed: true) ?? "nil")
        resetSettings()
    }

    // MARK: 失敗

    private static func testExportFailures(_ samples: URL, _ work: URL) async {
        let folder = makeFolder(work, "fail", [(samples.appendingPathComponent("orientation/o1.jpg"), "f1-\(id).jpg")])
        let locked = makeFolder(work, "fail-locked")
        await open(folder.appendingPathComponent("f1-\(id).jpg"))
        let count = app.fileChanges.count
        func expect(_ name: String, _ reason: String) {
            check("匯出失敗（\(name)）：說明原因，沒有紀錄", message.hasSuffix(reason) && app.toasts.first?.isError == true && app.toasts.first?.offersUndo == false
                  && app.fileChanges.count == count && !app.isExportingSlowly && app.pendingExports == 0, message)
        }
        app.setWorkspace(locked)
        await pause(100)
        try? manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        await export()
        expect("資料夾唯讀", FileOperationError.permissionDenied.message(name: ""))
        check("匯出失敗（資料夾唯讀）：沒有留下任何檔案", listing(locked).isEmpty && listing(folder) == ["f1-\(id).jpg"], "\(listing(locked))")
        try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)

        app.setWorkspace(work.appendingPathComponent("fail-missing", isDirectory: true))
        await export()
        expect("資料夾不在了", FileOperationError.destinationFolderMissing.message(name: ""))
        check("匯出失敗（資料夾不在了）：不自動建立", !exists(work.appendingPathComponent("fail-missing")))

        app.setWorkspace(locked)
        await open(samples.appendingPathComponent("naming/broken.jpg"))
        await export()
        expect("無法解碼", ExportError.cannotDecode.message)
        await saveAs()
        expect("另存無法解碼", ExportError.cannotDecode.message)
        check("匯出失敗（無法解碼）：沒有留下任何檔案", listing(locked).isEmpty, "\(listing(locked))")
        app.setWorkspace(nil)
    }

    // MARK: 自動清理

    private static func testCleaning(_ samples: URL, _ work: URL) async {
        let image = samples.appendingPathComponent("basic/small_64x48.png"), uuid = UUID().uuidString
        let stale = ".qximg-\(uuid)"
        let others = [".qximg-\(uuid.lowercased())x", ".qximg-\(uuid)-2", "qximg-\(uuid)", ".qximg-", ".other-\(uuid)", "c1-\(id).png"]
        let inbox = makeFolder(work, "clean", ([stale] + others).map { (image, $0) })
        let directory = ".qximg-\(UUID().uuidString)"
        try? manager.createDirectory(at: inbox.appendingPathComponent(directory), withIntermediateDirectories: true)
        let elsewhere = makeFolder(work, "clean-other", [(image, ".qximg-\(UUID().uuidString)"), (image, "c2-\(id).png")])
        let all = Set([stale, directory] + others), before = listing(elsewhere)
        let trashed = trashedFiles.count, changes = app.fileChanges.count
        app.toasts = []

        app.setWorkspace(inbox)
        await app.cleanTask?.value
        check("自動清理：剛建立的暫存檔不收", Set(listing(inbox)) == all, "\(listing(inbox))")
        app.currentDate = { Date().addingTimeInterval(25 * 60 * 60) }
        defer { app.currentDate = { Date() } }
        await open(elsewhere.appendingPathComponent("c2-\(id).png"))
        app.setWorkspace(nil)
        app.setWorkspace(inbox)
        await app.cleanTask?.value
        check("自動清理：超過一天的進垃圾桶，其他都還在", Set(listing(inbox)) == all.subtracting([stale]), "\(listing(inbox))")
        check("自動清理：經過 didTrash，不顯示訊息、不進復原紀錄", trashedFiles.count == trashed + 1 && app.toasts.isEmpty && app.fileChanges.count == changes)
        check("自動清理：不清工作空間以外的資料夾", listing(elsewhere) == before, "\(listing(elsewhere))")
    }
}
#endif
