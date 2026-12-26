import Synchronization
import XCTest

final class NewFileTests: TemporaryFolderTestCase {
    /// 資料夾裡的所有東西，包含隱藏檔。
    private func everything(in folder: URL? = nil) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: (folder ?? directory).path).sorted()
    }

    private func create(_ name: String, _ text: String, in folder: URL? = nil) async throws -> URL {
        try await NewFile.create(named: name, in: folder ?? directory) { try Data(text.utf8).write(to: $0) }
    }

    private struct Problem: Error, Equatable {}

    // MARK: 建立

    func testCreatesWithoutOverwriting() async throws {
        let first = try await create("a.png", "1")
        XCTAssertEqual(first.path, FolderListing.path(of: directory) + "/a.png")
        // 內容相同也是新的檔案。
        let second = try await create("a.png", "1")
        XCTAssertEqual(second.lastPathComponent, "a-2.png")
        // 斷掉的連結也算有人用。
        try FileManager.default.createSymbolicLink(atPath: file("a-3.png").path, withDestinationPath: "gone")
        let third = try await create("a.png", "3")
        XCTAssertEqual(third.lastPathComponent, "a-4.png")
        XCTAssertEqual([contents("a.png"), contents("a-2.png"), contents("a-4.png")], ["1", "1", "3"])
        XCTAssertEqual(try everything(), ["a-2.png", "a-3.png", "a-4.png", "a.png"])
    }

    func testContentsGoToATemporaryFileFirst() async throws {
        let folder = try XCTUnwrap(directory)
        _ = try await NewFile.create(named: "a.png", in: folder) { url in
            XCTAssertTrue(TemporaryFile.isName(url.lastPathComponent))
            XCTAssertEqual(url.deletingLastPathComponent().path, folder.path)
            try Data("x".utf8).write(to: url)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [url.lastPathComponent], "完整之前看不到最終的名稱")
        }
        XCTAssertEqual(try everything(), ["a.png"])
    }

    func testTwentyAtOnce() async throws {
        let folder = try XCTUnwrap(directory)
        let results = try await withThrowingTaskGroup(of: (URL, String).self) { group in
            for index in 0..<20 {
                group.addTask {
                    let text = String(repeating: "\(index),", count: 20000)
                    return (try await NewFile.create(named: "a.png", in: folder) { try Data(text.utf8).write(to: $0) }, text)
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }
        XCTAssertEqual(Set(results.map(\.0.lastPathComponent)), Set(["a.png"] + (2...20).map { "a-\($0).png" }))
        for (url, text) in results { XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), text) }
        XCTAssertEqual(try everything().count, 20)
    }

    func testFailuresLeaveNothing() async throws {
        try write("x", to: "a.png")
        let folder = try XCTUnwrap(directory)
        await assertThrows(Problem()) {
            _ = try await NewFile.create(named: "a.png", in: folder) { url in
                try Data("half".utf8).write(to: url)
                XCTAssertEqual(chflags(url.path, UInt32(UF_IMMUTABLE)), 0)
                throw Problem()
            }
        }
        await assertThrows(FileOperationError.destinationFolderMissing) { _ = try await create("a.png", "x", in: file("gone")) }
        await assertThrows(FileOperationError.destinationFolderMissing) { _ = try await create("a.png", "x", in: file("a.png")) }
        for name in ["", ".", "..", "b/a.png"] {
            await assertThrows(FileOperationError.system(EINVAL), name) { _ = try await create(name, "x") }
        }
        let long = String(repeating: "x", count: 300) + ".png"
        await assertThrows(FileOperationError.nameTooLong) { _ = try await create(long, "x") }
        XCTAssertEqual(try everything(), ["a.png"])
        XCTAssertEqual(contents("a.png"), "x")
    }

    func testReadOnlyFolderFailsBeforeTheContents() async throws {
        let folder = file("locked")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        XCTAssertEqual(chmod(folder.path, 0o555), 0)
        addTeardownBlock { chmod(folder.path, 0o755) }
        await assertThrows(FileOperationError.permissionDenied) {
            _ = try await NewFile.create(named: "a.png", in: folder) { _ in XCTFail("不用做內容") }
        }
        XCTAssertEqual(try everything(in: folder), [])
    }

    func testFolderRemovedHalfway() async throws {
        let folder = file("soon-gone")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        await assertThrows(FileOperationError.destinationFolderMissing) {
            _ = try await NewFile.create(named: "a.png", in: folder) { url in
                try Data("x".utf8).write(to: url)
                try FileManager.default.removeItem(at: folder)
            }
        }
    }

    func testCancellation() async throws {
        let folder = try XCTUnwrap(directory)
        let task = Task {
            try await NewFile.create(named: "a.png", in: folder) { url in
                try Data("x".utf8).write(to: url)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        await assertCancelled { _ = try await task.value }
        XCTAssertEqual(try everything(), [])
    }

    // MARK: 清理

    private let old = Date(timeIntervalSinceNow: -25 * 60 * 60)
    /// 測試剛建立的檔案，狀態變更時間就是現在，不能改成過去。所以清理預設從 25 小時後看回來，剛建立的才算超過一天。
    private let later = Date(timeIntervalSinceNow: 25 * 60 * 60)

    @discardableResult
    private func leave(_ name: String, modified: Date? = nil) throws -> URL {
        let url = try write("x", to: name)
        try FileManager.default.setAttributes([.modificationDate: modified ?? old], ofItemAtPath: url.path)
        return url
    }

    private func clean(_ folder: URL? = nil, olderThan age: TimeInterval = 24 * 60 * 60, now: Date? = nil) async -> [TrashedFile] {
        let now = now ?? later
        let trashed = await TemporaryFile.clean(in: folder ?? directory, olderThan: age, now: now)
        // 檔名含 UUID，只會清到自己的。
        let urls = trashed.map(\.trashed)
        addTeardownBlock {
            for url in urls {
                try? FileManager.default.removeItem(at: url)
                XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "垃圾桶裡還留著 \(url.path)")
            }
        }
        return trashed
    }

    func testCleanTakesOnlyExactMatches() async throws {
        let id = UUID().uuidString
        let mine = try [leave(".qximg-" + UUID().uuidString), leave(".qximg-" + UUID().uuidString)]
        for name in [".qximg-abc", ".qximg-" + id + ".png", ".qximg-" + id + "0", ".qximg-" + id.dropLast(), ".qximg-" + id.lowercased(),
                     "qximg-" + id, "..qximg-" + id, ".qximg" + id, ".QXIMG-" + id, ".qximg-{" + id + "}", ".qximg-" + id + " ", "a.png",
                     ".qximg-" + id.replacingOccurrences(of: "-", with: "_"), ".qximg-\u{FF10}" + id.dropFirst()] {
            XCTAssertFalse(TemporaryFile.isName(name), name)
            try leave(name)
        }
        // 從 25 小時後看：修改時間在 2 小時後的只過了 23 小時，26 小時後的還沒到。
        try leave(".qximg-" + UUID().uuidString, modified: Date(timeIntervalSinceNow: 2 * 60 * 60))
        try leave(".qximg-" + UUID().uuidString, modified: Date(timeIntervalSinceNow: 26 * 60 * 60))
        try leave("sub/.qximg-" + UUID().uuidString)
        let folder = file(".qximg-" + UUID().uuidString), link = file(".qximg-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file("a.png"))
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: folder.path)
        let times = [timespec(tv_sec: 1000, tv_nsec: 0), timespec(tv_sec: 1000, tv_nsec: 0)]
        XCTAssertEqual(utimensat(AT_FDCWD, link.path, times, AT_SYMLINK_NOFOLLOW), 0)

        let before = Set(try everything())
        let trashed = await clean()
        XCTAssertEqual(Set(trashed.map(\.original.lastPathComponent)), Set(mine.map(\.lastPathComponent)))
        XCTAssertEqual(Set(try everything()), before.subtracting(mine.map(\.lastPathComponent)))
        XCTAssertEqual(try everything(in: file("sub")).count, 1, "不進子資料夾")
        for file in trashed { XCTAssertEqual(try Data(contentsOf: file.trashed), Data("x".utf8), "在垃圾桶裡，不是刪掉") }
    }

    func testCleanThreshold() async throws {
        let url = try leave(".qximg-" + UUID().uuidString)
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        let touched = TemporaryFile.lastTouched(info)
        let early = await clean(olderThan: 100, now: touched.addingTimeInterval(99))
        XCTAssertEqual(early, [], "要超過才算")
        let later = await clean(olderThan: 100, now: touched.addingTimeInterval(101))
        XCTAssertEqual(later.count, 1)
    }

    /// 複本沿用來源的修改時間。另一個 QXimg 正在寫的暫存檔看起來很舊，但它剛剛才被建立，不能收走。
    func testCleanIgnoresOldModificationDateOfFreshFiles() async throws {
        let url = try leave(".qximg-" + UUID().uuidString, modified: Date(timeIntervalSince1970: 1_000_000_000))
        var info = stat()
        XCTAssertEqual(lstat(url.path, &info), 0)
        XCTAssertGreaterThan(Double(info.st_ctimespec.tv_sec), Date().timeIntervalSince1970 - 600, "狀態變更時間是剛才")
        XCTAssertLessThan(Double(info.st_mtimespec.tv_sec), 1_000_000_100, "修改時間是很久以前")
        let now = await clean(now: Date())
        XCTAssertEqual(now, [], "修改時間很舊，但剛建立")
        let nearlyADay = await clean(now: Date(timeIntervalSinceNow: 23 * 60 * 60))
        XCTAssertEqual(nearlyADay, [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        // 真的用 clone 做一份：修改時間和來源相同。
        let source = try leave("source.png", modified: Date(timeIntervalSince1970: 1_000_000_000))
        let clone = file(".qximg-" + UUID().uuidString)
        // 暫存資料夾不在 APFS 上時不能 clone，這一段就不測。
        guard clonefile(source.path, clone.path, 0) == 0 else { return }
        XCTAssertEqual(lstat(clone.path, &info), 0)
        XCTAssertLessThan(Double(info.st_mtimespec.tv_sec), 1_000_000_100, "clone 的修改時間和來源相同")
        let afterClone = await clean(now: Date())
        XCTAssertEqual(afterClone, [], "剛 clone 出來的不能收走")
        XCTAssertTrue(FileManager.default.fileExists(atPath: clone.path))
        let muchLater = await clean()
        XCTAssertEqual(Set(muchLater.map(\.original.lastPathComponent)), [url.lastPathComponent, clone.lastPathComponent])
    }

    func testCleanSkipsFilesInUse() async throws {
        let folder = try XCTUnwrap(directory)
        let result = try await NewFile.create(named: "a.png", in: folder) { url in
            try Data("x".utf8).write(to: url)
            let trashed = await TemporaryFile.clean(in: folder, olderThan: -1000, now: Date())
            XCTAssertEqual(trashed, [])
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }
        XCTAssertEqual(try everything(), [result.lastPathComponent])
        #if DEBUG
        // 複製進行中的也一樣。清理是非同步的，複製的步驟是同步的，所以讓複製停在那裡等清理做完。
        let inbox = file("inbox"), source = try write("photo", to: "b.png")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: false)
        let trashed = Mutex<[TrashedFile]?>(nil)
        try await FileTransfer.$allowsClone.withValue(false) {
            try await FileTransfer.$onStep.withValue({ step in
                guard case .copying = step else { return }
                let done = DispatchSemaphore(value: 0)
                Task.detached {
                    let result = await TemporaryFile.clean(in: inbox, olderThan: -1000, now: Date())
                    trashed.withLock { $0 = result }
                    done.signal()
                }
                done.wait()
            }) { _ = try await FileTransfer.transfer(source, into: inbox, mode: .copy) }
        }
        XCTAssertEqual(trashed.withLock { $0 }, [])
        XCTAssertEqual(try everything(in: inbox), ["b.png"])
        #endif
    }

    func testCleanUnreadableFolders() async throws {
        let missing = await clean(file("gone"))
        XCTAssertEqual(missing, [])
        let locked = file("locked")
        try leave("locked/.qximg-" + UUID().uuidString)
        addTeardownBlock { chmod(locked.path, 0o755) }
        XCTAssertEqual(chmod(locked.path, 0o000), 0)
        let unreadable = await clean(locked)
        XCTAssertEqual(unreadable, [])
        // 看得到但不能改動：丟不進垃圾桶，略過。
        XCTAssertEqual(chmod(locked.path, 0o555), 0)
        let readOnly = await clean(locked)
        XCTAssertEqual(readOnly, [])
        XCTAssertEqual(try everything(in: locked).count, 1)
    }
}
