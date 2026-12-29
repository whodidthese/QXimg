#if DEBUG
import AppKit

/// 標記的文字：輸入、結束、再改、位置、輸入法與復原。
extension SelfTest {
    private static var input: MarkupTextView? { canvas.textEditor?.textView }
    private static var content: String? {
        guard case .text(let text)? = markups.last?.shape else { return nil }
        return text.content
    }
    private static var steps: Int { app.editSteps.count }
    private static var textStatus: String { "輸入框 \(input.map { "「\($0.string)」" } ?? "無") 焦點 \(window?.firstResponder.map { "\(type(of: $0))" } ?? "無") \(markupStatus)" }

    /// 按鍵送到取得焦點的檢視，和使用者打字時相同。
    private static func key(_ code: UInt16, _ characters: String = "", _ modifiers: NSEvent.ModifierFlags = []) {
        guard !press(code, characters, modifiers), let event = DebugHarness.keyEvent(characters, keyCode: code, modifiers: modifiers, window: window) else { return }
        window?.firstResponder?.keyDown(with: event)
    }
    /// 系統把同一個事件裡的變動算成一次還原，要再處理一個事件才會分開，只等時間不夠。
    private static func nextEvent() async {
        if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                                          subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(event, atStart: false) }
        await pause(20)
    }
    private static func enter(_ text: String) { input?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    private static func escape() { key(KeyShortcuts.Key.escape, "\u{1b}") }
    private static func newline() { key(KeyShortcuts.Key.return, "\r") }
    private static func doubleClick(_ x: Double, _ y: Double) {
        click(x, y)
        mouse(.leftMouseDown, at: at(x, y), clicks: 2)
        mouse(.leftMouseUp, at: at(x, y), clicks: 2)
    }
    private static func write(_ text: String, _ x: Double, _ y: Double) {
        if app.markupTool != .text { app.perform(.setMarkupTool(.text)) }
        click(x, y)
        enter(text)
        escape()
    }

    static func testMarkupText(_ samples: URL, _ work: URL) async {
        await testTextInput(samples)
        await testTextEditing(samples)
        await testTextPosition(work)
        await testTextInterruptions(samples, work)
        await testInputMethod(samples)
        await testTextUndo(samples)
        app.perform(.setMarkupColor(.red))
        app.perform(.setMarkupSize(.medium))
        app.setEditPanel(false)
    }

    // MARK: 輸入與結束

    private static func testTextInput(_ samples: URL) async {
        await start(samples)
        key(MarkupToolChoice.text.keyCode, "t")
        check("文字工具：按 T，游標是 I 形", app.markupTool == .text && canvas.scrollView.documentCursor === NSCursor.iBeam, textStatus)
        click(-40, 500)
        check("文字工具：點在圖片外沒有作用", input == nil && app.markupInput == nil, textStatus)
        click(700, 500)
        check("文字工具：點一下出現輸入框並取得焦點", input != nil && window?.firstResponder === input && markups.isEmpty && steps == 0, textStatus)
        check("空的輸入框：看得到外框與輸入游標", canvas.textEditor.map { $0.frame.width > 10 && $0.frame.height > 10 && $0.caretFrame != nil } == true,
              "\(String(describing: canvas.textEditor?.frame))")
        check("輸入框：沒有底色，只收純文字，不自動修改", input.map { input in
            !input.drawsBackground && !input.isRichText && !input.isAutomaticQuoteSubstitutionEnabled && !input.isAutomaticDashSubstitutionEnabled
                && !input.isAutomaticTextReplacementEnabled && !input.isAutomaticSpellingCorrectionEnabled && !input.isContinuousSpellCheckingEnabled
                && !input.isAutomaticTextCompletionEnabled && input.inlinePredictionType == .no && input.acceptableDragTypes.isEmpty
        } == true)
        key(0, "a")
        enter("\"b\" -- c")
        newline()
        enter("第二行 👍")
        check("打字：Return 換行，打什麼就是什麼", input?.string == "a\"b\" -- c\n第二行 👍", textStatus)
        check("輸入框：TextKit 2", input?.textLayoutManager != nil)
        let style = app.markupSettings.style(for: .text)
        if let frame = canvas.textEditor?.frame, let text = Markup.text(input?.string ?? "", at: CGPoint(x: 700, y: 500), style: style, canvas: edit.canvasSize) {
            let corner = at(700, 500), other = at(text.frame.maxX, text.frame.maxY)
            check("輸入框：寬度跟著內容，不自動換行", near(frame.minX + 4, corner.x, 1) && near(frame.maxY - 4, corner.y, 1) && near(frame.maxX - 4, other.x, 1)
                  && near(frame.minY + 4, other.y, 1), "\(frame) \(corner) \(other)")
        }
        escape()
        check("Esc：完成輸入，位置、內容與樣式正確，工具不變、沒有選取", input == nil && content == "a\"b\" -- c\n第二行 👍" && steps == 1
              && markups.last.map { near($0.frame.minX, 700, 1) && near($0.frame.minY, 500, 1) && $0.style == style } == true
              && app.markupTool == .text && app.markupSelection == nil && window?.firstResponder === canvas, textStatus)
        // 按住 Esc 不放
        if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0, context: nil,
                                        characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: true, keyCode: KeyShortcuts.Key.escape) {
            check("Esc 按住不放：只結束輸入", KeyShortcuts.handle(event) && app.markupTool == .text)
        }

        click(300, 1200)
        enter("QX")
        key(KeyShortcuts.Key.return, "\r", .command)
        check("⌘Return：完成輸入", input == nil && content == "QX" && markups.count == 2 && steps == 2, textStatus)

        click(300, 1500)
        enter("外面")
        let origin = canvas.clipView.bounds.origin, crop = edit.crop
        click(2000, 1500)
        check("在外面點一下：只結束輸入", input == nil && content == "外面" && markups.count == 3 && steps == 3 && app.markupSelection == nil
              && app.markupTool == .text && canvas.clipView.bounds.origin == origin && edit.crop == crop, textStatus)
        mouse(.leftMouseDown, at: at(2000, 1500), clicks: 2)
        mouse(.leftMouseUp, at: at(2000, 1500), clicks: 2)
        check("結束的那一下點了兩下：第二下也不作用", input == nil && app.zoom == .fit)
        click(2000, 1500)
        check("再點一下：開始新的", input != nil && input?.string == "")
        for blank in ["", "  \n \n"] {
            if input == nil { click(2000, 1500) }
            enter(blank)
            escape()
            check("沒有看得到的字（\(blank.count) 個空白）：不建立，不記一步", markups.count == 3 && steps == 3 && input == nil, textStatus)
        }

        // 貼上與剪貼簿
        click(300, 300)
        let board = app.pasteboard, rich = NSAttributedString(string: "一\t二\r\n三", attributes: [.font: NSFont.systemFont(ofSize: 40), .foregroundColor: NSColor.green])
        board.clearContents()
        board.writeObjects([rich])
        key(9, "v", .command)
        check("⌘V：只留文字，換行統一，Tab 換成空白", input?.string == "一    二\n三" && app.openNumber > 0, textStatus)
        key(0, "a", .command)
        check("⌘A：全選輸入框裡的字", input?.selectedRange() == NSRange(location: 0, length: 8), textStatus)
        key(8, "c", .command)
        check("⌘C：拷貝選取的字，不是圖片", board.string(forType: .string) == "一    二\n三" && board.string(forType: .fileURL) == nil && board.data(forType: .png) == nil)
        await nextEvent()
        key(7, "x", .command)
        await nextEvent()
        check("⌘X：剪下選取的字", input?.string == "" && board.string(forType: .string) == "一    二\n三")
        key(6, "z", .command)
        check("⌘Z：輸入框自己的還原", input?.string == "一    二\n三" && steps == 3 && markups.count == 3, textStatus)
        key(6, "Z", [.command, .shift])
        check("⇧⌘Z：輸入框自己的重做", input?.string == "" && steps == 3, textStatus)
        escape()

        // 超出圖片
        click(2900, 1950)
        enter("超出圖片的文字")
        escape()
        check("文字可以超出圖片，不推回來", markups.last.map { near($0.frame.minX, 2900, 1) && near($0.frame.minY, 1950, 1) && $0.frame.maxX > 3000 } == true, textStatus)

        // 輸入框是畫布的子 view，可以比畫布大。畫布不裁切的話，超出的部分會畫到旁邊的面板上。
        click(1500, 1000)
        enter(String(repeating: "很長的一行文字 ", count: 60))
        check("輸入框比畫布大：超出的部分由畫布裁掉", canvas.textEditor.map { $0.frame.maxX > canvas.bounds.maxX } == true && canvas.clipsToBounds,
              "\(canvas.textEditor?.frame ?? .zero) \(canvas.bounds)")
        escape()
    }

    // MARK: 再改

    private static func testTextEditing(_ samples: URL) async {
        await start(samples)
        guard let text = Markup.text("ABCDEF 標記\n第二行", at: CGPoint(x: 600, y: 600), style: MarkupStyle(color: .blue, size: .large), canvas: edit.canvasSize) else { return }
        place(text)
        place(box(1500, 1000, 300, 300))
        let base = steps, other = markups[1]
        func shownLayers() -> Int { canvas.markupRenderer.layer.sublayers?.count ?? 0 }
        let layers = shownLayers()
        doubleClick(text.frame.minX + 3, text.frame.minY + 20)
        check("雙擊文字：出現輸入框，內容與樣式是原本的", input?.string == "ABCDEF 標記\n第二行" && app.markupStyle == MarkupStyle(color: .blue, size: .large)
              && app.markupTool == .select && app.zoom == .fit, textStatus)
        check("雙擊文字：輸入游標在點的位置", input?.selectedRange() == NSRange(location: 0, length: 0), "\(String(describing: input?.selectedRange()))")
        check("編輯期間：原本畫的那一個與外框不顯示", shownLayers() == layers - 1 && canvas.shownSelection == nil, "\(shownLayers()) \(layers)")
        escape()
        check("沒有改：不記一步，物件不變，仍然選取著", edit.markup(text.id) == text && steps == base && app.markupSelection?.id == text.id && shownLayers() == layers, textStatus)

        doubleClick(text.frame.minX + 30, text.frame.maxY - 20)
        let second = input?.selectedRange().location ?? 0
        check("雙擊第二行：輸入游標在第二行", second >= 10, "\(second)")
        input?.setSelectedRange(NSRange(location: 6, length: 0))
        enter("!")
        click(2500, 300)
        check("改內容：算一步，仍然選取著", edit.markup(text.id).flatMap { if case .text(let text) = $0.shape { text.content } else { nil } } == "ABCDEF! 標記\n第二行"
              && steps == base + 1 && app.markupSelection?.id == text.id && markups.count == 2 && markups[1] == other, textStatus)

        app.perform(.setMarkupTool(.text))
        click(text.frame.midX, text.frame.midY)
        check("文字工具點現有的文字：改那一個", input?.string == "ABCDEF! 標記\n第二行" && app.markupInput?.original?.id == text.id, textStatus)
        escape()
        check("文字工具改完：沒有選取", app.markupSelection == nil && app.markupTool == .text && steps == base + 1)

        app.perform(.setMarkupTool(.select))
        doubleClick(text.frame.midX, text.frame.midY)
        input?.selectAll(nil)
        key(KeyShortcuts.Key.delete, "\u{7f}")
        enter("  ")
        escape()
        check("改成空白：刪除那個物件，算一步", edit.markup(text.id) == nil && markups == [other] && steps == base + 2 && app.markupSelection == nil, textStatus)
        await undo()
        check("⌘Z：文字回來", edit.markup(text.id) != nil && markups.count == 2, textStatus)
    }

    // MARK: 位置

    /// 結束的前後各拍一張，比較字的像素落在哪裡。
    private static func testTextPosition(_ work: URL) async {
        let folder = makeFolder(work, "markup-text"), url = folder.appendingPathComponent("white.png")
        guard let context = CGContext(data: nil, width: 2600, height: 1800, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: 2600, height: 1800))
        guard let image = context.makeImage(), let output = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(output, image, nil)
        CGImageDestinationFinalize(output)
        app.setEditPanel(false)
        await open(url)
        app.setEditPanel(true)
        app.markupSettings.setColor(.red, for: .text)
        let texts = ["Hamburg gjp 123", "標記文字\n第二行，中文", "OK 👍 表情 😀 end"]
        // 倍率越高，排版的差別越明顯。
        for (name, zoom, texts) in [("符合視窗", ZoomMode.fit, texts), ("200%", .scale(2), texts), ("400%", .scale(4), ["標gA"])] {
            for text in texts {
                app.setZoom(zoom)
                await DebugHarness.settle()
                app.perform(.setMarkupTool(.text))
                zoom == .scale(4) ? click(1300, 900) : click(1100, 800)
                enter(text)
                guard let editor = canvas.textEditor, let caret = editor.caretFrame else { check("字的位置：有輸入框", false); continue }
                let area = editor.frame.insetBy(dx: 2, dy: 2), rows = text.split(separator: "\n").count
                let before = ink(area, except: caret, rows: rows)
                escape()
                await pause(20)
                let after = ink(area, except: caret, rows: rows)
                let difference = zip(before, after).map { max(abs($0.minX - $1.minX), abs($0.maxX - $1.maxX), abs($0.minY - $1.minY), abs($0.maxY - $1.maxY)) }.max()
                check("結束前後字不跳（\(name)，\(text.replacing("\n", with: "／"))）", before.count == rows && after.count == rows && (difference ?? 99) <= 1, "\(before) \(after)")
                app.selectMarkup(nil)
                await undo()
            }
        }
        app.setZoom(.fit)
    }

    /// 每一行有顏色的像素的範圍，單位是螢幕像素。
    private static func ink(_ area: CGRect, except caret: CGRect, rows: Int) -> [CGRect] {
        guard let image = snapshot() else { return [] }
        let scale = Double(image.width) / canvas.bounds.width, height = canvas.bounds.height
        func pixels(_ rect: CGRect) -> CGRect { CGRect(x: rect.minX * scale, y: (height - rect.maxY) * scale, width: rect.width * scale, height: rect.height * scale) }
        let part = pixels(area).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height)), hole = pixels(caret).insetBy(dx: -2, dy: -2)
        guard let cropped = image.cropping(to: part) else { return [] }
        let picture = Picture(cropped), rowHeight = picture.height / rows
        return (0..<rows).compactMap { row in
            var found = CGRect.null
            for y in row * rowHeight..<(row + 1) * rowHeight {
                for x in 0..<picture.width where !hole.contains(CGPoint(x: part.minX + Double(x), y: part.minY + Double(y))) {
                    if (picture.color(x, y).min() ?? 255) < 128 { found = found.union(CGRect(x: x, y: y, width: 1, height: 1)) }
                }
            }
            return found.isNull ? nil : found
        }
    }

    // MARK: 輸入期間做別的事

    private static func testTextInterruptions(_ samples: URL, _ work: URL) async {
        await start(samples)
        app.perform(.setMarkupTool(.text))
        click(700, 500)
        let index = app.index
        for tool in MarkupToolChoice.allCases { key(tool.keyCode, tool == .select ? "v" : "z") }
        for (code, characters) in [(KeyShortcuts.Key.g, "g"), (KeyShortcuts.Key.space, " "), (KeyShortcuts.Key.one, "1")] { key(code, characters) }
        check("輸入期間：單鍵與工具按鍵都是打字", app.markupTool == .text && !app.isGridVisible && app.zoom == .fit && input?.string == "vzzzzzzzzg 1", textStatus)
        key(KeyShortcuts.Key.left, "\u{F702}")
        key(KeyShortcuts.Key.left, "\u{F702}")
        key(KeyShortcuts.Key.home, "\u{F729}")
        key(KeyShortcuts.Key.right, "\u{F703}")
        await DebugHarness.settle()
        check("輸入期間：方向鍵不換圖", app.index == index && input != nil && steps == 0, textStatus)

        // 縮放與捲動
        func isAligned() -> Bool { canvas.textEditor.map { near($0.frame.minX + 4, at(700, 500).x, 1) && near($0.frame.maxY - 4, at(700, 500).y, 1) } == true }
        let width = canvas.textEditor?.frame.width ?? 0, before = canvas.scale
        app.setZoom(.scale(1))
        let ratio = ((canvas.textEditor?.frame.width ?? 0) - 8) / (width - 8)
        check("縮放：輸入框跟著圖片，字的大小跟著倍率", isAligned() && near(ratio, canvas.scale / before, 0.02) && input != nil, "\(ratio) \(canvas.scale / before) \(textStatus)")
        canvas.setZoom(.scale(1.5), at: CGPoint(x: 100, y: 100))
        check("以別的點縮放：輸入框跟著圖片", isAligned())
        canvas.clipView.setBoundsOrigin(CGPoint(x: canvas.clipView.bounds.minX + 50, y: canvas.clipView.bounds.minY - 30))
        check("捲動：輸入框跟著圖片", isAligned() && window?.firstResponder === input)
        if let window {
            let frame = window.frame
            window.setFrame(frame.insetBy(dx: 40, dy: 30), display: true)
            canvas.layoutSubtreeIfNeeded()
            check("視窗改變大小：輸入框跟著圖片", isAligned() && input != nil)
            window.setFrame(frame, display: true)
        }
        app.setZoom(.fit)

        // 樣式
        let content = input?.string
        app.perform(.setMarkupColor(.purple))
        app.perform(.setMarkupSize(.large))
        let size = MarkupMetrics(canvas: edit.canvasSize).fontSize(.large), isEditing = input != nil
        let font = input?.textStorage?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        check("輸入期間改樣式：輸入框裡的字跟著變，不結束輸入", isEditing && font.map { near($0.pointSize, Double(size)) } == true
              && canvas.textEditor?.style == MarkupStyle(color: .purple, size: .large) && app.markupStyle == MarkupStyle(color: .purple, size: .large) && steps == 0, textStatus)
        app.perform(.setMarkupTool(.arrow))
        check("換工具：先結束輸入，用新的樣式", input == nil && app.markupTool == .arrow && markups.last?.style == MarkupStyle(color: .purple, size: .large) && self.content == content
              && steps == 1, textStatus)
        check("輸入期間改的樣式：成為之後的樣式", app.markupStyle == MarkupStyle(color: .purple, size: .large))

        // 每次點在沒有字的地方，否則會變成改現有的文字。
        var row = 0.0
        func interrupt(_ name: String, _ action: () -> Void, _ isDone: () -> Bool) {
            app.perform(.setMarkupTool(.text))
            let count = markups.count
            row += 1
            click(200, 1300 + row * 120)
            enter(name)
            action()
            check("輸入期間\(name)：先結束輸入再做", input == nil && markups.count == count + 1 && self.content == name && isDone(), textStatus)
        }
        interrupt("旋轉", { app.perform(.rotateRight) }) { edit.rotation == .right90 }
        interrupt("換比例", { app.perform(.setCropRatio(.square)) }) { edit.crop.width == edit.crop.height }
        app.perform(.setCropRatio(.free))
        interrupt("重設裁切", { app.perform(.resetCrop) }) { !edit.isCropped }
        interrupt("焦點換到別處", { window?.makeFirstResponder(nil); RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }) { true }
        app.toasts = []
        // 右鍵選單作用在圖片上
        interrupt("按右鍵", {
            if let event = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window?.windowNumber ?? 0,
                                              context: nil, eventNumber: 0, clickCount: 1, pressure: 0) { _ = canvas.menu(for: event) }
        }) { true }

        // 匯出與另存
        let photo = samples.appendingPathComponent("orientation/o1.jpg")
        let folder = makeFolder(work, "markup-text-export", [(photo, "e1.jpg")]), file = folder.appendingPathComponent("e1.jpg")
        app.setEditPanel(false)
        await open(file)
        app.setEditPanel(true)
        app.editSettings.format = .format(.png)
        func read(_ name: String) -> Picture? {
            CGImageSourceCreateWithURL(folder.appendingPathComponent(name) as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }.map(Picture.init)
        }
        app.perform(.export)
        await app.fileTask?.value
        app.perform(.setMarkupTool(.text))
        click(60, 60)
        enter("匯出")
        app.perform(.export)
        await app.fileTask?.value
        let area = markups.last?.frame ?? .null
        check("輸入期間匯出：檔案裡有剛打的字", input == nil && self.content == "匯出" && read("e1.png").flatMap { plain in read("e1-2.png")?.differs(from: plain, in: area) } == true, textStatus)
        click(60, 120)
        enter("另存")
        app.runSavePanel = { _, _, done in done(folder.appendingPathComponent("saved.png")) }
        app.perform(.saveAs)
        _ = await waitUntil { read("saved.png") != nil }
        await app.fileTask?.value
        app.runSavePanel = { _, _, done in done(nil) }
        let second = markups.last?.frame ?? .null
        check("輸入期間另存：檔案裡有剛打的字", input == nil && self.content == "另存" && read("e1.png").flatMap { plain in read("saved.png")?.differs(from: plain, in: second) } == true, textStatus)
        app.editSettings.format = .original

        // 檔案在外部更新
        func overwrite(_ source: URL) async -> Bool {
            let old = app.displayed?.image.image
            try? Data(contentsOf: source).write(to: file)
            return await waitUntil { app.displayed?.image.image !== old && app.displayed?.item == app.current }
        }
        click(60, 20)
        enter("更新")
        let count = markups.count
        check("檔案更新而尺寸相同：打的字留著，輸入框關掉", await overwrite(photo) && input == nil && markups.count == count + 1 && self.content == "更新", textStatus)
        click(150, 20)
        enter("不留")
        check("檔案更新而尺寸不同：輸入框關掉", await overwrite(samples.appendingPathComponent("basic/small_64x48.png")) && input == nil && app.markupInput == nil && markups.isEmpty, textStatus)
        app.perform(.setMarkupTool(.text))
        click(10, 10)
        enter("刪")
        try? FileManager.default.removeItem(at: file)
        check("檔案在外部刪除：輸入框關掉", await waitUntil { input == nil && app.markupInput == nil && app.current?.name != "e1.jpg" }, textStatus)
    }

    // MARK: 輸入法

    private static func testInputMethod(_ samples: URL) async {
        await start(samples)
        app.perform(.setMarkupTool(.text))
        click(700, 500)
        enter("前")
        func compose(_ text: String) {
            input?.setMarkedText(text, selectedRange: NSRange(location: text.utf16.count, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        let width = canvas.textEditor?.frame.width ?? 0
        compose("ㄅㄧㄠ")
        check("選字中：輸入框變寬，包含還沒選的字", input?.hasMarkedText() == true && input?.string == "前ㄅㄧㄠ" && (canvas.textEditor?.frame.width ?? 0) > width, textStatus)
        newline()
        check("選字中按 Return：不結束，也不換行", input?.string == "前ㄅㄧㄠ" && input?.hasMarkedText() == true, textStatus)
        escape()
        check("選字中按 Esc：不結束輸入", input != nil && app.markupInput != nil && input?.hasMarkedText() == true, textStatus)
        key(KeyShortcuts.Key.return, "\r", .command)
        check("選字中按 ⌘Return：不結束輸入", input != nil, textStatus)
        enter("標")
        check("選好字：換成選的字", input?.string == "前標" && input?.hasMarkedText() == false, textStatus)
        compose("ㄐㄧ")
        enter("記")
        escape()
        check("結束輸入：內容正確，算一步", content == "前標記" && steps == 1, textStatus)
        click(700, 1200)
        compose("ㄓㄨ")
        click(2000, 300)
        check("選字中在外面點一下：留下目前的字", input == nil && content == "ㄓㄨ" && steps == 2, textStatus)
    }

    // MARK: 復原

    private static func testTextUndo(_ samples: URL) async {
        await start(samples)
        var states: [EditState?] = [app.edit]
        func step() { states.append(app.edit) }
        write("一", 500, 500); step()
        app.perform(.setMarkupTool(.arrow))
        drag((1500, 500), (2000, 900)); step()
        app.perform(.setMarkupTool(.text))
        click(520, 530)
        enter("改")
        escape(); step()
        app.perform(.rotateRight); step()
        app.perform(.rotateLeft); step()
        click(520, 530)
        input?.selectAll(nil)
        enter(" ")
        escape(); step()
        write("二", 800, 1500); step()
        check("文字與其他步驟交錯：每一步都有改變", zip(states, states.dropFirst()).allSatisfy { $0 != $1 } && steps == states.count - 1, textStatus)
        for index in stride(from: states.count - 2, through: 0, by: -1) {
            await undo()
            check("文字與其他步驟交錯：⌘Z 回到第 \(index) 步", app.edit == states[index], textStatus)
        }
        for index in 1..<states.count {
            await redo()
            check("文字與其他步驟交錯：⇧⌘Z 到第 \(index) 步", app.edit == states[index], textStatus)
        }
        // 還原打的字時，樣式是現在的。
        click(300, 300)
        enter("abc")
        await nextEvent()
        input?.selectAll(nil)
        input?.cut(nil)
        await nextEvent()
        app.perform(.setMarkupColor(.green))
        app.perform(.undo)
        let color = (input?.textStorage?.length ?? 0) > 0 ? input?.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor : nil
        check("換顏色之後還原打的字：字是新的顏色", input?.string == "abc" && color?.cgColor == MarkupColor.green.cgColor(), "\(String(describing: color)) \(textStatus)")
        escape()
    }
}
#endif
