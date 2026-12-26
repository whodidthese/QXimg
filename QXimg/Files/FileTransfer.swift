import Foundation

enum TransferMode: Sendable {
    case copy, move
}

/// 已完成的一次複製或搬移。還原時呼叫 `FileTransfer.undo`；重做就是用 `original`、`folder`、`mode` 再做一次。
struct TransferReceipt: Equatable, Sendable {
    let mode: TransferMode
    /// 原檔的位置。
    let original: URL
    /// 在目的地資料夾裡的位置。撞名時檔名和原檔不同。
    let result: URL
    /// 原檔丟進垃圾桶的位置。只有不能直接改位置的搬移（跨磁碟、來源是符號連結）才有。
    var trashedOriginal: TrashedFile?
    /// 原檔是符號連結。搬過去的是它指向的內容，還原時把連結放回去。
    var originalIsLink = false

    var folder: URL { result.deletingLastPathComponent() }
}

enum TransferOutcome: Equatable, Sendable {
    case done(TransferReceipt)
    /// 目的地已有內容相同的檔案，值是那個檔案。兩邊都沒有動，也沒有東西可以還原。
    case alreadyInFolder(URL)
    /// 來源本來就在這個資料夾裡，沒有動作。
    case sourceIsInFolder
}

/// 一批裡的一個檔案。
struct TransferItem: Equatable, Sendable {
    enum Result: Equatable, Sendable {
        case success(TransferOutcome)
        case failure(FileOperationError)
        case cancelled
    }

    let source: URL
    let result: Result

    /// 真的有動到檔案時才有。
    var receipt: TransferReceipt? {
        if case .success(.done(let receipt)) = result { receipt } else { nil }
    }
}

/// 一批還原裡的一個檔案。
struct TransferUndo: Equatable, Sendable {
    enum Result: Equatable, Sendable {
        /// 值是這次丟進垃圾桶的檔案（工作空間裡的那一份）。同磁碟的搬移直接搬回去，沒有這個值。
        case success(TrashedFile?)
        case failure(FileOperationError)
        case cancelled
    }

    let receipt: TransferReceipt
    let result: Result
}

/// 把檔案複製或搬移進資料夾，以及還原。會讀寫磁碟，在背景執行；復原的註冊由呼叫端負責。
///
/// - 任何情況都不蓋掉既有的檔案。撞名時內容相同就不重複放，不同就依 `FileNaming` 加編號。
/// - 需要寫入內容時，先寫到同一個資料夾裡 `.` 開頭的暫存檔，完整之後才換成最終的名稱。失敗或取消時刪掉暫存檔。
/// - 失敗丟出 `FileOperationError`，取消丟出 `CancellationError`。
enum FileTransfer {
    /// 處理一個檔案。
    @concurrent static func transfer(_ source: URL, into folder: URL, mode: TransferMode) async throws -> TransferOutcome {
        try run(source, into: folder, mode: mode)
    }

    /// 依序處理一批，結果的順序與輸入相同。一個失敗不影響其他的。
    /// 取消 `Task` 之後，進行中的那一個清掉半成品，還沒開始的不做，兩者的結果都是 `.cancelled`；已完成的保留。
    @concurrent static func transfer(_ sources: [URL], into folder: URL, mode: TransferMode) async -> [TransferItem] {
        sources.map { source in
            do {
                return TransferItem(source: source, result: .success(try run(source, into: folder, mode: mode)))
            } catch is CancellationError {
                return TransferItem(source: source, result: .cancelled)
            } catch {
                return TransferItem(source: source, result: .failure(error as? FileOperationError ?? .system(EIO)))
            }
        }
    }

    /// 複製的還原是把複本丟進垃圾桶；搬移的還原是搬回原位。
    /// 原位被佔用時丟出 `.destinationExists`，檔案留在工作空間。
    ///
    /// - Returns: 這次丟進垃圾桶的檔案。
    @discardableResult
    @concurrent static func undo(_ receipt: TransferReceipt) async throws -> TrashedFile? {
        try revert(receipt)
    }

    /// 還原一批，從最後一個做起。結果的順序與輸入相同，一個失敗不影響其他的。
    @concurrent static func undo(_ receipts: [TransferReceipt]) async -> [TransferUndo] {
        receipts.reversed().map { receipt in
            do {
                return TransferUndo(receipt: receipt, result: .success(try revert(receipt)))
            } catch is CancellationError {
                return TransferUndo(receipt: receipt, result: .cancelled)
            } catch {
                return TransferUndo(receipt: receipt, result: .failure(error as? FileOperationError ?? .system(EIO)))
            }
        }.reversed()
    }

