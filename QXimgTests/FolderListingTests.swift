import XCTest

final class FolderListingTests: TemporaryFolderTestCase {
    private let isImage: FolderListing.NameFilter = ImageFormat.canOpen
    private let naming = ["a b.png", "broken.jpg", "IMG_0003.JPG", "img1.png", "img2.png", "img10.png", "圖片 一.png"]

    private func touch(_ names: String...) throws { for name in names { try write(name, to: name) } }

    private func open(_ urls: [URL]) async -> (request: OpenRequest, result: OpenRequest.Result) {
        let request = await OpenRequest.prepare(urls, isImage: isImage)
        return (request, await request.resolve())
    }

    // MARK: 列資料夾

    func testListsOnlyImagesInNaturalOrder() async throws {
        let folder = TestSamples.url("naming")
        let items = try await FolderListing.images(in: folder, isImage: isImage)
        XCTAssertEqual(Set(items.map(\.name)), Set(naming))
        XCTAssertEqual(items.count, naming.count)
        XCTAssertEqual(items.map(\.name).filter { $0.hasPrefix("img") }, ["img1.png", "img2.png", "img10.png"])
        for item in items {
            XCTAssertEqual(item.path, folder.standardizedFileURL.path + "/" + item.name)
            let values = try item.url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            XCTAssertEqual(item.fileSize, values.fileSize)
            XCTAssertEqual(item.modificationDate, values.contentModificationDate)
        }
    }

    func testSkipsHiddenAttributeAndFollowsLinks() async throws {
        try touch("a.png", "b.png", "target.png")
        try FileManager.default.createDirectory(at: file("sub.png"), withIntermediateDirectories: false)
        var hidden = file("b.png"), values = URLResourceValues()
        values.isHidden = true
        try hidden.setResourceValues(values)
        for (link, target) in [("link.png", "target.png"), ("gone.png", "nothing.png"), ("folder.png", "sub.png")] {
            try FileManager.default.createSymbolicLink(at: file(link), withDestinationURL: file(target))
        }
        let items = try await FolderListing.images(in: directory, isImage: isImage)
        XCTAssertEqual(items.map(\.name), ["a.png", "link.png", "target.png"])
        XCTAssertEqual(items[1].fileSize, "target.png".utf8.count, "連結的大小看它指向的檔案")
    }

    func testInsertionIndexMatchesSorting() {
        let names = ["img10.png", "b.png", "圖片 一.png", "a b.png", "img2.png", "IMG_0003.JPG", "img1.png", "Z.png"]
        func item(_ name: String) -> FileItem { FileItem(path: "/f/" + name, fileSize: 0, modificationDate: .distantPast) }
        var items: [FileItem] = []
        for name in names { items.insert(item(name), at: FolderListing.insertionIndex(of: item(name), in: items)) }
        XCTAssertEqual(items, FolderListing.sorted(names.map(item)))
    }

    func testMergingAndReadingItems() async throws {
        try touch("img1.png", "img10.png", "img2.png")
        let paths = ["img10.png", "img2.png", "gone.png"].map { FolderListing.path(of: file($0)) }
        let found = await FolderListing.items(at: paths)
        XCTAssertEqual(Set(found.keys), Set(paths.prefix(2)))
        XCTAssertEqual(found[paths[0]]?.fileSize, 9)
        let one = try XCTUnwrap(FolderListing.item(at: file("img1.png")))
        let merged = await FolderListing.merged([one], adding: paths.compactMap { found[$0] })
        XCTAssertEqual(merged.map(\.name), ["img1.png", "img2.png", "img10.png"])
    }

    func testTenThousandFilesWithinOneSecond() async throws {
        for index in 0..<10_000 {
            let descriptor = Darwin.open(file("IMG_\(index).jpg").path, O_CREAT | O_WRONLY, 0o644)
            XCTAssertGreaterThanOrEqual(descriptor, 0)
            close(descriptor)
        }
        let clock = ContinuousClock()
        var items: [FileItem] = []
        let elapsed = try await clock.measure { items = try await FolderListing.images(in: directory, isImage: isImage) }
        XCTAssertEqual(items.count, 10_000)
        XCTAssertEqual(items.last?.name, "IMG_9999.jpg")
        XCTAssertLessThan(elapsed, .seconds(1))
        print("列出 1 萬個檔案：\(elapsed)")
    }

