import XCTest

@MainActor
final class FolderWatcherTests: XCTestCase {
    private var directory: URL!
    private var count = 0

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("qximg-tests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        count = 0
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func path(_ name: String) -> String { directory.appendingPathComponent(name).path }

    private func watch() async throws -> FolderWatcher {
        try await FolderWatcher.start(directory) { [weak self] in self?.count += 1 }
    }

    /// 執行一個動作，1 秒內要收到通知。
    private func expectChange(_ message: String, line: UInt = #line, _ action: () throws -> Void) async rethrows {
        let before = count
        try action()
        await waitUntil(message, timeout: 1, line: line) { count > before }
    }

    /// 目前開著、位於測試資料夾裡的檔案描述元數量。
    private func openDescriptors() -> Int {
        let root = directory.resolvingSymlinksInPath().path
        return (0..<getdtablesize()).count { descriptor in
            var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return false }
            let path = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            return path.contains(root.replacingOccurrences(of: "/private", with: ""))
        }
    }

    func testAddRenameDelete() async throws {
        let watcher = try await watch()
        defer { watcher.stop() }
        try await expectChange("新增") { try Data().write(to: URL(fileURLWithPath: path("a.png"))) }
        try await expectChange("改名") { try FileManager.default.moveItem(atPath: path("a.png"), toPath: path("b.png")) }
        try await expectChange("刪除") { try FileManager.default.removeItem(atPath: path("b.png")) }
    }

    func testBurstIsCoalesced() async throws {
        let watcher = try await watch()
        defer { watcher.stop() }
        await expectChange("20 次變動") {
            for index in 0..<20 { _ = FileManager.default.createFile(atPath: path("\(index).png"), contents: nil) }
        }
        // 用另一次變動確認前面的都已經送達，再看總數。
        await expectChange("最後一次變動") { _ = FileManager.default.createFile(atPath: path("last.png"), contents: nil) }
        XCTAssertLessThanOrEqual(count, 4)
    }

    func testStopEndsNotificationsAndClosesFiles() async throws {
        _ = FileManager.default.createFile(atPath: path("a.png"), contents: nil)
        let stopped = try await watch()
        stopped.follow(path("a.png"))
        await waitUntil("兩個描述元都開著") { openDescriptors() == 2 }
        _ = FileManager.default.createFile(atPath: path("b.png"), contents: nil)
        stopped.stop()
        await waitUntil("描述元已關閉") { openDescriptors() == 0 }

        // 另一個監看者收到同一批變動時，已停止的那個不能有反應。
        var other = 0
        let witness = try await FolderWatcher.start(directory) { other += 1 }
        _ = FileManager.default.createFile(atPath: path("c.png"), contents: nil)
        await waitUntil("另一個監看者收到通知", timeout: 2) { other > 0 }
        XCTAssertEqual(count, 0)
        witness.stop()
    }

    func testReleasingStopsWatching() async throws {
        var watcher: FolderWatcher? = try await watch()
        XCTAssertEqual(openDescriptors(), 1)
        XCTAssertNotNil(watcher)
        watcher = nil
        await waitUntil("描述元已關閉") { openDescriptors() == 0 }
    }

    /// 直接改寫內容不會觸發資料夾的事件，要靠 `follow`；換成新檔案之後仍然要跟得上。
    func testFollowedFileContents() async throws {
        let file = path("a.png")
        _ = FileManager.default.createFile(atPath: file, contents: Data("1".utf8))
        let watcher = try await watch()
        defer { watcher.stop() }
        watcher.follow(file)
        await waitUntil("開始跟著檔案") { openDescriptors() == 2 }

        func append() throws {
            let handle = try XCTUnwrap(FileHandle(forWritingAtPath: file))
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("2".utf8))
            try handle.close()
        }
        try await expectChange("直接改寫") { try append() }
        try await expectChange("換成新檔案") { try Data("3".utf8).write(to: URL(fileURLWithPath: file), options: .atomic) }
        await waitUntil("重新跟上") { openDescriptors() == 2 }
        try await expectChange("換過之後再改寫") { try append() }
    }

    func testMissingFolderThrows() async {
        do {
            _ = try await FolderWatcher.start(directory.appendingPathComponent("沒有")) {}
            XCTFail("應該失敗")
        } catch {}
    }
}
