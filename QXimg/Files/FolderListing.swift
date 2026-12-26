import Foundation

/// 清單裡的一個檔案。大小與修改時間在列資料夾時一次取得，之後不必再讀。
///
/// 用路徑字串比對而不是 `URL`：同一個檔名的組合字與分解字，`String` 視為相同，`URL` 視為不同。
struct FileItem: Hashable, Sendable, Identifiable {
    let path: String
    let fileSize: Int
    let modificationDate: Date

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var url: URL { URL(fileURLWithPath: path, isDirectory: false) }
}

/// 列出資料夾裡的圖片。會讀磁碟，在背景執行。
enum FolderListing {
    /// 用檔名判斷是不是圖片。檔案層不認得圖片格式，由呼叫端傳入 `ImageFormat.canOpen`。
    typealias NameFilter = @Sendable (_ name: String) -> Bool

    /// 資料夾裡的所有圖片，已排序。略過隱藏檔、資料夾與套件，不進子資料夾。
    ///
    /// - Parameter pinned: 即使會被略過也要列出的檔名：使用者直接打開的隱藏檔。
    @concurrent static func images(in folder: URL, pinned: String? = nil,
                                   isImage: NameFilter) async throws -> [FileItem] {
        try list(folder, pinned: pinned, isImage: isImage)
    }

    static func list(_ folder: URL, pinned: String?, isImage: NameFilter) throws -> [FileItem] {
        var items = try scan(folder, isImage: isImage).map(\.item)
        if let pinned, !items.contains(where: { $0.name == pinned }),
           let item = item(at: URL(fileURLWithPath: join(path(of: folder), pinned))) {
            items.append(item)
        }
        return sorted(items)
    }

    /// 還沒排序的清單。`url` 是系統回傳的，已經帶著 `extraKeys` 要的屬性，再讀不會碰磁碟；路徑以 `item.path` 為準。
    static func scan(_ folder: URL, extraKeys: Set<URLResourceKey> = [],
                     isImage: NameFilter) throws -> [(url: URL, item: FileItem)] {
        let folderPath = path(of: folder)
        // 資料夾是符號連結時，系統不會跟過去，要先換成實際的位置。
        let urls = try FileManager.default.contentsOfDirectory(
            at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: Array(keys.union(extraKeys)),
            options: [.skipsHiddenFiles])
        // 同一種副檔名只問一次，查型別比列檔案還慢。
        var known: [String: Bool] = [:]
        var items: [(url: URL, item: FileItem)] = []
        for url in urls {
            let name = url.lastPathComponent
            let fileExtension = (name as NSString).pathExtension
            let accepted = known[fileExtension] ?? isImage(name)
            known[fileExtension] = accepted
            // 系統回傳的路徑可能換過寫法（/var 變成 /private/var），一律用傳入的資料夾路徑組回來。
            if accepted, let item = item(at: url, path: join(folderPath, name)) { items.append((url, item)) }
        }
        return items
    }

    /// 檔名的自然排序（同 Finder）。名稱相同時（來自不同資料夾）依路徑，順序才固定。
    static func sorted(_ items: [FileItem]) -> [FileItem] {
        items.map { (name: $0.name, item: $0) }.sorted { a, b in
            switch a.name.localizedStandardCompare(b.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: a.item.path < b.item.path
            }
        }.map(\.item)
    }

    /// 把一個檔案放進已排序的清單時，該放在哪裡。順序和 `sorted` 相同；1 萬個檔案重新排序要幾百毫秒，插入不用。
    static func insertionIndex(of item: FileItem, in items: [FileItem]) -> Int {
        var range = items.indices
        while !range.isEmpty {
            let middle = (range.lowerBound + range.upperBound) / 2
            if sorted([item, items[middle]])[0] == item { range = range.lowerBound..<middle } else { range = (middle + 1)..<range.upperBound }
        }
        return range.lowerBound
    }

    /// 把好幾個檔案放進已排序的清單，在背景重新排序。
    @concurrent static func merged(_ items: [FileItem], adding new: [FileItem]) async -> [FileItem] {
        sorted(items + new)
    }

    /// 讀好幾個檔案的屬性，不在的略過。
    @concurrent static func items(at paths: [String]) async -> [String: FileItem] {
        var found: [String: FileItem] = [:]
        for path in paths where !Task.isCancelled {
            found[path] = item(at: URL(fileURLWithPath: path, isDirectory: false), path: path)
        }
        return found
    }

    /// 讀一個檔案的屬性。不存在或不是一般檔案時回傳 `nil`；符號連結看它指向的檔案。
    static func item(at url: URL, path itemPath: String? = nil) -> FileItem? {
        guard var values = try? url.resourceValues(forKeys: keys) else { return nil }
        if values.isSymbolicLink == true {
            guard let target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: keys) else { return nil }
            values = target
        }
        guard values.isRegularFile == true else { return nil }
        return FileItem(path: itemPath ?? path(of: url), fileSize: values.fileSize ?? 0,
                        modificationDate: values.contentModificationDate ?? .distantPast)
    }

    static func path(of url: URL) -> String { url.standardizedFileURL.path }

    static func join(_ folder: String, _ name: String) -> String {
        folder.hasSuffix("/") ? folder + name : folder + "/" + name
    }

    private static let keys: Set<URLResourceKey> = [
        .fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey,
    ]
}
