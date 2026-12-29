import AppKit

/// 使用者可以下的每一個指令。選單、工具列、單鍵快捷鍵與右鍵選單都經過 `AppState.perform(_:)`。
enum AppCommand: Equatable {
    case open, paste
    case previous, next, first, last
    case fit, actualSize, doubleSize, zoomIn, zoomOut
    case togglePlayback, previousFrame, nextFrame
    case toggleInfo, toggleFilmstrip, toggleFullScreen
    case rename, moveToTrash, revealInFinder, copyImage, copyPath
    case undo, redo, cut, selectAll
    case addToWorkspace, moveToWorkspace
    case togglePanel, showPanelTab(PanelTab)
    case toggleGrid, moveSelection(GridDirection, extends: Bool), clearSelection
    case toggleEditPanel, rotateLeft, rotateRight, setCropRatio(CropRatio), resetCrop
    case setMarkupTool(MarkupToolChoice), deleteMarkup, setMarkupColor(MarkupColor), setMarkupSize(MarkupSize)
    case export, saveAs

    /// 正在編輯文字時，這個指令要交給文字欄位的動作。復原與重做用欄位自己的 `undoManager`，見 `perform(_:)`。
    @MainActor var textAction: Selector? {
        switch self {
        case .cut: #selector(NSText.cut(_:))
        case .copyImage: #selector(NSText.copy(_:))
        case .paste: #selector(NSText.paste(_:))
        case .selectAll: #selector(NSText.selectAll(_:))
        case .moveToTrash: #selector(NSResponder.deleteToBeginningOfLine(_:))
        default: nil
        }
    }
}

extension AppState {
    func perform(_ command: AppCommand) {
        if let editor = activeTextEditor {
            switch command {
            // 標記的輸入框要把還原的字換成現在的樣式。
            case .undo: return (editor as? MarkupTextView)?.undoTyping() ?? editor.undoManager?.undo() ?? ()
            case .redo: return (editor as? MarkupTextView)?.redoTyping() ?? editor.undoManager?.redo() ?? ()
            default: break
            }
            if let action = command.textAction {
                NSApp.sendAction(action, to: editor, from: nil)
                return
            }
        }
        if isSettingsFront, command.changesFiles { return }
        // 有對話框時，底下的圖片不受快捷鍵影響。
        guard windowController.window?.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        if isGridVisible, performInGrid(command) { return }
        switch command {
        case .open: showOpenPanel()
        case .paste: openFromClipboard()
        case .previous: step(-1)
        case .next: step(1)
        case .first: show(at: 0)
        case .last: show(at: items.count - 1)
        case .fit: setZoom(.fit)
        case .actualSize: setZoom(.scale(1))
        case .doubleSize: setZoom(.scale(2))
        case .zoomIn: stepZoom(up: true)
        case .zoomOut: stepZoom(up: false)
        case .togglePlayback: animation?.toggle()
        case .previousFrame: animation?.step(-1)
        case .nextFrame: animation?.step(1)
        case .toggleInfo: setInfoVisible(!isInfoVisible)
        case .toggleFilmstrip: setFilmstripEnabled(!isFilmstripEnabled)
        case .toggleFullScreen: windowController.window?.toggleFullScreen(nil)
        case .rename: beginRename()
        case .moveToTrash: moveToTrash()
        case .revealInFinder: revealCurrentInFinder()
        // 編輯後的圖片要重新編碼，按住不放不重複做。
        case .copyImage: if !isKeyRepeat || !copiesEdited { copyImage() }
        case .copyPath: copyPath()
        case .undo: undoChange()
        case .redo: redoChange()
        case .addToWorkspace: sendToWorkspace(.copy)
        case .moveToWorkspace: sendToWorkspace(.move)
        case .togglePanel: setPanel(isPanelVisible ? nil : panelTab)
        case .showPanelTab(let tab): setPanel(isPanelVisible && panelTab == tab ? nil : tab)
        case .toggleGrid: enterGrid()
        case .toggleEditPanel: setEditPanel(!isEditPanelVisible)
        case .rotateLeft: rotate(-1)
        case .rotateRight: rotate(1)
        case .setCropRatio(let ratio): setCropRatio(ratio)
        case .resetCrop: resetCrop()
        case .setMarkupTool(let tool): setMarkupTool(tool)
        case .deleteMarkup: deleteMarkup()
        case .setMarkupColor(let color): setMarkupColor(color)
        case .setMarkupSize(let size): setMarkupSize(size)
        // 按住不放不會一直產生新檔。
        case .export: if !isKeyRepeat { exportCurrent() }
        case .saveAs: if !isKeyRepeat { saveCurrentAs() }
        case .cut, .selectAll, .moveSelection, .clearSelection: break
        }
    }

    private var isKeyRepeat: Bool {
        guard let event = NSApp.currentEvent, event.type == .keyDown else { return false }
        return event.isARepeat
    }

    /// 正在輸入或選取文字的欄位：改名輸入框、資訊視窗裡的路徑、打開對話框的搜尋欄。
    private var activeTextEditor: NSText? {
        let main = windowController.window
        return (keyWindow() ?? main?.attachedSheet ?? main)?.firstResponder as? NSText
    }
}
