import XCTest

final class FolderBrowserTests: TemporaryFolderTestCase {
    private func makeFolder(_ name: String) throws {
        try FileManager.default.createDirectory(at: file(name), withIntermediateDirectories: true)
    }

    // MARK: 資料夾瀏覽

    func testSubfolders() async throws {
        for name in ["img10", "img2", "z圖片", ".hidden", "invisible", "Tool.app", "Photos.photoslibrary", "img2/inner"] { try makeFolder(name) }
        var invisible = file("invisible")
        var values = URLResourceValues()
        values.isHidden = true
        try invisible.setResourceValues(values)
        try write("x", to: "file.png")
        try FileManager.default.createSymbolicLink(at: file("link"), withDestinationURL: file("img2"))
        try FileManager.default.createSymbolicLink(at: file("link-file"), withDestinationURL: file("file.png"))
        try FileManager.default.createSymbolicLink(at: file("link-gone"), withDestinationURL: file("gone"))

        let folders = try await FolderBrowser.subfolders(of: directory)
        XCTAssertEqual(folders.map(\.name), ["img2", "img10", "link", "z圖片"])
        XCTAssertEqual(folders.first?.path, FolderListing.path(of: directory) + "/img2")
        let inner = try await FolderBrowser.subfolders(of: file("link"))
        XCTAssertEqual(inner.map(\.path), [FolderListing.path(of: directory) + "/link/inner"])
        let empty = try await FolderBrowser.subfolders(of: file("img10"))
        XCTAssertEqual(empty, [])
    }

    func testWorkspaceSkipsEmptyFiles() async throws {
        try write("x", to: "a.png")
        try write("", to: "copying.png")
        let items = try await WorkspaceListing.items(in: directory) { $0.hasSuffix(".png") }
        XCTAssertEqual(items.map(\.item.name), ["a.png"])
    }

    func testUnreadableFolders() async throws {
        try makeFolder("locked")
        try write("x", to: "file.png")
        let path = file("locked").path
        XCTAssertEqual(chmod(path, 0), 0)
        addTeardownBlock { chmod(path, 0o755) }
        for (name, reason) in [("gone", FolderAccessError.missing), ("file.png", .missing), ("locked", .permissionDenied)] {
            await assertThrows(reason, name) { _ = try await FolderBrowser.subfolders(of: file(name)) }
            await assertThrows(reason, name) { _ = try await WorkspaceListing.items(in: file(name)) { _ in true } }
        }
    }

    func testAncestors() async throws {
        let chain = await FolderBrowser.ancestors(of: file("gone/deeper"))
        let path = FolderListing.path(of: directory)
        XCTAssertEqual(chain.prefix(3).map(\.path), [path + "/gone/deeper", path + "/gone", path])
        XCTAssertEqual(chain.first?.name, "deeper")
        XCTAssertEqual(chain.last?.path, "/")
        XCTAssertNotEqual(chain.last?.name, "/", "最上層顯示磁碟名稱")
        for (child, parent) in zip(chain, chain.dropFirst()) {
            XCTAssertEqual((child.path as NSString).deletingLastPathComponent, parent.path)
        }
    }

    func testMissing() async throws {
        let a = try write("x", to: "a.png").path
        try makeFolder("locked")
        try write("x", to: "locked/b.png")
        let locked = file("locked").path
        XCTAssertEqual(chmod(locked, 0), 0)
        addTeardownBlock { chmod(locked, 0o755) }
        try FileManager.default.createSymbolicLink(at: file("broken"), withDestinationURL: file("gone"))
        let missing = await FileOperations.missing(
            among: [a, directory.path, file("gone").path, a + "/x", locked + "/b.png", file("broken").path])
        XCTAssertEqual(missing, [file("gone").path, a + "/x", file("broken").path], "沒有權限查看的不算不在")
    }

    // MARK: 工作空間的清單

    func testWorkspaceOrderIsNewestFirst() async throws {
        try makeFolder("inbox")
        // 建立與修改時間都和加入的順序相反，確認看的是加入的時間。
        for (index, name) in ["c.png", "a.png", "b.png"].enumerated() {
            let source = try write(name, to: name)
            let date = Date(timeIntervalSince1970: 1_500_000_000 - Double(index) * 1000)
            try FileManager.default.setAttributes([.modificationDate: date, .creationDate: date], ofItemAtPath: source.path)
            // 同磁碟的搬移也算剛加入。
            let outcome = try await FileTransfer.transfer(source, into: file("inbox"), mode: index == 1 ? .move : .copy)
            guard case .done = outcome else { return XCTFail("\(outcome)") }
        }
        try write("x", to: "inbox/notes.txt")
        try write("x", to: "inbox/.hidden.png")
        try makeFolder("inbox/folder.png")
        let items = try await WorkspaceListing.items(in: file("inbox")) { $0.hasSuffix(".png") }
        let dates = items.map(\.addedDate)
        guard Set(dates).count == 3 else { throw XCTSkip("這個磁碟的加入時間不夠細") }
        XCTAssertEqual(items.map(\.item.name), ["b.png", "a.png", "c.png"])
        XCTAssertEqual(items.first?.item.path, FolderListing.path(of: file("inbox")) + "/b.png")
        XCTAssertEqual(items.first?.item.fileSize, 5)
        XCTAssertEqual(items.last?.item.modificationDate, Date(timeIntervalSince1970: 1_500_000_000))
    }

    func testWorkspaceOrderWithTheSameDate() {
        func item(_ path: String, _ time: Double) -> WorkspaceItem {
            WorkspaceItem(item: FileItem(path: path, fileSize: 0, modificationDate: .distantPast),
                          addedDate: Date(timeIntervalSince1970: time))
        }
        let sorted = WorkspaceListing.sorted([item("/f/img10", 1), item("/f/z", 2), item("/f/img2", 1), item("/f/old", 0)])
        XCTAssertEqual(sorted.map(\.id), ["/f/z", "/f/img2", "/f/img10", "/f/old"])
    }
}
