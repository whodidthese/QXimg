import Foundation

/// 執行環境。除錯版可用 `--isolated <資料夾>` 啟動，設定與資料都寫到那個資料夾，不動到正式的使用紀錄。
enum AppEnvironment {
    static let arguments = CommandLine.arguments

    static func value(after flag: String) -> String? {
        values(after: flag).first
    }

    /// 可以重複的參數，依出現順序列出每一個值。
    static func values(after flag: String) -> [String] {
        arguments.indices
            .filter { arguments[$0] == flag && $0 + 1 < arguments.count }
            .map { arguments[$0 + 1] }
    }

    static let isolatedRoot: URL? = {
        #if DEBUG
        if let path = value(after: "--isolated") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        #endif
        return nil
    }()

    /// `defaults` 自己的設定檔的名稱。隔離時用路徑當名稱，設定檔就是 `<隔離資料夾>/defaults.plist`。
    static let defaultsDomain = isolatedRoot.map { $0.appendingPathComponent("defaults").path } ?? Bundle.main.bundleIdentifier ?? ""

    /// App 自己的設定一律讀寫這裡，不要直接用 `UserDefaults.standard` 或 `@AppStorage` 的預設儲存位置。
    @MainActor static let defaults: UserDefaults = {
        guard let isolatedRoot else { return .standard }
        try? FileManager.default.createDirectory(at: isolatedRoot, withIntermediateDirectories: true)
        guard let isolated = UserDefaults(suiteName: defaultsDomain) else {
            fatalError("無法建立隔離的設定：\(isolatedRoot.path)")
        }
        return isolated
    }()

    /// 存放設定以外的資料的資料夾。
    static let supportDirectory: URL = {
        let url: URL
        if let isolatedRoot {
            url = isolatedRoot.appendingPathComponent("support", isDirectory: true)
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            // 除錯版用自己的資料夾：不管怎麼啟動，都不會讀寫已安裝的 QXimg 的資料。
            #if DEBUG
            url = base.appendingPathComponent("QXimg Debug", isDirectory: true)
            #else
            url = base.appendingPathComponent("QXimg", isDirectory: true)
            #endif
        }
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
}

/// 版面尺寸。
enum Layout {
    /// 視窗內容區的最小尺寸（不含標題列）。
    static let minContentSize = CGSize(width: 480, height: 360)
    /// 側邊面板的寬度，包含和畫布之間的分隔線。
    static let panelWidth = 300.0
    /// 編輯面板的寬度，包含和畫布之間的分隔線。
    static let editPanelWidth = 280.0
    /// 兩個面板都開著時，畫布最少留多寬。比平常的最小寬度小，常見的最窄螢幕（1024 點）才放得下。
    static let minCanvasWidthWithBothPanels = 320.0

    /// 視窗內容區的最小寬度，包含開著的面板。
    static func minContentWidth(side: Bool, edit: Bool) -> Double {
        if side, edit { return minCanvasWidthWithBothPanels + panelWidth + editPanelWidth }
        return minContentSize.width + (side ? panelWidth : 0) + (edit ? editPanelWidth : 0)
    }

    /// 第一次啟動時，視窗佔螢幕可用範圍的比例。
    static let initialScreenFraction: CGFloat = 0.7
}

extension URL {
    var isDirectoryOnDisk: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
