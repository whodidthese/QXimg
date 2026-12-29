import AppKit
import SwiftUI

@main
struct QXimgApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppState.shared

    var body: some Scene {
        Window(Text(verbatim: "QXimg"), id: "main") {
            MainView()
                .environment(app)
        }
        .windowResizability(.contentMinSize)
        // 視窗的位置與大小由 WindowController 自己記，不用系統的視窗還原。
        .restorationBehavior(.disabled)
        .commands {
            AppCommands(app: app)
        }

        Settings {
            SettingsView()
                .environment(app)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        #if DEBUG
        DebugHarness.prepare()
        #endif
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        // 選單裡已經有自己的「全螢幕」，不要系統再加一個。只在這次執行有效，不寫進設定。
        UserDefaults.standard.register(defaults: ["NSFullScreenMenuItemEverywhere": false])
        KeyShortcuts.install()
        // 設定視窗還開著時，系統不會因為主視窗關了就結束 App。等這一輪事件處理完再結束。
        AppState.shared.windowController.onClose = { RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } } }
        #if DEBUG
        DebugHarness.runIfRequested()
        #endif
    }

    /// Finder 的「打開方式」、把檔案拖到 Dock 圖示上，都會走到這裡。
    func application(_ application: NSApplication, open urls: [URL]) {
        AppState.shared.open(urls: urls)
    }

    /// 主視窗關閉時結束，由 `WindowController.onClose` 處理。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// 有還沒輸出的標記時先問。進行中的檔案工作做完、歷史寫好才結束，不會留下複製到一半的檔案。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let app = AppState.shared
        app.confirmLeaving {
            Task {
                await app.fileTask?.value
                await app.history.flush()
                AppRestart.appWillQuit()
                app.replyToQuit(true)
            }
        } otherwise: {
            app.replyToQuit(false)
        }
        return .terminateLater
    }
}

/// 選單與快捷鍵。
///
/// 有快捷鍵的選單項目一律不依狀態停用、標題也不隨狀態改變：選單的啟用狀態不一定跟得上 `AppState`
/// （App 在背景時不會更新），停用中的項目會把快捷鍵吃掉而不執行。不能做的時候該怎麼辦，由各個動作自己判斷。
///
/// 不必按 ⌘ 的單鍵快捷鍵由 `KeyShortcuts` 處理。
struct AppCommands: Commands {
    let app: AppState

    var body: some Commands {
        CommandGroup(replacing: .newItem) { FileMenuItems(app: app) }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { app.perform(.undo) }
                .keyboardShortcut("z")
            Button("Redo") { app.perform(.redo) }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .pasteboard) { PasteboardMenuItems(app: app) }
        CommandGroup(replacing: .textEditing) {}
        // 系統在這兩組放了「隱藏工具列」等項目，其中 ⌥⌘T 和縮圖列相同。
        CommandGroup(replacing: .toolbar) { ViewMenuItems(app: app) }
        CommandGroup(replacing: .sidebar) {}
        CommandMenu("Image") { ImageMenuItems(app: app) }
        CommandMenu("Go") { GoMenuItems(app: app) }
        // 沒有說明書，系統預設的「QXimg 輔助說明」只會跳出找不到說明的訊息。
        CommandGroup(replacing: .help) {}
    }
}

private struct FileMenuItems: View {
    let app: AppState

    var body: some View {
        Button("Open…") { app.perform(.open) }
            .keyboardShortcut("o")
        Button("Open from Clipboard") { app.perform(.paste) }

        Divider()

        Button("Export") { app.perform(.export) }
            .keyboardShortcut("e")
        Button("Save As…") { app.perform(.saveAs) }
            .keyboardShortcut("s", modifiers: [.command, .shift])

        Divider()

        Button("Rename… (Return)") { app.perform(.rename) }
        Button("Move to Trash") { app.perform(.moveToTrash) }
            .keyboardShortcut(.delete)
        Button("Show in Finder") { app.perform(.revealInFinder) }
            .keyboardShortcut("r", modifiers: [.command, .shift])

        Divider()

        Button("Add to Workspace") { app.perform(.addToWorkspace) }
            .keyboardShortcut("d")
        Button("Move to Workspace") { app.perform(.moveToWorkspace) }
            .keyboardShortcut("d", modifiers: [.command, .shift])

        Divider()

        Button("Copy Image") { app.perform(.copyImage) }
        Button("Copy Path") { app.perform(.copyPath) }
            .keyboardShortcut("c", modifiers: [.command, .option])
    }
}

