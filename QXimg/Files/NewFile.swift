import Foundation
import Synchronization

/// 把新檔放進資料夾：先寫到同一個資料夾的暫存檔，完整之後才換成最終名稱，不蓋掉任何既有的檔案。
enum NewFile {
    /// 在資料夾裡建立一個新檔。撞名時加 `-2`、`-3`…，不比對內容，每次都是新的檔案。在背景執行。
    ///
    /// 失敗時丟出 `FileOperationError` 或 `contents` 丟出的錯誤，取消丟出 `CancellationError`；資料夾裡不留任何東西。
    ///
    /// - Parameters:
    ///   - name: 想要的檔名，含副檔名。
    ///   - contents: 把內容寫到交給它的路徑。呼叫時那裡還沒有檔案。
    /// - Returns: 實際的位置，路徑的寫法和 `FileItem.path` 相同。
    @concurrent static func create(named name: String, in folder: URL,
                                   contents: @Sendable (URL) async throws -> Void) async throws -> URL {
        try Task.checkCancellation()
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { throw FileOperationError.system(EINVAL) }
        _ = try folderInfo(folder)
        // 早一點發現，不用等內容做好。
        if access(folder.path, W_OK) != 0 { throw FileOperations.error(errno, folder.path, folder.path) }

        let temporary = TemporaryFile.claim(in: folder)
        defer { TemporaryFile.release(temporary) }
        do {
            try await contents(temporary)
            try flush(temporary)
            return try publish(temporary, name: name, in: folder).url
        } catch {
            throw reason(for: error, in: folder)
        }
    }

    /// 部分磁碟到這時候才回報空間不足。
    static func flush(_ descriptor: Int32, path: String) throws {
        guard fsync(descriptor) == 0 || errno == ENOTSUP || errno == EINVAL else { throw FileOperations.error(errno, path, path) }
    }

    private static func flush(_ url: URL) throws {
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw FileOperations.error(errno, url.path, url.path) }
        defer { close(descriptor) }
        try flush(descriptor, path: url.path)
    }

    /// 整個資料夾在途中不見時，先發現的是暫存檔不在，換成真正的原因。
    static func reason(for error: any Error, in folder: URL) -> any Error {
        error as? FileOperationError == .sourceMissing && !FileNaming.isTaken(folder) ? FileOperationError.destinationFolderMissing : error
    }

    static func folderInfo(_ url: URL) throws -> stat {
        var info = stat()
        guard stat(url.path, &info) == 0 else {
            throw errno == ENOENT || errno == ENOTDIR
                ? FileOperationError.destinationFolderMissing : FileOperations.error(errno, url.path, url.path)
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw FileOperationError.destinationFolderMissing }
        return info
    }

    // MARK: 最終的名稱

    enum Place {
        /// 這個名稱沒有人用。
        case free(URL, number: Int)
        /// 已經有一個可以代替的檔案，不用再放。
        case existing(URL)
        /// 已經放好了。
        case placed(URL)

        var url: URL {
            switch self {
            case .free(let url, _), .existing(let url), .placed(let url): url
            }
        }
    }

    /// 從第 `number` 個候選名稱開始找，先遇到沒有人用的名稱或可以代替的檔案就停。
    ///
    /// - Parameter substitute: 名稱被佔用時呼叫。那個檔案可以代替要放的檔案時，回傳它的位置。
    static func findPlace(for name: String, in folder: URL, from number: Int = 1,
                          substitute: (URL) throws -> URL? = { _ in nil }) throws -> Place {
        // 路徑的寫法和 `FileItem.path` 一致，介面才能直接比對。
        let folder = URL(fileURLWithPath: FolderListing.path(of: folder), isDirectory: true)
        let (baseName, fileExtension) = FileNaming.split(name)
        var number = number
        while true {
            try Task.checkCancellation()
            let url = FileNaming.url(in: folder, baseName: baseName, fileExtension: fileExtension, number: number)
            guard FileNaming.isTaken(url) else { return .free(url, number: number) }
            if let existing = try substitute(url) { return .existing(existing) }
            number += 1
        }
    }

    /// 把檔案換成最終的名稱。名稱被別人搶先時重新找，不蓋掉對方。
    ///
    /// - Parameters:
    ///   - place: 已經找好的位置，沒有就從頭找。
    ///   - willMove: 即將換名稱時呼叫。
    static func publish(_ file: URL, name: String, in folder: URL, to place: Place? = nil,
                        willMove: (URL) throws -> Void = { _ in },
                        substitute: (URL) throws -> URL? = { _ in nil }) throws -> Place {
        var place = try place ?? findPlace(for: name, in: folder, substitute: substitute)
        while case .free(let url, let number) = place {
            try Task.checkCancellation()
            try willMove(url)
            do {
                try FileOperations.move(file, to: url)
                return .placed(url)
            } catch FileOperationError.destinationExists {
                place = try findPlace(for: name, in: folder, from: number, substitute: substitute)
                // 搶走名稱的檔案又不見了。跳過這個編號，才不會一直在原地重試。
                if case .free(_, number) = place {
                    place = try findPlace(for: name, in: folder, from: number + 1, substitute: substitute)
                }
            }
        }
        return place
    }
}

