#if DEBUG
import AppKit
import Metal
import QuartzCore

/// 標記：工具、選取、樣式、快捷鍵、復原與輸出。位置都用圖片的像素表示，換算成畫布的位置再送出滑鼠事件。
extension SelfTest {
    private static let id = String(UUID().uuidString.prefix(8))
    private static let manager = FileManager.default

    static func testMarkup(_ samples: URL, _ work: URL) async {
        app.setWorkspace(nil)
        app.setPanel(nil)
        app.toasts = []
        app.cropRatio = .free
        let settings = app.editSettings
        (settings.sizeMode, settings.format, settings.saveFolder) = (.original, .original, nil)
        await testMarkupStyles(samples)
        await testMarkupDrawing(samples)
        await testMarkupSelection(samples)
        await testMarkupHitOrder(samples)
        await testMarkupKeys(samples)
        await testMarkupUndo(samples, work)
        await testMarkupReload(samples, work)
        await testMarkupOutput(samples, work)
        app.setEditPanel(false)
        app.setWorkspace(nil)
    }

    // MARK: 工具

    private static func makeFolder(_ work: URL, _ name: String, _ files: [(URL, String)] = []) -> URL {
        let folder = work.appendingPathComponent(name, isDirectory: true)
        try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
        for (source, name) in files { try? manager.copyItem(at: source, to: folder.appendingPathComponent(name)) }
        return folder
    }

    private static var edit: EditState { app.edit ?? EditState(imageSize: PixelSize(width: 1, height: 1)) }
    private static var markups: [Markup] { app.edit?.markups ?? [] }
    private static var markupStatus: String {
        "工具 \(app.markupTool) 選取 \(app.markupSelection.map { "\($0.tool)" } ?? "無") 物件 \(markups.map { "\($0.tool) \($0.frame)" }) 裁切 \(edit.crop) 步驟 \(app.editSteps.count) \(status)"
    }

    /// 圖片的像素在畫布上的位置。
    private static func at(_ x: Double, _ y: Double) -> CGPoint {
        guard let rect = canvas.geometry?.imageRect(origin: canvas.clipView.bounds.origin, at: canvas.scale) else { return .zero }
        return CGPoint(x: rect.minX + x * rect.width / Double(edit.canvasSize.width), y: rect.maxY - y * rect.height / Double(edit.canvasSize.height))
    }

    /// 從一個像素拖到另一個像素。
    private static func drag(_ from: (Double, Double), _ to: (Double, Double), shift: Bool = false, releases: Bool = true) {
        let modifiers: NSEvent.ModifierFlags = shift ? .shift : []
        mouse(.leftMouseDown, at: at(from.0, from.1), modifiers: modifiers)
        for step in 1...4 {
            let t = Double(step) / 4
            mouse(.leftMouseDragged, at: at(from.0 + (to.0 - from.0) * t, from.1 + (to.1 - from.1) * t), modifiers: modifiers)
        }
        if releases { mouse(.leftMouseUp, at: at(to.0, to.1), modifiers: modifiers) }
    }
    private static func click(_ x: Double, _ y: Double) {
        mouse(.leftMouseDown, at: at(x, y))
        mouse(.leftMouseUp, at: at(x, y))
    }

    /// 只按下或放開 Shift，指標沒有動。
    private static func shift(_ isDown: Bool) {
        guard let window, let event = NSEvent.keyEvent(with: .flagsChanged, location: .zero, modifierFlags: isDown ? .shift : [],
                                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                                       characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 56) else { return }
        window.firstResponder?.flagsChanged(with: event)
    }

    private static func isFrame(_ frame: CGRect?, _ x: Double, _ y: Double, _ width: Double, _ height: Double, _ tolerance: Double = 1) -> Bool {
        guard let frame else { return false }
        return near(frame.minX, x, tolerance) && near(frame.minY, y, tolerance) && near(frame.width, width, tolerance) && near(frame.height, height, tolerance)
    }