    // MARK: 開啟要求

    func testOneImageOpensItsFolder() async throws {
        let url = TestSamples.url("naming/img2.png")
        let (request, result) = await open([url])
        XCTAssertEqual(request.immediate?.name, "img2.png", "不必等列完就知道要顯示哪一張")
        let list = try XCTUnwrap(result.list)
        XCTAssertEqual(list.items.count, 7)
        XCTAssertEqual(list.index.map { list.items[$0] }, request.immediate)
        XCTAssertEqual(list.source, .folder(url.deletingLastPathComponent().standardizedFileURL, pinned: nil))
        XCTAssertEqual(result.rejected, [])
    }

    func testSeveralImagesOpenOnlyThose() async throws {
        let (request, result) = await open(["img10.png", "a b.png", "img2.png", "img10.png"].map { TestSamples.url("naming/" + $0) })
        XCTAssertNil(request.immediate)
        XCTAssertEqual(result.list?.items.map(\.name), ["a b.png", "img2.png", "img10.png"], "排序並去除重複")
        XCTAssertEqual(result.list?.index, 0)
        XCTAssertEqual(result.list?.source, .files)
    }

    func testOneFolder() async throws {
        let folder = TestSamples.url("naming")
        let (request, result) = await open([folder])
        XCTAssertNil(request.immediate)
        XCTAssertEqual(result.list?.items.count, 7)
        XCTAssertEqual(result.list?.index, 0)
        guard case .folder(let source, nil) = result.list?.source else { return XCTFail("\(result)") }
        XCTAssertEqual(source.path, folder.standardizedFileURL.path)

        let empty = await open([TestSamples.url("naming/album.jpg")]).result
        XCTAssertEqual(empty.list?.items, [], "名稱像圖片的空資料夾當成資料夾")
        XCTAssertNil(try XCTUnwrap(empty.list).index)
    }

    func testFoldersAndFilesAreMerged() async throws {
        let (_, result) = await open([TestSamples.url("naming/nested"), TestSamples.url("naming/img1.png"),
                                      TestSamples.url("naming"), TestSamples.url("basic/small_64x48.png")])
        let list = try XCTUnwrap(result.list)
        XCTAssertEqual(Set(list.items.map(\.name)), Set(naming + ["inner.png", "small_64x48.png"]))
        XCTAssertEqual(list.items.count, 9, "img1.png 只出現一次")
        XCTAssertEqual(list.items, FolderListing.sorted(list.items))
        XCTAssertEqual(list.index, 0)
        XCTAssertEqual(list.source, .files)
    }

    func testUnsupportedFilesAreRejected() async throws {
        let bad = [TestSamples.url("naming/notes.txt"), TestSamples.url("naming/沒有.png"), URL(string: "https://example.com/a.png")!]
        let (request, result) = await open(bad)
        XCTAssertNil(request.immediate)
        XCTAssertNil(result.list, "清單維持不變")
        XCTAssertEqual(result.rejected, bad)

        let mixed = await open([bad[0], TestSamples.url("naming/img1.png")])
        XCTAssertEqual(mixed.request.immediate?.name, "img1.png", "其餘的照常打開")
        XCTAssertEqual(mixed.result.rejected, [bad[0]])
    }