/// 正在編輯文字時作用在文字上，否則作用在圖片上（見 `AppCommand.textAction`）。
private struct PasteboardMenuItems: View {
    let app: AppState

    var body: some View {
        Button("Cut") { app.perform(.cut) }
            .keyboardShortcut("x")
        Button("Copy") { app.perform(.copyImage) }
            .keyboardShortcut("c")
        Button("Paste") { app.perform(.paste) }
            .keyboardShortcut("v")
        Button("Select All") { app.perform(.selectAll) }
            .keyboardShortcut("a")
    }
}

private struct ViewMenuItems: View {
    let app: AppState

    var body: some View {
        Button("Zoom to Fit") { app.perform(.fit) }
            .keyboardShortcut("9")
        Button("Actual Size") { app.perform(.actualSize) }
            .keyboardShortcut("0")
        Button("200% (2)") { app.perform(.doubleSize) }
        Button("Zoom In") { app.perform(.zoomIn) }
            .keyboardShortcut("+")
        Button("Zoom Out") { app.perform(.zoomOut) }
            .keyboardShortcut("-")

        Divider()

        Button("Edit Panel") { app.perform(.toggleEditPanel) }
            .keyboardShortcut("1")
        Button("Workspace") { app.perform(.showPanelTab(.workspace)) }
            .keyboardShortcut("2")
        Button("Folders") { app.perform(.showPanelTab(.folders)) }
            .keyboardShortcut("3")
        Button("History") { app.perform(.showPanelTab(.history)) }
            .keyboardShortcut("4")

        Divider()

        Button("Grid or Single Image (G)") { app.perform(.toggleGrid) }
        Toggle("Filmstrip", isOn: Binding(get: { app.isFilmstripEnabled }, set: { _ in app.perform(.toggleFilmstrip) }))
            .keyboardShortcut("t", modifiers: [.command, .option])
        Button("Image Info") { app.perform(.toggleInfo) }
            .keyboardShortcut("i")

        Divider()

        Button("Full Screen") { app.perform(.toggleFullScreen) }
            .keyboardShortcut("f", modifiers: [.command, .control])
    }
}

private struct ImageMenuItems: View {
    let app: AppState

    var body: some View {
        Button("Rotate Left") { app.perform(.rotateLeft) }
            .keyboardShortcut("l")
        Button("Rotate Right") { app.perform(.rotateRight) }
            .keyboardShortcut("r")

        Divider()

        MarkupMenu(app: app)
    }
}

/// 標記的工具。項目沒有選單的快捷鍵（單鍵由 `KeyShortcuts` 處理），所以可以依狀態停用。
///
/// 只讀面板的開關、工具與選取：讀 `edit` 或 `displayed` 的話，每次換圖、每次拖曳都要重建選單。
private struct MarkupMenu: View {
    let app: AppState

    var body: some View {
        Menu("Markup") {
            ForEach(MarkupToolChoice.allCases, id: \.self) { tool in
                Toggle(tool.titleWithKey, isOn: Binding(get: { app.markupTool == tool }, set: { _ in app.perform(.setMarkupTool(tool)) }))
            }

            Divider()

            Button("Delete Markup") { app.perform(.deleteMarkup) }
                .disabled(app.markupSelection == nil)
        }
        .disabled(!app.isEditPanelVisible)
    }
}

private struct GoMenuItems: View {
    let app: AppState

    var body: some View {
        Button("Next Image (→)") { app.perform(.next) }
        Button("Previous Image (←)") { app.perform(.previous) }
        Button("First Image (Home)") { app.perform(.first) }
        Button("Last Image (End)") { app.perform(.last) }

        Divider()

        Button("Play/Pause Animation (Space)") { app.perform(.togglePlayback) }
        Button("Next Frame (.)") { app.perform(.nextFrame) }
        Button("Previous Frame (,)") { app.perform(.previousFrame) }
    }
}
