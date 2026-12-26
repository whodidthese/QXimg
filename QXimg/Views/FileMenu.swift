import AppKit

/// 畫布與縮圖列共用的右鍵選單，作用在目前這張圖。
@MainActor
enum FileMenu {
    static func make(_ app: AppState) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let groups: [[(String, String, AppCommand)]] = [
            [(String(localized: "Copy Image"), "doc.on.doc", .copyImage),
             (String(localized: "Copy Path"), "link", .copyPath),
             (String(localized: "Show in Finder"), "folder", .revealInFinder)],
            [(String(localized: "Rename…"), "pencil", .rename),
             (String(localized: "Move to Trash"), "trash", .moveToTrash)],
        ]
        for (index, group) in groups.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for (title, symbol, command) in group {
                let item = CommandItem(title: title, command: command, app: app)
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                menu.addItem(item)
            }
        }
        return menu
    }

    private final class CommandItem: NSMenuItem {
        private let command: AppCommand
        private let app: AppState

        init(title: String, command: AppCommand, app: AppState) {
            self.command = command
            self.app = app
            super.init(title: title, action: #selector(run), keyEquivalent: "")
            target = self
        }

        @available(*, unavailable) required init(coder: NSCoder) { fatalError() }

        @MainActor @objc private func run() {
            // 按右鍵不會讓視窗變成主要視窗。設定視窗還在前面的話，會動到檔案的指令就不執行。
            app.windowController.window?.makeKey()
            app.perform(command)
        }
    }
}
