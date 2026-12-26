import Foundation

/// 清單從哪裡來。來自資料夾的清單要監看那個資料夾。
enum ListSource: Equatable, Sendable {
    /// `pinned` 是使用者直接打開的隱藏檔檔名，重新列資料夾時要再傳給 `FolderListing.images`。
    case folder(URL, pinned: String?)
    /// 從工作空間分頁打開的清單，順序是最近加入的在前，不是檔名。
    case workspace(URL)
    /// 使用者指定的檔案，或好幾個項目合併的結果。
    case files

    /// 要監看的資料夾。
    var folder: URL? {
        switch self {
        case .folder(let folder, _), .workspace(let folder): folder
        case .files: nil
        }
    }
}

struct OpenedList: Equatable, Sendable {
    /// 已排序。
    let items: [FileItem]
    /// 要顯示的位置。清單是空的時候是 `nil`。
    let index: Int?
    let source: ListSource
}

/// 把一次收到的一組路徑變成清單，規則在產品規格的「開啟」。
///
/// 分兩步，第一張圖才不用等資料夾列完：
///
///     let request = await OpenRequest.prepare(urls, isImage: ImageFormat.canOpen)
///     if let first = request.immediate { 立刻顯示 first }
///     let result = await request.resolve()   // 列資料夾
struct OpenRequest: Sendable {
    struct Result: Equatable, Sendable {
        /// `nil` 表示沒有東西可以開，目前的清單維持不變。
        let list: OpenedList?
        /// 要顯示「無法開啟：檔名」的項目，依收到的順序。
        let rejected: [URL]
    }

    /// 只開一個圖片檔時，不必等清單就能顯示的那一張。
    let immediate: FileItem?

    /// 這次要求裡的圖片與資料夾，依收到的順序。
    let files: [FileItem]
    let folders: [URL]
    private let rejected: [URL]
    private let isImage: FolderListing.NameFilter

    /// 判斷每個項目是圖片、資料夾，或不能開。只讀這幾個項目的屬性，不列資料夾。
    ///
    /// 不能開的項目先排除，其餘再依數量套用規則：一張圖加一個文字檔等於只開那張圖。
    @concurrent static func prepare(_ urls: [URL], isImage: @escaping FolderListing.NameFilter) async -> OpenRequest {
        var files: [FileItem] = [], folders: [URL] = [], rejected: [URL] = []
        var seen: Set<String> = []
        for url in urls {
            guard url.isFileURL else {
                rejected.append(url)
                continue
            }
            let path = FolderListing.path(of: url)
            guard seen.insert(path).inserted else { continue }
            let kind = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
            if kind?.isDirectory == true, kind?.isPackage != true {
                folders.append(URL(fileURLWithPath: path, isDirectory: true))
            } else if isImage(url.lastPathComponent), let item = FolderListing.item(at: url) {
                files.append(item)
            } else {
                rejected.append(url)
            }
        }
        return OpenRequest(files: files, folders: folders, rejected: rejected, isImage: isImage)
    }

    private init(files: [FileItem], folders: [URL], rejected: [URL], isImage: @escaping FolderListing.NameFilter) {
        immediate = files.count == 1 && folders.isEmpty ? files[0] : nil
        self.files = files
        self.folders = folders
        self.rejected = rejected
        self.isImage = isImage
    }

    /// 列出需要的資料夾，得到完整的清單。讀不到的資料夾算在 `rejected`。
    @concurrent func resolve() async -> Result {
        if let immediate { return Result(list: siblings(of: immediate), rejected: rejected) }

        var rejected = rejected
        var items = files
        var listed = 0
        for folder in folders {
            do {
                items += try FolderListing.list(folder, pinned: nil, isImage: isImage)
                listed += 1
            } catch {
                rejected.append(folder)
            }
        }
        guard !files.isEmpty || listed > 0 else { return Result(list: nil, rejected: rejected) }

        var seen: Set<String> = []
        items = FolderListing.sorted(items.filter { seen.insert($0.path).inserted })
        let source: ListSource = files.isEmpty && folders.count == 1 ? .folder(folders[0], pinned: nil) : .files
        return Result(list: OpenedList(items: items, index: items.isEmpty ? nil : 0, source: source), rejected: rejected)
    }

    private func siblings(of file: FileItem) -> OpenedList {
        let folder = file.url.deletingLastPathComponent()
        // 會被略過的檔案（隱藏檔）是使用者指定要看的，要留在清單裡。
        guard var items = try? FolderListing.list(folder, pinned: nil, isImage: isImage) else {
            return OpenedList(items: [file], index: 0, source: .files)
        }
        // 不分大小寫的磁碟上，指定的路徑可能和磁碟上的大小寫不同。
        if let index = items.firstIndex(where: { $0.path == file.path })
            ?? items.firstIndex(where: { $0.path.caseInsensitiveCompare(file.path) == .orderedSame }) {
            return OpenedList(items: items, index: index, source: .folder(folder, pinned: nil))
        }
        items = FolderListing.sorted(items + [file])
        return OpenedList(items: items, index: items.firstIndex(of: file), source: .folder(folder, pinned: file.name))
    }
}