    /// 資料夾裡有沒有這個檔案，規則和 `transfer` 相同：它自己就在裡面，或有同名（含編號）而且內容相同的檔案。
    /// 不改動任何東西。同名而且大小相同時會讀完整個檔案。
    @concurrent static func existingCopy(of source: URL, in folder: URL) async throws -> URL? {
        let input = try OpenFile(source.path)
        if try isFolder(source.deletingLastPathComponent(), sameAs: folder) { return source }
        guard case .existing(let url) = try findPlace(for: source.lastPathComponent, in: folder, matching: input) else { return nil }
        return url
    }

    // MARK: 流程

    private static func run(_ source: URL, into folder: URL, mode: TransferMode) throws -> TransferOutcome {
        try Task.checkCancellation()
        let input = try OpenFile(source.path)
        if try isFolder(source.deletingLastPathComponent(), sameAs: folder) { return .sourceIsInFolder }
        let name = source.lastPathComponent
        let place = try findPlace(for: name, in: folder, matching: input)
        guard case .free = place else { return outcome(place) }

        // 相對路徑的連結換了位置就指不到東西，所以連結一律搬它的內容。
        let isLink = isSymbolicLink(source.path)
        if mode == .move, !isLink, try input.device == device(of: folder) {
            do {
                let final = try publish(source, name: name, to: place, in: folder, matching: input)
                return outcome(final, TransferReceipt(mode: .move, original: source, result: final.url))
            } catch FileOperationError.system(EXDEV) {}  // 不能直接改位置，改用複製的方式。
        }

        let temporary = TemporaryFile.claim(in: folder)
        defer { TemporaryFile.release(temporary) }
        let final: NewFile.Place
        do {
            try copy(input, from: source, to: temporary)
            if mode == .move { try verify(temporary, equals: input, at: source) }
            final = try publish(temporary, name: name, to: place, in: folder, matching: input)
        } catch {
            throw NewFile.reason(for: error, in: folder)
        }
        guard case .placed(let result) = final else { return outcome(final) }
        var receipt = TransferReceipt(mode: mode, original: source, result: result, originalIsLink: isLink)
        if mode == .move { receipt.trashedOriginal = try trashOriginal(source, copiedTo: result) }
        return .done(receipt)
    }

    private static func revert(_ receipt: TransferReceipt) throws -> TrashedFile? {
        try Task.checkCancellation()
        if receipt.mode == .copy { return try FileOperations.moveToTrash(receipt.result) }

        if receipt.originalIsLink, let link = receipt.trashedOriginal {
            if FileNaming.isTaken(receipt.original) { throw FileOperationError.destinationExists }
            let trashed = try FileOperations.moveToTrash(receipt.result)
            do {
                try FileOperations.move(link.trashed, to: receipt.original)
            } catch {
                try? FileOperations.move(trashed.trashed, to: receipt.result)
                throw error
            }
            return trashed
        }

        let input = try OpenFile(receipt.result.path)
        let folder = receipt.original.deletingLastPathComponent()
        if try input.device == device(of: folder) {
            do {
                try FileOperations.move(receipt.result, to: receipt.original)
                return nil
            } catch FileOperationError.system(EXDEV) {}
        }
        if FileNaming.isTaken(receipt.original) { throw FileOperationError.destinationExists }
        let temporary = TemporaryFile.claim(in: folder)
        defer { TemporaryFile.release(temporary) }
        do {
            try copy(input, from: receipt.result, to: temporary)
            try verify(temporary, equals: input, at: receipt.result)
            try Task.checkCancellation()
            try step(.publishing(receipt.original))
            try FileOperations.move(temporary, to: receipt.original)
        } catch {
            throw NewFile.reason(for: error, in: folder)
        }
        return try trashOriginal(receipt.result, copiedTo: receipt.original)
    }

    /// 搬移的最後一步。丟不進垃圾桶時收回剛放好的複本，回到還沒搬的樣子。這一步開始之後不理會取消。
    private static func trashOriginal(_ source: URL, copiedTo result: URL) throws -> TrashedFile {
        do {
            try step(.trashing(source))
            return try FileOperations.moveToTrash(source)
        } catch {
            // 只在原檔確實還在、內容也相同時才刪複本；不確定就留著，寧可多一份。
            if let original = try? OpenFile(source.path), let copy = try? OpenFile(result.path, followsLink: false),
               (try? original.hasSameContents(as: copy, isCancellable: false)) == true {
                unlink(result.path)
            }
            throw error
        }
    }