    /// 直接放一個物件進目前的圖片，算一步。
    @discardableResult private static func place(_ markup: Markup) -> Markup {
        app.change(to: edit.adding(markup), from: edit)
        return markup
    }
    private static func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ color: MarkupColor = .red) -> Markup {
        Markup(shape: .rectangle(MarkupRect(CGRect(x: x, y: y, width: width, height: height))), style: MarkupStyle(color: color, size: .large))
    }

    private static func undo() async { press(6, "z", .command); await app.fileTask?.value }
    private static func redo() async { press(6, "Z", [.command, .shift]); await app.fileTask?.value }

    /// 換一張乾淨的圖，打開面板。
    private static func start(_ samples: URL, _ path: String = "basic/photo_3000x2000.jpg") async {
        app.setEditPanel(false)
        await open(samples.appendingPathComponent(path))
        app.setEditPanel(true)
        await DebugHarness.settle()
    }

    // MARK: 樣式

    private static func testMarkupStyles(_ samples: URL) async {
        await start(samples)
        let settings = app.markupSettings, defaults = AppEnvironment.defaults
        check("標記：第一次使用是紅色、中，螢光筆是黃色", app.markupStyle == MarkupStyle(color: .red, size: .medium)
              && settings.style(for: .highlighter) == MarkupStyle(color: .yellow, size: .medium), "\(app.markupStyle)")
        app.perform(.setMarkupColor(.blue))
        app.perform(.setMarkupSize(.large))
        app.perform(.setMarkupTool(.highlighter))
        check("螢光筆：顯示自己的顏色，大小共用", app.markupStyle == MarkupStyle(color: .yellow, size: .large), "\(app.markupStyle)")
        app.perform(.setMarkupColor(.green))
        app.perform(.setMarkupTool(.arrow))
        check("螢光筆換顏色：不影響其他工具", app.markupStyle.color == .blue)
        let restored = MarkupSettings(defaults: defaults)
        check("樣式：重新開啟後還在", restored.style(for: .pen) == MarkupStyle(color: .blue, size: .large) && restored.style(for: .highlighter).color == .green)
        app.perform(.setMarkupTool(.mosaic))
        app.perform(.setMarkupColor(.white))
        app.perform(.setMarkupSize(.small))
        check("馬賽克：沒有顏色與大小", !app.hasMarkupStyle && settings.color == .blue && settings.size == .large)

        app.perform(.setMarkupTool(.select))
        place(box(500, 500, 600, 400, .purple))
        app.selectMarkup(markups.first)
        let steps = app.editSteps.count
        check("選取：面板顯示那個物件的樣式", app.markupStyle == MarkupStyle(color: .purple, size: .large))
        app.perform(.setMarkupColor(.orange))
        check("選取時換顏色：改那個物件，也成為之後的樣式", markups.first?.style?.color == .orange && settings.color == .orange && app.editSteps.count == steps + 1, markupStatus)
        app.perform(.setMarkupColor(.orange))
        check("換成相同的顏色：不記一步", app.editSteps.count == steps + 1)
        app.perform(.setMarkupSize(.small))
        check("選取時換大小：改那個物件，也成為之後的樣式", markups.first?.style?.size == .small && settings.size == .small && app.editSteps.count == steps + 2, markupStatus)
        await undo()
        check("⌘Z：樣式還原，面板跟著變", markups.first?.style == MarkupStyle(color: .orange, size: .large) && app.markupStyle.size == .large, markupStatus)
        app.selectMarkup(nil)
        app.perform(.setMarkupColor(.red))
        app.perform(.setMarkupSize(.medium))
        check("沒有選取時換樣式：不影響現有的物件", markups.first?.style == MarkupStyle(color: .orange, size: .large) && app.markupStyle == MarkupStyle())
        settings.setColor(.yellow, for: .highlighter)
    }

    // MARK: 畫

    private static func testMarkupDrawing(_ samples: URL) async {
        await start(samples)
        check("打開面板：工具是「選取」", app.markupTool == .select && app.markupSelection == nil)
        let crop = edit.crop
        for choice in MarkupToolChoice.available.dropFirst() {
            await start(samples)
            guard let tool = choice.tool else { continue }
            press(choice.keyCode)
            check("\(choice)：游標是十字", canvas.scrollView.documentCursor === NSCursor.crosshair)
            drag((600, 400), (1200, 900))
            let new = markups.last
            check("\(choice)：畫在拖過的地方", markups.count == 1 && new?.tool == tool && isFrame(new?.frame, 600, 400, 600, 500), markupStatus)
            check("\(choice)：樣式和面板相同", tool == .mosaic ? new?.style == nil : new?.style == app.markupSettings.style(for: tool), "\(String(describing: new?.style))")
            check("\(choice)：算一步，工具留著，新物件沒有選取", app.editSteps.count == 1 && app.markupTool == choice && app.markupSelection == nil && edit.crop == crop, markupStatus)
            let point = canvas.scale * 3000 / Double(edit.canvasSize.width) / (window?.backingScaleFactor ?? 1)
            drag((1500, 1500), (1500 + 2 / point, 1500))
            check("\(choice)：拖不到 3 點不會建立", markups.count == 1 && app.editSteps.count == 1, markupStatus)
            drag((-30, 500), (400, 700))
            check("\(choice)：起點在圖片外不會建立", markups.count == 1 && edit.crop == crop, markupStatus)
            drag((2500, 1700), (3300, 2300))
            check("\(choice)：拖到圖片外夾在邊界", markups.count == 2 && isFrame(markups.last?.frame, 2500, 1700, 500, 300), markupStatus)
        }

        // 點擊數是 2 時也是畫，不會切換倍率。
        await start(samples)
        press(MarkupToolChoice.rectangle.keyCode)
        mouse(.leftMouseDown, at: at(500, 500), clicks: 2)
        mouse(.leftMouseDragged, at: at(900, 800), clicks: 2)
        mouse(.leftMouseUp, at: at(900, 800), clicks: 2)
        check("連續快速地畫：不會當成點兩下", markups.count == 1 && app.zoom == .fit, markupStatus)

        // Shift
        drag((500, 500), (1100, 900), shift: true)
        check("Shift 畫矩形：正方形", isFrame(markups.last?.frame, 500, 500, 600, 600), markupStatus)
        drag((500, 500), (1100, 900), releases: false)
        let free = app.markupDrag?.markup?.frame
        shift(true)
        let square = app.markupDrag?.markup?.frame
        shift(false)
        let released = app.markupDrag?.markup?.frame
        check("畫到一半按下、放開 Shift：指標沒動也馬上生效", isFrame(free, 500, 500, 600, 400) && isFrame(square, 500, 500, 600, 600) && isFrame(released, 500, 500, 600, 400),
              "\(String(describing: free)) \(String(describing: square)) \(String(describing: released))")
        mouse(.leftMouseUp, at: at(1100, 900))
        press(MarkupToolChoice.line.keyCode)
        drag((500, 500), (1000, 560), shift: true)
        check("Shift 畫直線：水平", markups.last.map { near($0.frame.height, 0, 0.1) && $0.frame.width > 490 } == true, markupStatus)
        press(MarkupToolChoice.arrow.keyCode)
        drag((500, 500), (1000, 950), shift: true)
        check("Shift 畫箭頭：45 度", markups.last.map { near($0.frame.height, $0.frame.width, 0.1) && $0.frame.width > 400 } == true, markupStatus)

        // 放大之後
        await start(samples)
        app.setZoom(.scale(1))
        await DebugHarness.settle()
        let origin = canvas.clipView.bounds.origin
        press(MarkupToolChoice.pen.keyCode)
        drag((1400, 900), (1600, 1050))
        check("放大後畫：位置正確，畫面沒有平移", isFrame(markups.last?.frame, 1400, 900, 200, 150) && canvas.clipView.bounds.origin == origin, markupStatus)
        mouse(.leftMouseDown, at: at(1450, 950))
        mouse(.leftMouseDragged, at: at(1500, 950))
        canvas.setZoom(.scale(2), at: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
        check("畫的途中可以縮放", app.markupDrag != nil && near(canvas.scale, 2), markupStatus)
        mouse(.leftMouseDragged, at: at(1550, 950))
        mouse(.leftMouseUp, at: at(1550, 950))
        check("畫的途中縮放：接著畫在指標的位置", isFrame(markups.last?.frame, 1450, 950, 100, 0), markupStatus)

        // 打不開的圖
        await open(samples.appendingPathComponent("naming/broken.jpg"))
        press(MarkupToolChoice.rectangle.keyCode)
        drag((10, 10), (60, 60))
        check("打不開的圖：不能畫", app.edit == nil && app.markupDrag == nil && app.editSteps.isEmpty, markupStatus)
    }

    // MARK: 選取

    private static func testMarkupSelection(_ samples: URL) async {
        await start(samples)
        let a = place(box(500, 500, 600, 400)), b = place(box(1800, 1000, 500, 500, .blue))
        let steps = app.editSteps.count
        click(500, 700)
        check("點物件：選取，不記一步", app.markupSelection?.id == a.id && app.editSteps.count == steps && edit.markup(a.id) == a, markupStatus)
        check("選取：外框與八個控制點，大小固定", canvas.shownSelection?.handles.count == 8 && canvas.shownSelection?.handles.allSatisfy { $0.width == 10 && $0.height == 10 } == true,
              "\(String(describing: canvas.shownSelection))")
        if let frame = canvas.shownSelection?.frame {
            let half = Double(MarkupMetrics(canvas: edit.canvasSize).lineWidth(.large)) / 2
            let corner = at(500 - half, 900 + half), other = at(1100 + half, 500 - half)
            check("選取的外框：包住畫出來的線", near(frame.minX, corner.x, 1) && near(frame.minY, corner.y, 1) && near(frame.maxX, other.x, 1) && near(frame.maxY, other.y, 1), "\(frame)")
        }
        click(1800, 1200)
        check("點另一個物件：改選它", app.markupSelection?.id == b.id)
        app.setZoom(.scale(1))
        check("放大後：控制點一樣大", canvas.shownSelection?.handles.allSatisfy { $0.width == 10 } == true)
        app.setZoom(.fit)

        drag((1800, 1200), (1600, 1300))
        check("拖物件：移動", isFrame(edit.markup(b.id)?.frame, 1600, 1100, 500, 500) && app.markupSelection?.id == b.id && app.editSteps.count == steps + 1, markupStatus)
        drag((1600, 1300), (-900, 1300))
        check("拖出圖片：整個留在圖片內", isFrame(edit.markup(b.id)?.frame, 0, 1100, 500, 500), markupStatus)
        await undo()
        check("⌘Z：一次拖曳是一步", isFrame(edit.markup(b.id)?.frame, 1600, 1100, 500, 500), markupStatus)
        drag((2100, 1600), (2300, 1500))
        check("拖控制點：調整大小", isFrame(edit.markup(b.id)?.frame, 1600, 1100, 700, 400), markupStatus)
        drag((2300, 1500), (2200, 1500), shift: true)
        check("Shift 拖控制點：正方形", isFrame(edit.markup(b.id)?.frame, 1600, 1100, 600, 600), markupStatus)
        await undo()
        // 還原過的步驟在有新的一步之前仍然留在清單裡，所以從這裡重新數。
        let count = app.editSteps.count
        drag((1600, 1300), (1700, 1400), releases: false)
        press(KeyShortcuts.Key.escape)
        check("拖到一半按 Esc：只取消這一次", app.markupDrag == nil && isFrame(edit.markup(b.id)?.frame, 1600, 1100, 700, 400) && app.editSteps.count == count
              && app.markupSelection?.id == b.id, markupStatus)
        mouse(.leftMouseDragged, at: at(1900, 1600))
        mouse(.leftMouseUp, at: at(1900, 1600))
        check("取消之後繼續拖：沒有作用", isFrame(edit.markup(b.id)?.frame, 1600, 1100, 700, 400) && edit.crop == CropRect(x: 0, y: 0, width: edit.canvasSize.width, height: edit.canvasSize.height), markupStatus)
        for (name, modifiers) in [("⌘Z", NSEvent.ModifierFlags.command), ("⇧⌘Z", [.command, .shift])] {
            drag((1600, 1300), (1700, 1400), releases: false)
            press(6, name == "⌘Z" ? "z" : "Z", modifiers)
            mouse(.leftMouseUp, at: at(1700, 1400))
            check("拖到一半按 \(name)：只取消這一次", app.markupDrag == nil && isFrame(edit.markup(b.id)?.frame, 1600, 1100, 700, 400) && app.editSteps.count == count, markupStatus)
        }

        // 游標
        func cursor(_ x: Double, _ y: Double) -> NSCursor? {
            guard let window, let event = NSEvent.mouseEvent(with: .mouseMoved, location: canvas.convert(at(x, y), to: nil), modifierFlags: [], timestamp: 0,
                                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0) else { return nil }
            canvas.mouseMoved(with: event)
            return canvas.scrollView.documentCursor
        }
        check("游標：物件上是張開的手，空白處是原本的", cursor(500, 800) === NSCursor.openHand && cursor(1300, 300) == nil)
        let corner = cursor(2300, 1500)
        check("游標：控制點上是調整大小", corner != nil && corner !== NSCursor.openHand && corner !== NSCursor.crosshair)

        click(1300, 300)
        check("點空白處：取消選取", app.markupSelection == nil && canvas.shownSelection == nil && app.editSteps.count == count)
        click(1600, 1300)
        press(KeyShortcuts.Key.delete)
        check("⌫：刪除選取的物件", markups.map(\.id) == [a.id] && app.markupSelection == nil, markupStatus)
        await undo()
        check("⌘Z：刪除的物件回來，沒有選取", markups.map(\.id) == [a.id, b.id] && app.markupSelection == nil, markupStatus)
        click(1600, 1300)
        press(KeyShortcuts.Key.forwardDelete)
        check("Delete 鍵：刪除選取的物件", markups.map(\.id) == [a.id], markupStatus)

        // 選取的物件因為復原而不見
        press(MarkupToolChoice.rectangle.keyCode)
        drag((200, 1500), (500, 1800))
        press(MarkupToolChoice.select.keyCode)
        click(200, 1600)
        let isSelected = app.markupSelection != nil
        await undo()
        check("⌘Z 讓選取的物件不見：取消選取", isSelected && app.markupSelection == nil && canvas.shownSelection == nil, markupStatus)
        click(500, 700)
        press(MarkupToolChoice.pen.keyCode)
        check("改用畫圖的工具：取消選取", app.markupSelection == nil)

        // 文字物件：這一版還不能輸入，但可以顯示、選取、移動、改樣式與刪除。
        await start(samples)
        for content in ["QXimg 標記", "OK 👍"] {
            guard let text = Markup.text(content, at: CGPoint(x: 900, y: 1400), style: MarkupStyle(color: .black, size: .large), canvas: edit.canvasSize) else {
                check("文字「\(content)」：建立", false)
                continue
            }
            let before = colors([at(text.frame.midX, text.frame.midY)] + samplePoints(text.frame))
            place(text)
            await pause(50)
            check("文字「\(content)」：畫在圖片上", colors([at(text.frame.midX, text.frame.midY)] + samplePoints(text.frame)) != before)
            click(text.frame.midX, text.frame.midY)
            check("文字「\(content)」：可以選取，四個角有控制點", app.markupSelection?.id == text.id && canvas.shownSelection?.handles.count == text.handles.count, markupStatus)
            drag((text.frame.midX, text.frame.midY), (text.frame.midX + 200, text.frame.midY + 100))
            check("文字「\(content)」：可以移動", isFrame(edit.markup(text.id)?.frame, text.frame.minX + 200, text.frame.minY + 100, text.frame.width, text.frame.height), markupStatus)
            app.perform(.setMarkupColor(.blue))
            app.perform(.setMarkupSize(.small))
            check("文字「\(content)」：可以改顏色與大小", edit.markup(text.id)?.style == MarkupStyle(color: .blue, size: .small)
                  && (edit.markup(text.id)?.frame.height ?? .infinity) < text.frame.height, markupStatus)
            press(KeyShortcuts.Key.delete)
            check("文字「\(content)」：可以刪除", markups.isEmpty)
        }
        app.perform(.setMarkupColor(.red))
        app.perform(.setMarkupSize(.medium))
    }

    private static func samplePoints(_ frame: CGRect) -> [CGPoint] {
        (0..<100).map { at(frame.minX + frame.width * (Double($0 % 20) + 0.5) / 20, frame.minY + frame.height * (Double($0 / 20) + 0.5) / 5) }
    }

    // MARK: 和裁切、平移的先後

    private static func testMarkupHitOrder(_ samples: URL) async {
        await start(samples)
        _ = app.beginCropDrag()
        app.dragCrop(.resize(.bottomRight), by: CGSize(width: -1000, height: -800))
        app.endCropDrag()
        let crop = edit.crop
        // 右下角的控制點在 (2000, 1200)。
        let box = place(box(1900, 1200, 400, 300))
        drag((2000, 1200), (2100, 1300))
        check("物件蓋住裁切框的控制點：先拖物件", isFrame(edit.markup(box.id)?.frame, 2000, 1300, 400, 300) && edit.crop == crop, markupStatus)
        drag((2000, 1200), (2100, 1300))
        check("控制點上沒有物件：調整裁切框", edit.crop == CropRect(x: 0, y: 0, width: 2100, height: 1300) && isFrame(edit.markup(box.id)?.frame, 2000, 1300, 400, 300), markupStatus)
        // 選取的物件的控制點蓋住其他物件。
        let other = place(self.box(2300, 1550, 300, 300, .blue))
        app.selectMarkup(edit.markup(box.id))
        drag((2400, 1600), (2450, 1650))
        check("選取的物件的控制點：比其他物件優先", isFrame(edit.markup(box.id)?.frame, 2000, 1300, 450, 350) && edit.markup(other.id) == other, markupStatus)
        drag((1000, 600), (1100, 650))
        check("框內沒有物件：移動裁切框，選取留著", edit.crop.x == 100 && edit.crop.y == 50 && app.markupSelection?.id == box.id, markupStatus)
        let moved = edit.crop
        press(MarkupToolChoice.arrow.keyCode)
        drag((1000, 600), (1300, 700))
        drag((Double(moved.x + moved.width), Double(moved.y + moved.height)), (1500, 900))
        check("畫圖的工具：在裁切框與控制點上拖都是畫", edit.crop == moved && markups.count == 4, markupStatus)

        await start(samples)
        app.setZoom(.scale(1))
        await DebugHarness.settle()
        let origin = canvas.clipView.bounds.origin
        drag((1500, 1000), (1400, 950))
        check("選取工具：沒有物件、沒有裁切時是平移", canvas.clipView.bounds.origin.x > origin.x && edit.crop == CropRect(x: 0, y: 0, width: edit.canvasSize.width, height: edit.canvasSize.height) && app.editSteps.isEmpty, "\(origin) \(canvas.clipView.bounds.origin)")
        app.setZoom(.fit)
        mouse(.leftMouseDown, at: at(1500, 1000), clicks: 2)
        mouse(.leftMouseUp, at: at(1500, 1000), clicks: 2)
        check("選取工具：點兩下空白處切換倍率", app.zoom == .scale(1), status)
        app.setZoom(.fit)
    }

    // MARK: 按鍵

    private static func testMarkupKeys(_ samples: URL) async {
        await start(samples)
        for tool in MarkupToolChoice.available.reversed() {
            check("按鍵：\(tool)", press(tool.keyCode) && app.markupTool == tool, markupStatus)
        }
        check("按鍵 T：保留給文字，還不作用", !press(MarkupToolChoice.text.keyCode) && app.markupTool == .select)

        let index = app.index, count = app.items.count, changes = app.fileChanges.count
        check("沒有選取時 ⌫ 與 Delete 鍵：不攔下來", !press(KeyShortcuts.Key.delete) && !press(KeyShortcuts.Key.forwardDelete) && app.items.count == count && app.fileChanges.count == changes)
        place(box(500, 500, 600, 400))
        press(MarkupToolChoice.rectangle.keyCode)
        drag((1500, 1000), (1700, 1200), releases: false)
        check("Esc：先取消正在畫的", press(KeyShortcuts.Key.escape) && app.markupDrag == nil && app.markupTool == .rectangle && markups.count == 1, markupStatus)
        mouse(.leftMouseUp, at: at(1700, 1200))
        check("Esc：再回到選取工具", press(KeyShortcuts.Key.escape) && app.markupTool == .select, markupStatus)
        click(500, 700)
        check("Esc：取消選取", app.markupSelection != nil && press(KeyShortcuts.Key.escape) && app.markupSelection == nil, markupStatus)
        check("Esc：都沒有時不攔下來", !press(KeyShortcuts.Key.escape) && app.isEditPanelVisible)
        drag((1500, 1000), (1700, 1200), releases: false)
        mouse(.leftMouseUp, at: at(1700, 1200))
        drag((500, 700), (600, 700), shift: true, releases: false)
        check("按著 Shift 按 Esc：也能取消", press(KeyShortcuts.Key.escape, "", .shift) && app.markupDrag == nil, markupStatus)
        mouse(.leftMouseUp, at: at(600, 700))

        // 對話框與輸入欄位
        app.beginRename()
        _ = await waitUntil { window?.attachedSheet != nil }
        check("對話框開著：按鍵不作用", window?.attachedSheet != nil && MarkupToolChoice.available.allSatisfy { !press($0.keyCode) } && app.markupTool == .select)
        app.renameDraft = nil
        _ = await waitUntil { window?.attachedSheet == nil }
        app.editSettings.sizeMode = .longSide
        func field(_ view: NSView?) -> NSTextField? {
            guard let view else { return nil }
            if let field = view as? NSTextField, field.isEditable, field.accessibilityLabel() == String(localized: "Long Side") { return field }
            return view.subviews.lazy.compactMap { field($0) }.first
        }
        _ = await waitUntil { field(window?.contentView) != nil }
        app.selectMarkup(markups.first)
        window?.makeFirstResponder(field(window?.contentView))
        check("輸入欄位裡：按鍵不作用，⌫ 也不會刪物件", window?.firstResponder is NSText && MarkupToolChoice.available.allSatisfy { !press($0.keyCode) }
              && !press(KeyShortcuts.Key.delete) && app.markupTool == .select && markups.count == 1, markupStatus)
        window?.makeFirstResponder(canvas)
        app.editSettings.sizeMode = .original

        // 選單
        let title = String(localized: "Markup")
        func menu() -> NSMenuItem? { allItems(NSApp.mainMenu).first { $0.title == title && $0.submenu != nil } }
        /// SwiftUI 在選單打開前才更新內容。
        func tools() -> [NSMenuItem] {
            menu()?.menu.map { $0.delegate?.menuNeedsUpdate?($0) }
            menu()?.submenu.map { $0.delegate?.menuNeedsUpdate?($0) }
            return menu()?.submenu?.items.filter { !$0.isSeparatorItem } ?? []
        }
        press(MarkupToolChoice.pen.keyCode)
        check("選單：八個工具與「刪除標記」，目前的工具打勾", await waitUntil { tools().map { $0.state == .on } == [false, false, false, false, false, true, false, false, false] },
              "\(tools().map { "\($0.title) \($0.state.rawValue)" })")
        check("選單：標題帶有按鍵", zip(tools(), MarkupToolChoice.available).allSatisfy { item, tool in
            item.title.contains(["select": "V", "arrow": "A", "rectangle": "R", "ellipse": "O", "line": "L", "pen": "P", "highlighter": "H", "mosaic": "M"][tool.rawValue] ?? "?")
        }, "\(tools().map(\.title))")
        check("選單：沒有選取時「刪除標記」停用", await waitUntil { tools().last?.isEnabled == false })
        press(MarkupToolChoice.select.keyCode)
        app.selectMarkup(markups.first)
        check("選單：有選取時「刪除標記」可用", await waitUntil { tools().last?.isEnabled == true })
        app.selectMarkup(nil)

        press(KeyShortcuts.Key.right)
        await DebugHarness.settle()
        check("方向鍵：照樣換圖，標記不留到下一張", app.index != index && markups.isEmpty && app.editSteps.isEmpty, markupStatus)
        press(MarkupToolChoice.line.keyCode)
        press(KeyShortcuts.Key.left)
        await DebugHarness.settle()
        check("換圖：工具留著", app.markupTool == .line && app.index == index)
        app.setEditPanel(false)
        check("面板關著：按鍵不作用", MarkupToolChoice.available.allSatisfy { !press($0.keyCode) } && app.markupTool == .select)
        check("面板關著：子選單的項目全部停用", await waitUntil { tools().count == 9 && tools().allSatisfy { !$0.isEnabled } }, "\(tools().map(\.isEnabled))")
        app.setEditPanel(true)
        app.setEditPanel(false)
        app.perform(.toggleGrid)
        check("網格裡：按鍵與指令不作用", app.isGridVisible && MarkupToolChoice.available.allSatisfy { !press($0.keyCode) } && app.markupTool == .select)
        app.perform(.toggleGrid)
        await DebugHarness.settle()
        app.setEditPanel(true)
        press(MarkupToolChoice.line.keyCode)
        app.setEditPanel(false)
        app.setEditPanel(true)
        check("重新打開面板：回到選取工具", app.markupTool == .select)
    }

    // MARK: 復原

    private static func testMarkupUndo(_ samples: URL, _ work: URL) async {
        let folder = makeFolder(work, "markup-undo", [(samples.appendingPathComponent("orientation/o1.jpg"), "m1-\(id).jpg"),
                                                      (samples.appendingPathComponent("orientation/o2.jpg"), "m2-\(id).jpg")])
        let inbox = makeFolder(work, "markup-undo-inbox")
        app.setEditPanel(false)
        app.setWorkspace(inbox)
        await open(folder.appendingPathComponent("m1-\(id).jpg"))
        app.setEditPanel(true)
        func files() -> [String] { ((try? manager.contentsOfDirectory(atPath: inbox.path)) ?? []).sorted() }
        var states: [(EditState?, [String])] = [(app.edit, files())]
        func step() { states.append((app.edit, files())) }

        press(MarkupToolChoice.arrow.keyCode)
        drag((40, 40), (120, 90)); step()
        press(MarkupToolChoice.rectangle.keyCode)
        drag((150, 60), (230, 130)); step()
        press(MarkupToolChoice.select.keyCode)
        drag((150, 100), (130, 110)); step()
        app.perform(.setMarkupColor(.green)); step()
        drag((300, 200), (280, 180)); step()          // 裁切
        press(15, "r", .command); step()
        press(14, "e", .command); await app.fileTask?.value; step()
        press(MarkupToolChoice.select.keyCode)
        app.selectMarkup(markups.first)
        press(KeyShortcuts.Key.delete); step()
        press(MarkupToolChoice.mosaic.keyCode)
        drag((50, 50), (100, 100)); step()
        check("交錯的操作：每一步都有改變", zip(states, states.dropFirst()).allSatisfy { $0 != $1 } && states.count == 10 && app.editSteps.count == 8, markupStatus)
        for index in stride(from: states.count - 2, through: 0, by: -1) {
            await undo()
            check("標記、裁切、旋轉、匯出交錯：⌘Z 回到第 \(index) 步", app.edit == states[index].0 && files() == states[index].1, markupStatus)
        }
        for index in 1..<states.count {
            await redo()
            check("標記、裁切、旋轉、匯出交錯：⇧⌘Z 到第 \(index) 步", app.edit == states[index].0 && files() == states[index].1, markupStatus)
        }

        // 旋轉四次回到原樣
        let before = edit
        app.selectMarkup(markups.first)
        let selected = app.markupSelection?.id
        press(15, "r", .command)
        check("旋轉：標記跟著轉，選取留著", markups != before.markups && app.markupSelection?.id == selected && canvas.shownSelection != nil, markupStatus)
        for _ in 0..<3 { press(15, "r", .command) }
        check("旋轉四次：和原本相同", edit == before, markupStatus)

        app.step(1)
        await DebugHarness.settle()
        check("換圖：標記的步驟全部移除，檔案操作留著", app.editSteps.isEmpty && markups.isEmpty && files().count == 1)
        await undo()
        check("換圖後 ⌘Z：還原匯出", files().isEmpty, "\(files())")
        app.setWorkspace(nil)
        app.perform(.setMarkupColor(.red))
    }

    // MARK: 重新載入與動畫

    private static func testMarkupReload(_ samples: URL, _ work: URL) async {
        let photo = samples.appendingPathComponent("basic/photo_3000x2000.jpg")
        let folder = makeFolder(work, "markup-reload", [(photo, "r1-\(id).jpg")]), file = folder.appendingPathComponent("r1-\(id).jpg")
        app.setEditPanel(false)
        await open(file)
        app.setEditPanel(true)
        let a = place(box(500, 500, 600, 400))
        func overwrite(_ source: URL) async -> Bool {
            let old = app.displayed?.image.image
            try? Data(contentsOf: source).write(to: file)
            return await waitUntil { app.displayed?.image.image !== old && app.displayed?.item == app.current }
        }
        app.selectMarkup(a)
        check("檔案在外部更新而尺寸相同：標記留著", await overwrite(photo) && markups == [a] && app.editSteps.count == 1, markupStatus)
        check("檔案在外部更新而尺寸不同：標記丟掉", await overwrite(samples.appendingPathComponent("orientation/o1.jpg")) && markups.isEmpty && app.editSteps.isEmpty
              && app.markupSelection == nil, markupStatus)

        // 放大後換成完整解析度，馬賽克的預覽跟著換。
        await start(samples)
        let mosaic = place(Markup(shape: .mosaic(CropRect(x: 1300, y: 900, width: 400, height: 200))))
        func isCurrent(_ id: Markup.ID) -> Bool { canvas.markupRenderer.mosaicFrames[id]?.isCurrent == true }
        check("馬賽克：預覽出現在自己的範圍", await waitUntil { isCurrent(mosaic.id) } && canvas.markupRenderer.mosaicFrames[mosaic.id]?.clip == mosaic.frame, "\(canvas.markupRenderer.mosaicFrames)")
        var renewed = 0
        canvas.markupRenderer.onMosaic = { _ in renewed += 1 }
        app.setZoom(.scale(1))
        check("馬賽克：換成完整解析度後重算", await waitUntil { canvas.contents?.width == 3000 && renewed > 0 && isCurrent(mosaic.id) }, "\(renewed) \(status)")
        app.setZoom(.fit)
        app.perform(.rotateRight)
        check("馬賽克：旋轉後在新的位置", await waitUntil { isCurrent(mosaic.id) } && canvas.markupRenderer.mosaicFrames[mosaic.id]?.clip == edit.markup(mosaic.id)?.frame, "\(canvas.markupRenderer.mosaicFrames)")
        app.setEditPanel(false)
        check("面板關著：標記不顯示", canvas.markupRenderer.layer.isHidden && canvas.markupRenderer.mosaicFrames.isEmpty)

        await start(samples, "animated/anim.gif")
        _ = await waitUntil { (app.animation?.frameCount ?? 0) > 1 }
        let size = edit.canvasSize
        let block = place(Markup(shape: .mosaic(CropRect(x: size.width / 4, y: size.height / 4, width: size.width / 2, height: size.height / 2))))
        _ = await waitUntil { isCurrent(block.id) }
        renewed = 0
        app.perform(.nextFrame)
        check("動畫換格：標記留著，馬賽克重算", await waitUntil { renewed > 0 && isCurrent(block.id) } && markups == [block], markupStatus)
        canvas.markupRenderer.onMosaic = nil
    }

    // MARK: 畫面與輸出相同

    private static func testMarkupOutput(_ samples: URL, _ work: URL) async {
        let folder = makeFolder(work, "markup-output", [(samples.appendingPathComponent("orientation/o1.jpg"), "p-\(id).jpg")])
        app.setEditPanel(false)
        await open(folder.appendingPathComponent("p-\(id).jpg"))
        app.setEditPanel(true)
        app.editSettings.format = .format(.png)
        func export() async -> CGImage? {
            let before = Set((try? manager.contentsOfDirectory(atPath: folder.path)) ?? [])
            press(14, "e", .command)
            await app.fileTask?.value
            guard let name = Set((try? manager.contentsOfDirectory(atPath: folder.path)) ?? []).subtracting(before).first(where: { $0.hasSuffix(".png") }),
                  let source = CGImageSourceCreateWithURL(folder.appendingPathComponent(name) as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        }
        let plain = await export()
        // 測試圖是四格單色，馬賽克要跨過中線才看得出來。
        let all = Array(MarkupSamples.all(in: edit.canvasSize).dropLast()) + [Markup(shape: .mosaic(CropRect(x: 122, y: 128, width: 64, height: 40)))]
        app.change(to: all.reduce(edit) { $0.adding($1) }, from: edit)
        guard let plain, let marked = await export() else { return check("標記的輸出：有檔案", false) }
        let base = Picture(plain), output = Picture(marked)
        check("匯出：標記畫在自己的位置", all.allSatisfy { markup in
            let area = markup.selectionFrame(in: edit.canvasSize)
            return output.differs(from: base, in: area)
        } && !output.differs(from: base, in: CGRect(x: 0, y: 0, width: 300, height: 15)))
        let rectangle = all[1].frame, color = output.color(Int(rectangle.midX), Int(rectangle.minY.rounded()))
        check("匯出：顏色是標記的顏色", color[2] > 200 && color[0] < 60, "\(color)")
        let mosaic = all[7].frame, cell = MarkupMetrics(canvas: edit.canvasSize).mosaicCell
        check("匯出：馬賽克是一格一格的", (0..<Int(mosaic.width) / cell).allSatisfy { index in
            let x = Int(mosaic.minX) + index * cell, y = Int(mosaic.minY)
            return output.color(x, y) == output.color(x + cell - 1, y + cell - 1)
        }, "\(mosaic) \(cell)")

        // 一個圖片像素剛好是一個螢幕像素。馬賽克另外用系統的合成引擎檢查。
        app.setZoom(.scale(1))
        _ = await waitUntil { canvas.markupRenderer.mosaicFrames[all[7].id]?.isCurrent == true }
        let area = CGRect(x: 8, y: 8, width: 284, height: 184)
        if let screen = capture() {
            let bad = screen.mismatches(output, in: area, except: mosaic), moved = screen.mismatches(output, in: area, except: mosaic, shiftedBy: 3)
            check("畫面和輸出相同：誤差在 1 個螢幕像素內", bad <= 5 && moved > 100, "不同的像素 \(bad)，故意移動 3 個像素時 \(moved)")
        } else {
            check("畫面和輸出相同：截得到畫布", false)
        }
        if let image = app.displayed?.image.image, let composited = await composite(image, all) {
            let bad = composited.mismatches(output, in: area), moved = composited.mismatches(output, in: area, shiftedBy: 3)
            check("系統合成的標記與馬賽克和輸出相同：誤差在 1 個螢幕像素內", bad <= 5 && moved > 100, "不同的像素 \(bad)，故意移動 3 個像素時 \(moved)")
        } else {
            DebugHarness.log("略過：沒有 Metal，不能檢查系統合成的結果")
        }

        // 裁切之外的標記留在畫面上，輸出沒有。
        app.setEditPanel(false)
        let closed = await export()
        check("面板關著的匯出：沒有標記", closed.map { !Picture($0).differs(from: base, in: CGRect(x: 0, y: 0, width: 300, height: 200)) } == true)
        app.editSettings.format = .original
    }

    /// sRGB 的像素，(0, 0) 是左上角。
    private struct Picture {
        let width: Int, height: Int
        private var bytes: [UInt8]

        init(_ image: CGImage) {
            (width, height) = (image.width, image.height)
            bytes = [UInt8](repeating: 0, count: width * height * 4)
            bytes.withUnsafeMutableBytes { buffer in
                CGContext(data: buffer.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                    .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
        }

        func color(_ x: Int, _ y: Int) -> [Int] {
            let index = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
            return bytes[index..<index + 3].map(Int.init)
        }

        func differs(from other: Picture, in area: CGRect) -> Bool {
            pixels(in: area).contains { x, y in zip(color(x, y), other.color(x, y)).contains { abs($0 - $1) > 40 } }
        }

        /// 有幾個像素在另一張圖的同一個位置與周圍一格裡，都找不到相近的顏色。
        func mismatches(_ other: Picture, in area: CGRect, except hole: CGRect = .null, shiftedBy shift: Int = 0) -> Int {
            pixels(in: area).count { x, y in
                guard !hole.insetBy(dx: -2, dy: -2).contains(CGPoint(x: x, y: y)) else { return false }
                let mine = color(x, y)
                return !(-1...1).contains { dx in
                    (-1...1).contains { dy in zip(mine, other.color(x + dx + shift, y + dy)).allSatisfy { abs($0 - $1) <= 48 } }
                }
            }
        }

        private func pixels(in area: CGRect) -> [(Int, Int)] {
            (Int(area.minY)..<Int(area.maxY)).flatMap { y in (Int(area.minX)..<Int(area.maxX)).map { ($0, y) } }
        }
    }

    private static func snapshot() -> CGImage? {
        guard let bitmap = canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds) else { return nil }
        canvas.cacheDisplay(in: canvas.bounds, to: bitmap)
        return bitmap.cgImage
    }

    /// 畫布上圖片的範圍，一個螢幕像素一個像素。倍率要剛好是 100%。
    private static func capture() -> Picture? {
        guard let image = snapshot() else { return nil }
        let scale = Double(image.width) / canvas.bounds.width, corner = at(0, 0)
        let area = CGRect(x: (corner.x * scale).rounded(), y: ((canvas.bounds.height - corner.y) * scale).rounded(),
                          width: Double(edit.canvasSize.width), height: Double(edit.canvasSize.height))
        return image.cropping(to: area).map(Picture.init)
    }

    private static func colors(_ points: [CGPoint]) -> [[Int]] {
        guard let image = snapshot() else { return [] }
        let picture = Picture(image), scale = Double(image.width) / canvas.bounds.width
        return points.map { picture.color(Int($0.x * scale), Int((canvas.bounds.height - $0.y) * scale)) }
    }

    /// 用系統的合成引擎（和畫面相同）把圖片與標記合成成一張圖。`cacheDisplay` 不套用最近點放大，看不出馬賽克的樣子。
    private static func composite(_ image: CGImage, _ markups: [Markup]) async -> Picture? {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        let size = PixelSize(width: image.width, height: image.height), bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size.width, height: size.height, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }

        let root = PlainLayer(), picture = PlainLayer(), renderer = MarkupRenderer()
        root.frame = bounds
        picture.frame = bounds
        picture.contents = image
        root.addSublayer(picture)
        root.addSublayer(renderer.layer)
        renderer.setSize(bounds.size, canvas: size)
        var ready = 0
        renderer.onMosaic = { _ in ready += 1 }
        renderer.show(markups, live: nil, canvas: size, source: .init(image: image, imageSize: size, rotation: .none, number: 1))
        guard await waitUntil({ ready == markups.count { $0.tool == .mosaic } }) else { return nil }

        let compositor = CARenderer(mtlTexture: texture, options: [kCARendererMetalCommandQueue: queue, kCARendererColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!])
        compositor.layer = root
        compositor.bounds = bounds
        CATransaction.flush()
        compositor.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        compositor.addUpdate(bounds)
        compositor.render()
        compositor.endFrame()
        // 排在同一個佇列後面，它完成時前面的也完成了。
        guard let marker = queue.makeCommandBuffer() else { return nil }
        await withCheckedContinuation { continuation in
            marker.addCompletedHandler { _ in continuation.resume() }
            marker.commit()
        }
        // 圖層的 y 向上，貼圖的第一列是最下面。
        var bytes = [UInt8](repeating: 0, count: size.width * size.height * 4)
        texture.getBytes(&bytes, bytesPerRow: size.width * 4, from: MTLRegionMake2D(0, 0, size.width, size.height), mipmapLevel: 0)
        let rows = (0..<size.height).reversed().flatMap { bytes[$0 * size.width * 4..<($0 + 1) * size.width * 4] }
        guard let provider = CGDataProvider(data: Data(rows) as CFData),
              let result = CGImage(width: size.width, height: size.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size.width * 4,
                                   space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return Picture(result)
    }
}
#endif
