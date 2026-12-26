import Foundation

enum FileNameProblem: Error, Equatable {
    /// 空白，或只有空白字元。
    case empty
    /// 含有檔名不能用的 `/` 或 `:`。
    case invalidCharacter(Character)
    /// 以 `.` 開頭。這種檔案在 Finder 與這個 App 的清單裡都是隱藏的，改完會像是不見了。
    case leadingDot
    /// 和原來的名稱相同，不需要改。
    case unchanged
}

enum FileOperationError: Error, Equatable {
    /// 目的地已經有同名的項目，兩邊都沒有動。
    case destinationExists
    /// 要處理的檔案不在了。
    case sourceMissing
    /// 目的地的資料夾不在了。
    case destinationFolderMissing
    case permissionDenied
    case nameTooLong
    /// 磁碟空間不足（包含超過配額）。
    case diskFull
    /// 處理到一半，來源的內容被別的程式改了。
    case sourceChanged
    /// 其他系統錯誤，值是 `errno`。
    case system(Int32)
}

/// 已完成的改名。復原時呼叫 `FileOperations.undo`。
struct RenamedFile: Equatable, Sendable {
    let original: URL
    let renamed: URL
}

/// 已丟進垃圾桶的檔案。復原時呼叫 `FileOperations.restore`。
struct TrashedFile: Equatable, Sendable {
    let original: URL
    /// 在垃圾桶裡的位置。垃圾桶裡已有同名檔時，系統會換一個名稱。
    let trashed: URL
}

/// 改名與丟垃圾桶。任何情況都不會蓋掉既有的檔案。會讀寫磁碟，在背景執行；復原的註冊由呼叫端負責。
enum FileOperations {
    /// 檢查使用者輸入的完整檔名（含副檔名）。不讀磁碟，可以在輸入時逐字檢查。
    static func problem(withName name: String, renaming url: URL) -> FileNameProblem? {
        if name.allSatisfy(\.isWhitespace) { return .empty }
        if let character = name.first(where: { $0 == "/" || $0 == ":" }) { return .invalidCharacter(character) }
        if name.hasPrefix(".") { return .leadingDot }
        return name == url.lastPathComponent ? .unchanged : nil
    }

    /// 在同一個資料夾裡改名。名稱不合規則時丟出 `FileNameProblem`，其他失敗丟出 `FileOperationError`。
    @concurrent static func rename(_ url: URL, to name: String) async throws -> RenamedFile {
        if let problem = problem(withName: name, renaming: url) { throw problem }
        let destination = url.deletingLastPathComponent().appendingPathComponent(name, isDirectory: false)
        try move(url, to: destination)
        return RenamedFile(original: url, renamed: destination)
    }

    /// 改回原來的名稱。原來的名稱已被佔用時丟出 `.destinationExists`，兩邊都不動。
    @concurrent static func undo(_ file: RenamedFile) async throws {
        try move(file.renamed, to: file.original)
    }

    @concurrent static func trash(_ url: URL) async throws -> TrashedFile {
        try moveToTrash(url)
    }

    /// `trash` 的同步版本，給已經在背景執行的檔案層用。
    static func moveToTrash(_ url: URL) throws -> TrashedFile {
        do {
            var trashed: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &trashed)
            guard let trashed else { throw FileOperationError.system(EIO) }
            return TrashedFile(original: url, trashed: trashed as URL)
        } catch let error as CocoaError {
            throw switch error.code {
            case .fileNoSuchFile, .fileReadNoSuchFile: FileOperationError.sourceMissing
            case .fileWriteNoPermission, .fileReadNoPermission: FileOperationError.permissionDenied
            // 這個磁碟沒有垃圾桶（部分網路磁碟）。
            case .featureUnsupported: FileOperationError.system(ENOTSUP)
            default: FileOperationError.system((error.underlying as? POSIXError)?.code.rawValue ?? EIO)
            }
        }
    }

    /// 這些路徑裡，哪些已經不在了。確定不在的才算；沒有權限查看的不算。連結看它指向的項目。
    @concurrent static func missing(among paths: [String]) async -> Set<String> {
        var missing: Set<String> = []
        for path in paths where !Task.isCancelled {
            var info = stat()
            if stat(path, &info) != 0, errno == ENOENT || errno == ENOTDIR { missing.insert(path) }
        }
        return missing
    }

    /// 從垃圾桶放回原位。原位置已有檔案時丟出 `.destinationExists`，檔案留在垃圾桶。
    @concurrent static func restore(_ file: TrashedFile) async throws {
        try move(file.trashed, to: file.original)
    }

    // MARK: 不覆寫的搬移

    /// 搬到同一個磁碟的另一個位置，目的地存在就失敗。由系統一次完成檢查與搬移，中間不會被別人搶先。
    static func move(_ source: URL, to destination: URL) throws {
        let from = source.path, to = destination.path
        if renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return }
        switch errno {
        case ENOTSUP, EINVAL: try moveWithPlaceholder(from, to)
        case let code: throw error(code, from, to)
        }
    }

    /// 給不支援 `RENAME_EXCL` 的磁碟（exFAT、部分網路磁碟）用：先用「已存在就失敗」的方式建立空檔佔住名稱，
    /// 再搬過去蓋掉自己剛建立的空檔。
    static func moveWithPlaceholder(_ from: String, _ to: String) throws {
        // 先確認來源在，才不會為了注定失敗的搬移建立檔案。
        var info = stat()
        guard lstat(from, &info) == 0 else { throw error(errno, from, to) }
        let placeholder = open(to, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        if placeholder >= 0 {
            close(placeholder)
        } else if errno != EEXIST || !isSameEntry(from, to) {
            // 只差大小寫的改名，目的地「已存在」的就是自己，可以直接改。
            throw error(errno, from, to)
        }
        guard Darwin.rename(from, to) == 0 else {
            let code = errno
            if placeholder >= 0 { unlink(to) }
            throw error(code, from, to)
        }
    }

    /// 兩個路徑只差大小寫，而且在不分大小寫的磁碟上是同一個檔案。
    private static func isSameEntry(_ a: String, _ b: String) -> Bool {
        var first = stat(), second = stat()
        guard a.caseInsensitiveCompare(b) == .orderedSame, pathconf(a, _PC_CASE_SENSITIVE) == 0,
              lstat(a, &first) == 0, lstat(b, &second) == 0 else { return false }
        return first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    /// 把 `errno` 換成錯誤。
    static func error(_ code: Int32, _ from: String, _ to: String) -> FileOperationError {
        switch code {
        case EEXIST, ENOTEMPTY: return .destinationExists
        case ENOENT:
            var info = stat()
            return lstat(from, &info) == 0 ? .destinationFolderMissing : .sourceMissing
        case EACCES, EPERM, EROFS: return .permissionDenied
        case ENAMETOOLONG: return .nameTooLong
        case ENOSPC, EDQUOT: return .diskFull
        default: return .system(code)
        }
    }
}