    // MARK: 找位置

    private static func outcome(_ place: NewFile.Place, _ receipt: TransferReceipt? = nil) -> TransferOutcome {
        if case .placed = place, let receipt { .done(receipt) } else { .alreadyInFolder(place.url) }
    }

    /// 先遇到內容相同的檔案或沒有人用的名稱就停。
    private static func findPlace(for name: String, in folder: URL, matching input: borrowing OpenFile) throws -> NewFile.Place {
        try NewFile.findPlace(for: name, in: folder) { try identical($0, to: input) }
    }

    /// 內容和來源相同時回傳這個檔案。讀不到的、是連結或資料夾的，都當成不同的檔案。連結不是一份獨立的複本。
    private static func identical(_ url: URL, to input: borrowing OpenFile) throws -> URL? {
        guard let existing = try? OpenFile(url.path, followsLink: false) else { return nil }
        do {
            guard try input.hasSameContents(as: existing) else { return nil }
        } catch is FileOperationError { return nil }
        return url.deletingLastPathComponent()
            .appendingPathComponent(existing.nameOnDisk(expected: url.lastPathComponent), isDirectory: false)
    }

    private static func publish(_ file: URL, name: String, to place: NewFile.Place, in folder: URL,
                                matching input: borrowing OpenFile) throws -> NewFile.Place {
        try NewFile.publish(file, name: name, in: folder, to: place, willMove: { try step(.publishing($0)) },
                            substitute: { try identical($0, to: input) })
    }

    private static func isFolder(_ a: URL, sameAs b: URL) throws -> Bool {
        let first = try NewFile.folderInfo(a), second = try NewFile.folderInfo(b)
        return first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    private static func device(of folder: URL) throws -> dev_t { try NewFile.folderInfo(folder).st_dev }

    private static func isSymbolicLink(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFLNK
    }

    // MARK: 複製內容

    /// 把完整的內容寫到暫存檔。失敗時留下的由呼叫端清掉。
    private static func copy(_ input: borrowing OpenFile, from source: URL, to temporary: URL) throws {
        let path = temporary.path
        // 同一個 APFS 磁碟用 clone，瞬間完成。不行的話不管原因，用一般的複製再試，真正的問題由它回報。
        if !allowsClone || fclonefileat(input.descriptor, AT_FDCWD, path, 0) != 0 {
            let output = open(path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
            guard output >= 0 else { throw FileOperations.error(errno, source.path, path) }
            defer { close(output) }
            try write(input, to: output, temporary: temporary)
        }
        // 「已鎖定」也會跟著複製過來。留著的話，暫存檔就不能改名也刪不掉。
        var info = stat()
        if lstat(path, &info) == 0, info.st_flags & lockFlags != 0, lchflags(path, info.st_flags & ~lockFlags) != 0 {
            throw FileOperations.error(errno, source.path, path)
        }
    }

    private static let lockFlags = UInt32(UF_IMMUTABLE | UF_APPEND)

    private static func write(_ input: borrowing OpenFile, to output: Int32, temporary: URL) throws {
        let before = try input.stamp()
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: OpenFile.chunkSize, alignment: 16)
        defer { buffer.deallocate() }
        var offset: off_t = 0
        while true {
            try Task.checkCancellation()
            let count = try input.read(into: buffer, at: offset)
            if count == 0 { break }
            var written = 0
            while written < count {
                let result = Darwin.write(output, buffer.baseAddress! + written, count - written)
                if result < 0 {
                    if errno == EINTR { continue }
                    throw FileOperations.error(errno, input.path, temporary.path)
                }
                written += result
            }
            offset += off_t(count)
            try step(.copying(temporary, bytes: Int(offset)))
        }
        // 標籤、來源網址等附加資料與修改時間。附加資料寫不進去時（磁碟不支援）仍要保留修改時間。
        if fcopyfile(input.descriptor, output, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_STAT)) != 0 {
            if errno == ENOSPC || errno == EDQUOT { throw FileOperationError.diskFull }
            let times = [timespec(tv_sec: 0, tv_nsec: Int(UTIME_OMIT)), before.modified]
            futimens(output, times)
        }
        try NewFile.flush(output, path: temporary.path)
        // 複製途中來源被改寫，複本會是新舊混在一起的內容。
        guard try input.stamp() == before, offset == before.size else { throw FileOperationError.sourceChanged }
    }

