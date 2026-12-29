import AppKit

/// 主視窗的單鍵快捷鍵（不必按 ⌘ 的那些）。
///
/// 不做成選單的快捷鍵，而是在按鍵送出前自己判斷，原因有三個：
/// - 只在主視窗作用。對話框、彈出視窗裡打字不受影響。
/// - 以按鍵的位置（keyCode）判斷，切到注音等中文輸入法時一樣有效。
/// - 不受選單項目啟用狀態的影響。
@MainActor
enum KeyShortcuts {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated { handle(event) }
            return handled ? nil : event
        }
    }

    /// 處理一個按鍵事件。回傳 true 表示已經處理，不要再往下送。
    static func handle(_ event: NSEvent) -> Bool {
        let app = AppState.shared
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // 選單上的放大是 ⌘+，在大多數鍵盤上要多按 Shift；直接按 ⌘= 也要能用。
        if modifiers == .command, event.keyCode == Key.equal, isMainWindow(event) || isSettingsWindow(event) {
            app.perform(.zoomIn)
            return true
        }
        guard accepts(event) else { return false }
        if app.isGridVisible { return handleInGrid(event, extends: modifiers.contains(.shift)) }
        // 按著 Shift 畫到一半也可以取消。
        if event.keyCode == Key.escape, app.isDraggingEdit {
            app.cancelEditDrag()
            return true
        }
        let shift = modifiers.contains(.shift)
        let command: AppCommand
        switch event.keyCode {
        case Key.equal, Key.keypadPlus: command = .zoomIn
        case _ where shift: return false
        case Key.left: command = .previous
        case Key.right: command = .next
        case Key.home: command = .first
        case Key.end: command = .last
        case Key.zero, Key.keypad0: command = .fit
        case Key.one, Key.keypad1: command = .actualSize
        case Key.two, Key.keypad2: command = .doubleSize
        case Key.minus, Key.keypadMinus: command = .zoomOut
        case Key.space: command = .togglePlayback
        case Key.comma: command = .previousFrame
        case Key.period: command = .nextFrame
        case Key.return, Key.keypadEnter: command = .rename
        case Key.g: command = .toggleGrid
        // 一次一步：按住不放不會一路做到離開全螢幕。
        case Key.escape: return event.isARepeat && app.isEditPanelVisible || app.escapeMarkup()
        // 沒有選取時不攔下來。
        case Key.delete where app.markupSelection != nil, Key.forwardDelete where app.markupSelection != nil: command = .deleteMarkup
        default:
            guard app.isEditPanelVisible, let tool = MarkupToolChoice.pressed(event.keyCode) else { return false }
            if !event.isARepeat { app.perform(.setMarkupTool(tool)) }
            return true
        }
        // 按住不放時，只有切換、縮放與換格要重複。
        if event.isARepeat, [.togglePlayback, .rename, .toggleGrid, .deleteMarkup].contains(command) { return true }
        app.perform(command)
        return true
    }

    /// 網格裡的單鍵：方向鍵移動選取（⇧ 擴充），`G`、Return、Space 回到單張，Esc 取消選取。
    private static func handleInGrid(_ event: NSEvent, extends: Bool) -> Bool {
        let app = AppState.shared
        let direction: GridDirection? = switch event.keyCode {
        case Key.left: .left
        case Key.right: .right
        case Key.up: .up
        case Key.down: .down
        case Key.home: .first
        case Key.end: .last
        default: nil
        }
        if let direction {
            app.perform(.moveSelection(direction, extends: extends))
            return true
        }
        switch event.keyCode {
        case Key.equal, Key.keypadPlus: app.perform(.zoomIn)
        case _ where extends: return false
        case Key.minus, Key.keypadMinus: app.perform(.zoomOut)
        case Key.g, Key.return, Key.keypadEnter, Key.space:
            if !event.isARepeat { app.perform(.toggleGrid) }
        // 沒有選取時不攔下來，全螢幕時才能用 Esc 離開。
        case Key.escape where !app.gridSelection.isEmpty: app.perform(.clearSelection)
        // 單張專用的按鍵在網格裡沒有作用，也不發出聲音。
        case Key.zero, Key.keypad0, Key.one, Key.keypad1, Key.two, Key.keypad2, Key.comma, Key.period: break
        default: return false
        }
        return true
    }

    private static func isMainWindow(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.window != nil && event.window === AppState.shared.windowController.window
    }

    private static func isSettingsWindow(_ event: NSEvent) -> Bool {
        event.type == .keyDown && event.window != nil && event.window === AppState.shared.settingsWindow
    }

    /// 這個按鍵可不可以當成單鍵快捷鍵：主視窗、沒有對話框、沒有在打字、沒有按 ⌘⌥⌃。
    static func accepts(_ event: NSEvent) -> Bool {
        guard isMainWindow(event), let window = event.window,
              window.attachedSheet == nil,
              !(window.firstResponder is NSText)
        else { return false }
        return event.modifierFlags.isDisjoint(with: [.command, .option, .control])
    }

    /// 按鍵位置的代碼（美式鍵盤的排列）。
    enum Key {
        static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
        static let g: UInt16 = 5, escape: UInt16 = 53
        static let delete: UInt16 = 51, forwardDelete: UInt16 = 117
        static let home: UInt16 = 115, end: UInt16 = 119
        static let zero: UInt16 = 29, one: UInt16 = 18, two: UInt16 = 19
        static let equal: UInt16 = 24, minus: UInt16 = 27
        static let comma: UInt16 = 43, period: UInt16 = 47
        static let space: UInt16 = 49, `return`: UInt16 = 36
        static let keypad0: UInt16 = 82, keypad1: UInt16 = 83, keypad2: UInt16 = 84
        static let keypadPlus: UInt16 = 69, keypadMinus: UInt16 = 78, keypadEnter: UInt16 = 76
    }
}