    func testUnreadableFolderIsRejected() async throws {
        try FileManager.default.createDirectory(at: file("locked"), withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0])
        // 不改回來的話，結束時刪不掉這個資料夾。
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file("locked").path) }
        let result = await open([file("locked")]).result
        XCTAssertNil(result.list)
        XCTAssertEqual(result.rejected.map(\.lastPathComponent), ["locked"])
    }

    func testOpeningHiddenFileKeepsItInTheList() async throws {
        let (_, result) = await open([TestSamples.url("naming/.hidden.png")])
        let list = try XCTUnwrap(result.list)
        XCTAssertEqual(list.items.count, 8)
        XCTAssertEqual(list.index.map { list.items[$0].name }, ".hidden.png")
        guard case .folder(let folder, let pinned) = list.source else { return XCTFail("\(list.source)") }
        let again = try await FolderListing.images(in: folder, pinned: pinned, isImage: isImage)
        XCTAssertEqual(again, list.items, "重新列一次也還在")
    }

    func testFolderReachedThroughLink() async throws {
        try write("x", to: "real/a.png")
        try FileManager.default.createSymbolicLink(at: file("link"), withDestinationURL: file("real"))
        let result = await open([file("link")]).result
        XCTAssertEqual(result.list?.items.map(\.name), ["a.png"])
    }

    /// 檔名用組合字或分解字寫，都是同一個檔案。
    func testUnicodeNormalizationMatches() async throws {
        try touch("cafe\u{301}.png", "b.png")
        let result = await open([file("caf\u{e9}.png")]).result
        XCTAssertEqual(result.list?.items.count, 2)
        XCTAssertEqual(result.list?.index, 1)
        XCTAssertEqual(result.list?.source, .folder(directory.standardizedFileURL, pinned: nil))
    }
}

final class ListReconcilerTests: XCTestCase {
    private func items(_ names: String, size: Int = 1) -> [FileItem] {
        names.map { FileItem(path: "/f/\($0)", fileSize: size, modificationDate: .distantPast) }
    }

    private func reconcile(_ old: String, _ current: Int?, _ new: String) -> ListReconciler.Outcome {
        ListReconciler.reconcile(old: items(old), current: current, new: items(new))
    }

    func testCurrentStays() {
        XCTAssertEqual(reconcile("bcd", 1, "abcd"), .unchanged(index: 2), "前面新增")
        XCTAssertEqual(reconcile("abcd", 2, "cd"), .unchanged(index: 0), "前面刪除")
        XCTAssertEqual(reconcile("abc", 1, "abcd"), .unchanged(index: 1), "後面新增")
    }

    func testCurrentDeleted() {
        XCTAssertEqual(reconcile("abcd", 1, "acd"), .replaced(index: 1), "顯示下一張")
        XCTAssertEqual(reconcile("abcd", 1, "ad"), .replaced(index: 1), "下一張也不在了，再往後")
        XCTAssertEqual(reconcile("abcd", 3, "abc"), .replaced(index: 2), "沒有下一張就上一張")
        XCTAssertEqual(reconcile("bd", 0, "acd"), .replaced(index: 2), "同時有新增時，仍是原本的下一張")
    }

    func testCurrentRewritten() {
        var new = items("abc")
        new[1] = items("b", size: 2)[0]
        XCTAssertEqual(ListReconciler.reconcile(old: items("abc"), current: 1, new: new), .modified(index: 1))
        XCTAssertEqual(ListReconciler.reconcile(old: items("abc"), current: 0, new: new), .unchanged(index: 0), "改的是別張")
    }

    func testEmptyAndMissing() {
        XCTAssertEqual(reconcile("abc", 1, ""), .empty)
        XCTAssertEqual(reconcile("", nil, "ab"), .replaced(index: 0), "本來是空的")
        XCTAssertEqual(reconcile("abc", 2, "xy"), .replaced(index: 1), "全部換掉")
        XCTAssertNil(ListReconciler.Outcome.empty.index)
    }

    /// 外部改名等於刪除加新增：換到下一張，不跟著新名稱。
    func testCurrentRenamed() {
        XCTAssertEqual(reconcile("abcd", 1, "acdz"), .replaced(index: 1))
        var old = items("abcd")
        old[1] = items("z")[0]
        XCTAssertEqual(ListReconciler.reconcile(old: old, current: 1, new: items("acdz")), .unchanged(index: 3),
                       "App 自己改名時先換掉路徑，就會跟著")
    }
}