    /// 丟掉原檔之前，確認複本完整，而且原位置上的還是同一個檔案。
    private static func verify(_ copy: URL, equals input: borrowing OpenFile, at source: URL) throws {
        let copied = try OpenFile(copy.path, followsLink: false)
        guard try input.hasSameContents(as: copied) else { throw FileOperationError.sourceChanged }
        let current = try OpenFile(source.path)
        guard try current.stamp() == input.stamp() else { throw FileOperationError.sourceChanged }
    }

    // MARK: 測試用

    enum Step: Sendable {
        /// 已經寫入這麼多位元組。用 clone 時沒有這一步。
        case copying(URL, bytes: Int)
        /// 即將換成最終的名稱。
        case publishing(URL)
        /// 即將把原檔丟進垃圾桶。
        case trashing(URL)
    }

    #if DEBUG
    /// 測試在指定的步驟插入動作或丟出錯誤，用來製造搶名稱、磁碟寫滿、中途取消。
    @TaskLocal static var onStep: (@Sendable (Step) throws -> Void)?
    @TaskLocal static var allowsClone = true
    private static func step(_ step: Step) throws { try onStep?(step) }
    #else
    private static let allowsClone = true
    private static func step(_ step: Step) throws {}
    #endif
}

/// 開著的檔案。離開範圍時自動關閉。
private struct OpenFile: ~Copyable {
    static let chunkSize = 1 << 20

    struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified: timespec

        static func == (a: Stamp, b: Stamp) -> Bool {
            a.device == b.device && a.inode == b.inode && a.size == b.size
                && a.modified.tv_sec == b.modified.tv_sec && a.modified.tv_nsec == b.modified.tv_nsec
        }
    }

    let path: String
    let descriptor: Int32
    let device: dev_t

    /// 只接受一般檔案。
    init(_ path: String, followsLink: Bool = true) throws {
        // O_NONBLOCK：遇到具名管線時不會卡住。
        let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | (followsLink ? 0 : O_NOFOLLOW))
        guard descriptor >= 0 else {
            throw errno == ENOENT || errno == ENOTDIR ? FileOperationError.sourceMissing : FileOperations.error(errno, path, path)
        }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            close(descriptor)
            throw FileOperationError.system(info.st_mode & S_IFMT == S_IFDIR ? EISDIR : EINVAL)
        }
        self.path = path
        self.descriptor = descriptor
        device = info.st_dev
    }

    deinit { close(descriptor) }

    func stamp() throws -> Stamp {
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw FileOperationError.system(errno) }
        return Stamp(device: info.st_dev, inode: info.st_ino, size: info.st_size, modified: info.st_mtimespec)
    }

    /// 盡量讀滿。回傳 0 表示到結尾了。
    func read(into buffer: UnsafeMutableRawBufferPointer, at offset: off_t) throws -> Int {
        var total = 0
        while total < buffer.count {
            let count = pread(descriptor, buffer.baseAddress! + total, buffer.count - total, offset + off_t(total))
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                throw FileOperations.error(errno, path, path)
            }
            total += count
        }
        return total
    }

    /// 先比大小，相同才讀內容。
    func hasSameContents(as other: borrowing OpenFile, isCancellable: Bool = true) throws -> Bool {
        guard try stamp().size == other.stamp().size else { return false }
        let first = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.chunkSize, alignment: 16)
        let second = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.chunkSize, alignment: 16)
        defer {
            first.deallocate()
            second.deallocate()
        }
        var offset: off_t = 0
        while true {
            if isCancellable { try Task.checkCancellation() }
            let count = try read(into: first, at: offset)
            guard try other.read(into: second, at: offset) == count,
                  memcmp(first.baseAddress!, second.baseAddress!, count) == 0 else { return false }
            if count == 0 { return true }
            offset += off_t(count)
        }
    }

    /// 磁碟上實際的檔名：不分大小寫的磁碟上，可能和要求的只差大小寫。
    func nameOnDisk(expected: String) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return expected }
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        let name = (String(decoding: bytes, as: UTF8.self) as NSString).lastPathComponent
        // 硬連結可能回報成另一個名稱。
        return name.caseInsensitiveCompare(expected) == .orderedSame ? name : expected
    }
}
