import Foundation

/// 讀不到資料夾的原因。
enum FolderAccessError: Error, Equatable {
    /// 資料夾不在了（例如外接磁碟沒接上），或那裡不是資料夾。
    case missing
    case permissionDenied
    /// 其他系統錯誤，值是 `errno`。
    case system(Int32)

    /// 執行 `body`，失敗時換成讀不到這個資料夾的原因。
    static func wrap<T>(_ folder: URL, _ body: () throws -> T) throws(FolderAccessError) -> T {
        do {
            return try body()
        } catch {
            // Foundation 的錯誤分得不夠細，直接再開一次看 `errno`。
            if let directory = opendir(folder.path) {
                closedir(directory)
                throw .system(EIO)
            }
            throw switch errno {
            case ENOENT, ENOTDIR: .missing
            case EACCES, EPERM: .permissionDenied
            default: .system(errno)
            }
        }
    }
}

/// 資料夾瀏覽裡的一個資料夾。
struct FolderEntry: Hashable, Sendable, Identifiable {
    let path: String
    /// 顯示用的名稱。磁碟的最上層是磁碟名稱，其他是資料夾名稱。
    let name: String

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
}

/// 資料夾分頁用的讀取。會讀磁碟，在背景執行。
enum FolderBrowser {
    /// 子資料夾，依名稱的自然排序。不列出隱藏的與套件；指向資料夾的符號連結會列入。
    /// 讀不到時丟出 `FolderAccessError`。
    @concurrent static func subfolders(of folder: URL) async throws -> [FolderEntry] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        let urls = try FolderAccessError.wrap(folder) {
            try FileManager.default.contentsOfDirectory(
                at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
        }
        let folderPath = FolderListing.path(of: folder)
        return urls.filter { url in
            guard var values = try? url.resourceValues(forKeys: keys) else { return false }
            if values.isSymbolicLink == true {
                guard let target = try? url.resolvingSymlinksInPath().resourceValues(forKeys: keys) else { return false }
                values = target
            }
            return values.isDirectory == true && values.isPackage != true
        }
        .map { FolderEntry(path: FolderListing.join(folderPath, $0.lastPathComponent), name: $0.lastPathComponent) }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 從這個資料夾一路往上到磁碟的最上層，第一個是它自己，最後一個是磁碟。
    /// 只看路徑，資料夾讀不到或不在了也能用，使用者才有辦法往上離開。
    @concurrent static func ancestors(of folder: URL) async -> [FolderEntry] {
        var chain: [FolderEntry] = []
        var path = FolderListing.path(of: folder)
        while true {
            let values = try? URL(fileURLWithPath: path, isDirectory: true)
                .resourceValues(forKeys: [.isVolumeKey, .volumeLocalizedNameKey])
            let isTop = path == "/" || values?.isVolume == true
            let name = (path as NSString).lastPathComponent
            chain.append(FolderEntry(path: path, name: isTop ? values?.volumeLocalizedName ?? name : name))
            if isTop { return chain }
            path = (path as NSString).deletingLastPathComponent
        }
    }
}
