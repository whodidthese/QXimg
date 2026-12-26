import XCTest

final class FileOperationsTests: TemporaryFolderTestCase {
    /// 丟進垃圾桶、還沒放回的檔案。測試中途失敗時在這裡清掉，不留在使用者的垃圾桶。
    private var trashed: [URL] = []

    override func tearDownWithError() throws {
        for url in trashed { try? FileManager.default.removeItem(at: url) }
        for url in trashed { XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "垃圾桶裡還留著 \(url.path)") }
        try super.tearDownWithError()
    }

    // MARK: 改名

    func testNameProblems() {
        let url = URL(fileURLWithPath: "/f/a.png")
        XCTAssertEqual(FileOperations.problem(withName: "", renaming: url), .empty)
        XCTAssertEqual(FileOperations.problem(withName: " 　\n", renaming: url), .empty)
        XCTAssertEqual(FileOperations.problem(withName: "a/b.png", renaming: url), .invalidCharacter("/"))
        XCTAssertEqual(FileOperations.problem(withName: "a:b.png", renaming: url), .invalidCharacter(":"))
        XCTAssertEqual(FileOperations.problem(withName: ".a.png", renaming: url), .leadingDot)
        XCTAssertEqual(FileOperations.problem(withName: ".", renaming: url), .leadingDot)
        XCTAssertEqual(FileOperations.problem(withName: "a.png", renaming: url), .unchanged)
        for name in ["A.png", "b.png", "圖片 一.png", "a"] {
            XCTAssertNil(FileOperations.problem(withName: name, renaming: url), name)
        }
    }

    func testRenameAndUndo() async throws {
        let url = try write("a", to: "a.png")
        let renamed = try await FileOperations.rename(url, to: "圖片 1.png")
        XCTAssertEqual(renamed.renamed.lastPathComponent, "圖片 1.png")
        XCTAssertEqual(try names(), ["圖片 1.png"])
        try await FileOperations.undo(renamed)
        XCTAssertEqual(try names(), ["a.png"])
        XCTAssertEqual(contents("a.png"), "a")
    }

    func testRenameNeverOverwrites() async throws {
        let url = try write("a", to: "a.png")
        try write("b", to: "b.png")
        await assertThrows(FileOperationError.destinationExists) { _ = try await FileOperations.rename(url, to: "b.png") }
        await assertThrows(FileOperationError.destinationExists) { _ = try await FileOperations.rename(url, to: "B.PNG") }
        XCTAssertEqual(contents("a.png"), "a")
        XCTAssertEqual(contents("b.png"), "b")

        // 復原時原名已被佔用。
        let renamed = try await FileOperations.rename(url, to: "c.png")
        try write("new", to: "a.png")
        await assertThrows(FileOperationError.destinationExists) { try await FileOperations.undo(renamed) }
        XCTAssertEqual(contents("a.png"), "new")
        XCTAssertEqual(contents("c.png"), "a")
    }

    func testRenameErrors() async throws {
        let url = try write("a", to: "a.png")
        await assertThrows(FileNameProblem.empty) { _ = try await FileOperations.rename(url, to: "  ") }
        await assertThrows(FileNameProblem.invalidCharacter("/")) { _ = try await FileOperations.rename(url, to: "../x.png") }
        await assertThrows(FileOperationError.nameTooLong) {
            _ = try await FileOperations.rename(url, to: String(repeating: "x", count: 300))
        }
        await assertThrows(FileOperationError.sourceMissing) { _ = try await FileOperations.rename(file("gone.png"), to: "x.png") }
        XCTAssertEqual(try names(), ["a.png"])
    }

    func testCaseOnlyRename() async throws {
        let url = try write("a", to: "a.png")
        _ = try await FileOperations.rename(url, to: "A.png")
        XCTAssertEqual(try names(), ["A.png"])
        XCTAssertEqual(contents("A.png"), "a")
    }

    /// 不支援 `RENAME_EXCL` 的磁碟（exFAT）走的路徑，結果要相同。
    func testPlaceholderMove() throws {
        let a = try write("a", to: "a.png").path
        try write("b", to: "b.png")
        XCTAssertThrowsError(try FileOperations.moveWithPlaceholder(a, file("b.png").path)) {
            XCTAssertEqual($0 as? FileOperationError, .destinationExists)
        }
        XCTAssertEqual(contents("a.png"), "a")
        XCTAssertEqual(contents("b.png"), "b")

        // 同一個檔案的兩個名稱（硬連結）不算「只差大小寫」，不能被當成自己。
        try FileManager.default.linkItem(at: file("a.png"), to: file("hard.png"))
        XCTAssertThrowsError(try FileOperations.moveWithPlaceholder(a, file("hard.png").path)) {
            XCTAssertEqual($0 as? FileOperationError, .destinationExists)
        }
        try FileManager.default.removeItem(at: file("hard.png"))

        try FileOperations.moveWithPlaceholder(a, file("A.png").path)
        XCTAssertEqual(try names(), ["A.png", "b.png"], "只差大小寫")
        try FileOperations.moveWithPlaceholder(file("A.png").path, file("c.png").path)
        XCTAssertEqual(try names(), ["b.png", "c.png"])
        XCTAssertEqual(contents("c.png"), "a")

        XCTAssertThrowsError(try FileOperations.moveWithPlaceholder(file("gone.png").path, file("x.png").path)) {
            XCTAssertEqual($0 as? FileOperationError, .sourceMissing)
        }
        XCTAssertEqual(try names(), ["b.png", "c.png"], "失敗時不留下空檔")
    }

    // MARK: 垃圾桶

    private func trash(_ url: URL) async throws -> TrashedFile {
        let result = try await FileOperations.trash(url)
        trashed.append(result.trashed)
        return result
    }

    func testTrashAndRestore() async throws {
        // 名稱用唯一的，不會和使用者垃圾桶裡的東西混淆。
        let name = "qximg-test-\(UUID().uuidString).png"
        let item = try await trash(write("a", to: name))
        XCTAssertEqual(try names(), [])
        XCTAssertNotEqual(item.trashed.path, item.original.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: item.trashed.path))
        try await FileOperations.restore(item)
        XCTAssertEqual(contents(name), "a")
        XCTAssertFalse(FileManager.default.fileExists(atPath: item.trashed.path))
    }

    func testRestoreWhenOriginalPlaceIsTaken() async throws {
        let name = "qximg-test-\(UUID().uuidString).png"
        let item = try await trash(write("a", to: name))
        try write("new", to: name)
        await assertThrows(FileOperationError.destinationExists) { try await FileOperations.restore(item) }
        XCTAssertEqual(contents(name), "new")
        XCTAssertEqual(try String(contentsOf: item.trashed, encoding: .utf8), "a", "檔案留在垃圾桶")

        try FileManager.default.removeItem(at: file(name))
        try await FileOperations.restore(item)
        XCTAssertEqual(contents(name), "a")
    }

    func testTrashErrors() async throws {
        await assertThrows(FileOperationError.sourceMissing) { _ = try await FileOperations.trash(file("gone.png")) }

        let folder = file("sub")
        let name = "qximg-test-\(UUID().uuidString).png"
        let item = try await trash(write("a", to: "sub/" + name))
        try FileManager.default.removeItem(at: folder)
        await assertThrows(FileOperationError.destinationFolderMissing) { try await FileOperations.restore(item) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try await FileOperations.restore(item)
        XCTAssertEqual(contents("sub/" + name), "a")
    }
}