/// 寫到一半的檔案，名稱是 `.qximg-` 加上 UUID。App 被強制結束時會留下，由 `clean` 收走。
enum TemporaryFile {
    static let prefix = ".qximg-"

    /// 這個程序正在寫的。名稱裡的 UUID 不會重複，所以只記檔名，不用管資料夾路徑的不同寫法。
    private static let inUse = Mutex<Set<String>>([])

    /// 取得一個新的暫存路徑並登記，不建立檔案。用完一定要呼叫 `release`。
    static func claim(in folder: URL) -> URL {
        let name = prefix + UUID().uuidString
        inUse.withLock { _ = $0.insert(name) }
        return folder.appendingPathComponent(name, isDirectory: false)
    }

    /// 刪掉還在的暫存檔並取消登記。已經換成最終名稱時沒有東西可以刪。
    static func release(_ url: URL) {
        // 「已鎖定」的檔案刪不掉。
        lchflags(url.path, 0)
        unlink(url.path)
        inUse.withLock { _ = $0.remove(url.lastPathComponent) }
    }

    /// 是不是暫存檔的名稱：開頭加上大寫的 UUID，一個字都不差。
    static func isName(_ name: String) -> Bool {
        guard name.hasPrefix(prefix) else { return false }
        let identifier = String(name.dropFirst(prefix.count))
        return identifier.utf8.count == 36 && UUID(uuidString: identifier)?.uuidString == identifier
    }

    /// 把資料夾第一層裡，之前留下的暫存檔丟進垃圾桶。在背景執行，不丟錯誤；丟不掉的略過，資料夾讀不到時回傳空的。
    ///
    /// 這個函式在使用者的資料夾裡執行：名稱、檔案種類、時間有一項不符合或無法確定，就不碰。
    ///
    /// - Parameter age: 最後一次被動到的時間要比 `now` 早超過這麼多秒。看的是修改時間與狀態變更時間裡較晚的那一個：
    ///   複本會沿用來源的修改時間（clone，或複製完設回去），另一個 QXimg 正在寫的暫存檔只看修改時間會被當成舊的。
    ///   狀態變更時間由系統記錄，建立、寫入、改屬性都會更新，程式不能把它設成過去。
    @concurrent static func clean(in folder: URL, olderThan age: TimeInterval = 24 * 60 * 60, now: Date = Date()) async -> [TrashedFile] {
        // 不加選項才會列出隱藏檔。
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var trashed: [TrashedFile] = []
        for name in names where isName(name) {
            if Task.isCancelled { break }
            let url = folder.appendingPathComponent(name, isDirectory: false)
            var info = stat()
            guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { continue }
            guard now.timeIntervalSince(lastTouched(info)) > age, !inUse.withLock({ $0.contains(name) }) else { continue }
            if let file = try? FileOperations.moveToTrash(url) { trashed.append(file) }
        }
        return trashed
    }

    /// 修改時間與狀態變更時間裡較晚的那一個。
    static func lastTouched(_ info: stat) -> Date {
        func seconds(_ time: timespec) -> Double { Double(time.tv_sec) + Double(time.tv_nsec) / 1e9 }
        return Date(timeIntervalSince1970: max(seconds(info.st_mtimespec), seconds(info.st_ctimespec)))
    }
}
