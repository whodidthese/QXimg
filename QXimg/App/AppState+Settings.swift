import AppKit

extension AppCommand {
    /// 會新增、搬移、改名或丟棄檔案（還原與重做也算），或換掉目前的清單（貼上）。
    /// 旋轉、換比例與重設只改畫面上的編輯狀態，不算。
    var changesFiles: Bool {
        switch self {
        case .moveToTrash, .rename, .addToWorkspace, .moveToWorkspace, .export, .saveAs, .undo, .redo, .cut, .paste: true
        default: false
        }
    }
}

extension AppState {
    /// 設定視窗在最前面。這時會動到檔案的指令不執行：使用者看的不是圖片。
    var isSettingsFront: Bool { settingsWindow.map { keyWindow() === $0 } ?? false }

    /// 全螢幕的背景固定是黑色，工具列、面板、縮圖列與網格都用深色外觀；離開後回到平常的外觀。
    ///
    /// 要設定整個 App：只設定主視窗的話 SwiftUI 會改回去；用 `preferredColorScheme`，離開後裡面的 AppKit 檢視會停在深色。
    func applyAppearance() { NSApp.appearance = isFullScreen ? NSAppearance(named: .darkAqua) : baseAppearance }

    /// 換語言之後重新啟動，並回到畫面上這張圖。進行中的檔案工作與歷史由一般的結束流程等。
    func restart() {
        guard let sheet = windowController.window?.attachedSheet else { return relaunch(displayed?.item.path) }
        // 主視窗上有對話框時系統不讓 App 結束，先取消它。
        renameDraft = nil
        (sheet as? NSSavePanel)?.cancel(nil)
        Task {
            while windowController.window?.attachedSheet != nil { try? await Task.sleep(for: .milliseconds(20)) }
            // 不能在主佇列的工作裡直接結束 App。
            RunLoop.main.perform { MainActor.assumeIsolated { self.relaunch(self.displayed?.item.path) } }
        }
    }
}

/// 結束 App 再重新打開。
@MainActor
enum AppRestart {
    /// 要在結束後重新打開。`AppDelegate` 在確定可以結束時才啟動等待的程序。
    private static var pending: Process?

    static func quit(reopening image: String?) {
        pending = RelaunchHelper.make(app: Bundle.main.bundlePath, image: image, waitingFor: ProcessInfo.processInfo.processIdentifier)
        NSApp.terminate(nil)
        // 走到這裡表示結束被擋下來了。
        pending = nil
    }

    static func appWillQuit() {
        do { try pending?.run() } catch { NSApp.presentError(error) }
    }
}
