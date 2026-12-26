import Foundation
import Observation

/// 工作空間與資料夾分頁要記住的設定，存在 `UserDefaults`。只存路徑，不檢查資料夾還在不在。
@MainActor
@Observable
final class WorkspaceSettings {
    static let recentLimit = 8

    private enum Key {
        static let workspace = "workspace.current"
        static let recentWorkspaces = "workspace.recents"
        static let advancesAfterAdding = "workspace.advancesAfterAdding"
        static let recentFolders = "folders.recents"
    }

    /// 目前的工作空間。沒有選時是 `nil`。
    private(set) var workspace: URL?
    /// 之前用過的工作空間，最新的在前，不包含目前這一個。
    private(set) var recentWorkspaces: [URL]
    /// 最近開過的資料夾，最新的在前，包含目前這一個。
    private(set) var recentFolders: [URL]
    /// 加入後跳到下一張。
    var advancesAfterAdding: Bool {
        didSet { defaults.set(advancesAfterAdding, forKey: Key.advancesAfterAdding) }
    }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        let current = defaults.string(forKey: Key.workspace).map(Self.folder)
        workspace = current
        recentWorkspaces = Self.trimmed((defaults.stringArray(forKey: Key.recentWorkspaces) ?? []).map(Self.folder), without: current)
        recentFolders = Self.trimmed((defaults.stringArray(forKey: Key.recentFolders) ?? []).map(Self.folder))
        advancesAfterAdding = defaults.bool(forKey: Key.advancesAfterAdding)
    }

    /// 換成另一個工作空間，`nil` 是關閉。原本的那一個移到最近用過的最前面。
    func setWorkspace(_ url: URL?) {
        let new = url.map { Self.folder(FolderListing.path(of: $0)) }
        guard new != workspace else { return }
        recentWorkspaces = Self.trimmed((workspace.map { [$0] } ?? []) + recentWorkspaces, without: new)
        workspace = new
        // 傳入 nil 等於移除。
        defaults.set(new?.path, forKey: Key.workspace)
        defaults.set(recentWorkspaces.map(\.path), forKey: Key.recentWorkspaces)
    }

    /// 記錄開過的資料夾。已經有的移到最前面。
    func noteFolder(_ url: URL) {
        let folder = Self.folder(FolderListing.path(of: url))
        guard recentFolders.first != folder else { return }
        recentFolders = Self.trimmed([folder] + recentFolders)
        defaults.set(recentFolders.map(\.path), forKey: Key.recentFolders)
    }

    private static func folder(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

    /// 去掉重複與 `excluded`，留下最前面的幾個。用路徑字串比對，組合字與分解字才會算相同。
    private static func trimmed(_ urls: [URL], without excluded: URL? = nil) -> [URL] {
        var seen: Set<String> = excluded.map { [$0.path] } ?? []
        return Array(urls.filter { seen.insert($0.path).inserted }.prefix(recentLimit))
    }
}
