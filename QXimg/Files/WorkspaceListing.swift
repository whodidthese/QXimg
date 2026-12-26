import Foundation

/// 工作空間裡的一張圖。
struct WorkspaceItem: Hashable, Sendable, Identifiable {
    let item: FileItem
    /// 加入這個資料夾的時間。磁碟沒有記錄時（exFAT）是檔案的建立時間。
    let addedDate: Date

    var id: String { item.path }
}

/// 工作空間的清單。會讀磁碟，在背景執行。
enum WorkspaceListing {
    /// 資料夾第一層的圖片，最近加入的在前。略過的規則和 `FolderListing` 相同，另外略過大小是 0 的檔案：
    /// exFAT 上加入的途中，最終的檔名會先以空檔出現一瞬間。讀不到時丟出 `FolderAccessError`。
    @concurrent static func items(in folder: URL, isImage: FolderListing.NameFilter) async throws -> [WorkspaceItem] {
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .creationDateKey]
        let scanned = try FolderAccessError.wrap(folder) {
            try FolderListing.scan(folder, extraKeys: keys, isImage: isImage)
        }
        return sorted(scanned.filter { $0.item.fileSize > 0 }.map { url, item in
            let values = try? url.resourceValues(forKeys: keys)
            return WorkspaceItem(item: item, addedDate: values?.addedToDirectoryDate ?? values?.creationDate ?? .distantPast)
        })
    }

    /// 加入時間新的在前；相同時依檔名的自然排序。
    static func sorted(_ items: [WorkspaceItem]) -> [WorkspaceItem] {
        items.sorted { a, b in
            guard a.addedDate == b.addedDate else { return a.addedDate > b.addedDate }
            return switch a.item.name.localizedStandardCompare(b.item.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: a.item.path < b.item.path
            }
        }
    }
}
