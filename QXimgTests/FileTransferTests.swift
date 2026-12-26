import Synchronization
import XCTest

final class FileTransferTests: TemporaryFolderTestCase {
    private var inbox: URL { file("inbox") }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: false)
    }

    // MARK: 工具

    /// 丟進垃圾桶的檔案，測完清掉。測試檔名含 UUID，只會清到自己的。
    private func cleanUp(_ trashed: TrashedFile?) {
        guard let url = trashed?.trashed else { return }
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "垃圾桶裡還留著 \(url.path)")
        }
    }

    private func undo(_ receipt: TransferReceipt) async throws -> TrashedFile? {
        let trashed = try await FileTransfer.undo(receipt)
        cleanUp(trashed)
        return trashed
    }

    private func transfer(_ source: URL, into folder: URL? = nil, _ mode: TransferMode = .copy) async throws -> TransferOutcome {
        let outcome = try await FileTransfer.transfer(source, into: folder ?? inbox, mode: mode)
        if case .done(let receipt) = outcome { cleanUp(receipt.trashedOriginal) }
        return outcome
    }

    private func done(_ outcome: TransferOutcome, file: StaticString = #filePath, line: UInt = #line) throws -> TransferReceipt {
        guard case .done(let receipt) = outcome else {
            XCTFail("\(outcome)", file: file, line: line)
            throw CancellationError()
        }
        return receipt
    }

    /// 資料夾裡的所有東西，包含隱藏檔與 `._` 檔（`FileManager` 不會列出後者）。系統自己建立的不算。
    private func everything(in folder: URL) -> [String] {
        guard let directory = opendir(folder.path) else { return ["讀不到"] }
        defer { closedir(directory) }
        var names: [String] = []
        while let entry = readdir(directory) {
            names.append(withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(NAME_MAX) + 1) { String(cString: $0) }
            })
        }
        return names.filter { ![".", "..", ".Trashes", "._.Trashes", ".fseventsd", ".Spotlight-V100"].contains($0) }.sorted()
    }

    private func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
    private func uniqueName() -> String { "qximg-test-\(UUID().uuidString).png" }

    /// 超過一個讀寫區塊的內容。
    private func writeLarge(_ name: String, megabytes: Int = 3, seed: UInt8 = 1) throws -> URL {
        var data = Data(repeating: seed, count: megabytes << 20)
        for index in stride(from: 0, to: data.count, by: 4099) { data[index] = UInt8(truncatingIfNeeded: index / 4099) }
        try data.write(to: file(name))
        return file(name)
    }

    private func modified(_ url: URL) throws -> Date {
        try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date)
    }

    // MARK: 複製

    func testCopyKeepsBytesAndModificationDate() async throws {
        let source = try writeLarge("a.png")
        let date = Date(timeIntervalSince1970: 1_500_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: source.path)
        XCTAssertEqual(setxattr(source.path, "com.hotsteed.test", "tag", 3, 0, 0), 0)
        for clone in [true, false] {
            let folder = file("clone-\(clone)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let steps = Mutex<Int>(0)
            let receipt = try await FileTransfer.$allowsClone.withValue(clone) {
                try await FileTransfer.$onStep.withValue({ if case .copying = $0 { steps.withLock { $0 += 1 } } }) {
                    try done(await transfer(source, into: folder))
                }
            }
            XCTAssertEqual(steps.withLock { $0 }, clone ? 0 : 3, "clone 不逐塊寫入")
            XCTAssertEqual(receipt.result.path, FolderListing.path(of: folder) + "/a.png")
            XCTAssertEqual(receipt.original, source)
            XCTAssertEqual(try Data(contentsOf: receipt.result), try Data(contentsOf: source))
            XCTAssertEqual(try modified(receipt.result), date)
            XCTAssertEqual(getxattr(receipt.result.path, "com.hotsteed.test", nil, 0, 0, 0), 3)
            XCTAssertEqual(everything(in: folder), ["a.png"])
        }
    }

    func testNameCollisions() async throws {
        let source = try write("one", to: "a.png")
        let first = try done(await transfer(source)).result
        let again = try await transfer(source)
        XCTAssertEqual(again, .alreadyInFolder(first))

        // 大小相同、內容不同。
        let other = try write("two", to: "other/a.png")
        let second = try done(await transfer(other)).result
        XCTAssertEqual(second.lastPathComponent, "a-2.png")
        let otherAgain = try await transfer(other)
        XCTAssertEqual(otherAgain, .alreadyInFolder(second))
        let third = try done(await transfer(write("three", to: "third/a.png"))).result
        XCTAssertEqual(third.lastPathComponent, "a-3.png")
        XCTAssertEqual([first, second, third].map(text), ["one", "two", "three"])
        XCTAssertEqual(everything(in: inbox), ["a-2.png", "a-3.png", "a.png"])
    }

    func testOddNamesOccupyingThePlace() async throws {
        // 資料夾、連結、斷掉的連結都算有人用；連結的內容相同也不算一份複本。
        let source = try write("x", to: "a.png")
        try FileManager.default.createDirectory(at: file("inbox/a.png"), withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: file("inbox/a-2.png"), withDestinationURL: source)
        try FileManager.default.createSymbolicLink(atPath: file("inbox/a-3.png").path, withDestinationPath: "gone")
        let receipt = try done(await transfer(source))
        XCTAssertEqual(receipt.result.lastPathComponent, "a-4.png")

        for name in ["noext", "a.tar.gz", "尾巴.", ".hidden"] {
            _ = try done(await transfer(write("1", to: name)))
            _ = try done(await transfer(write("2", to: "odd/" + name)))
            XCTAssertEqual(contents("inbox/" + name), "1")
        }
        XCTAssertEqual(contents("inbox/noext-2"), "2")
        XCTAssertEqual(contents("inbox/a.tar-2.gz"), "2")
        XCTAssertEqual(contents("inbox/尾巴.-2"), "2")
        XCTAssertEqual(contents("inbox/.hidden-2"), "2")
    }

    func testExistingFileIsReportedWithItsNameOnDisk() async throws {
        try write("x", to: "inbox/Photo.PNG")
        let outcome = try await transfer(write("x", to: "photo.png"))
        guard pathconf(directory.path, _PC_CASE_SENSITIVE) == 0 else { throw XCTSkip("磁碟分大小寫") }
        XCTAssertEqual(outcome, .alreadyInFolder(URL(fileURLWithPath: FolderListing.path(of: inbox) + "/Photo.PNG")))
    }

    func testSourceInsideTheFolder() async throws {
        let source = try write("x", to: "inbox/a.png")
        // 同一個資料夾的另一種寫法。
        try FileManager.default.createSymbolicLink(at: file("link"), withDestinationURL: inbox)
        for mode in [TransferMode.copy, .move] {
            let direct = try await transfer(source, mode)
            let throughLink = try await transfer(source, into: file("link"), mode)
            XCTAssertEqual(direct, .sourceIsInFolder)
            XCTAssertEqual(throughLink, .sourceIsInFolder)
        }
        XCTAssertEqual(everything(in: inbox), ["a.png"])
    }

    func testErrors() async throws {
        let source = try write("x", to: "a.png")
        for mode in [TransferMode.copy, .move] {
            await assertThrows(FileOperationError.sourceMissing) { _ = try await transfer(file("gone.png"), mode) }
            await assertThrows(FileOperationError.destinationFolderMissing) { _ = try await transfer(source, into: file("gone"), mode) }
            await assertThrows(FileOperationError.destinationFolderMissing) { _ = try await transfer(source, into: source, mode) }
            await assertThrows(FileOperationError.system(EISDIR)) { _ = try await transfer(inbox, into: directory.appendingPathComponent("inbox"), mode) }
        }
        XCTAssertEqual(contents("a.png"), "x")
        XCTAssertEqual(everything(in: inbox), [])
    }

    func testNameTooLongOnceNumbered() async throws {
        let name = String(repeating: "x", count: 251) + ".png"
        try write("1", to: "inbox/" + name)
        for mode in [TransferMode.copy, .move] {
            await assertThrows(FileOperationError.nameTooLong) { _ = try await transfer(write("2", to: name), mode) }
        }
        XCTAssertEqual(everything(in: inbox), [name])
        XCTAssertEqual(contents("inbox/" + name), "1")
        XCTAssertEqual(contents(name), "2")
    }

    func testReadOnlyFolder() async throws {
        let source = try write("x", to: "a.png")
        let path = inbox.path
        XCTAssertEqual(chmod(path, 0o555), 0)
        addTeardownBlock { chmod(path, 0o755) }
        for mode in [TransferMode.copy, .move] {
            await assertThrows(FileOperationError.permissionDenied) { _ = try await transfer(source, mode) }
        }
        XCTAssertEqual(everything(in: inbox), [])
        XCTAssertEqual(contents("a.png"), "x")
    }

    func testLockedSource() async throws {
        let source = try write("x", to: "a.png")
        let path = source.path
        XCTAssertEqual(chflags(path, UInt32(UF_IMMUTABLE)), 0)
        addTeardownBlock { chflags(path, 0) }
        for clone in [true, false] {
            try await FileTransfer.$allowsClone.withValue(clone) {
                let receipt = try done(await transfer(source))
                // 複本沒有鎖住，之後才能改名與還原。
                try FileManager.default.removeItem(at: receipt.result)
            }
        }
        await assertThrows(FileOperationError.permissionDenied) { _ = try await transfer(source, .move) }
        XCTAssertEqual(everything(in: inbox), [])
        XCTAssertEqual(contents("a.png"), "x")
    }

    // MARK: 失敗與中途的變化

    func testFailureMidwayLeavesNothing() async throws {
        let source = try writeLarge("a.png")
        let folder = inbox
        await FileTransfer.$allowsClone.withValue(false) {
            await FileTransfer.$onStep.withValue({ step in
                guard case .copying(let temporary, let bytes) = step, bytes > 1 << 20 else { return }
                // 這時候最終的名稱還沒出現，暫存檔是隱藏的。
                XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [temporary.lastPathComponent])
                XCTAssertTrue(temporary.lastPathComponent.hasPrefix("."))
                throw FileOperationError.diskFull
            }) {
                await assertThrows(FileOperationError.diskFull) { _ = try await transfer(source) }
            }
        }
        XCTAssertEqual(everything(in: inbox), [])
    }

    func testCancelMidway() async throws {
        let first = try write("first", to: "first.png"), large = try writeLarge("a.png"), last = try write("last", to: "last.png")
        let folder = inbox
        let results = await FileTransfer.$allowsClone.withValue(false) {
            await FileTransfer.$onStep.withValue({ step in
                if case .copying(_, let bytes) = step, bytes == 1 << 20 { withUnsafeCurrentTask { $0?.cancel() } }
            }) {
                await Task { await FileTransfer.transfer([first, large, last], into: folder, mode: .copy) }.value
            }
        }
        XCTAssertEqual(results.map(\.source), [first, large, last])
        XCTAssertNotNil(results[0].receipt)
        XCTAssertEqual(results[1].result, .cancelled)
        XCTAssertEqual(results[2].result, .cancelled)
        XCTAssertEqual(everything(in: inbox), ["first.png"])
        XCTAssertNotNil(contents("last.png"))
    }

    func testSourceChangedWhileCopying() async throws {
        let source = try writeLarge("a.png")
        await FileTransfer.$allowsClone.withValue(false) {
            await FileTransfer.$onStep.withValue({ step in
                guard case .copying(_, let bytes) = step, bytes == 1 << 20 else { return }
                let handle = try FileHandle(forWritingTo: source)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data("more".utf8))
                try handle.close()
            }) {
                await assertThrows(FileOperationError.sourceChanged) { _ = try await transfer(source) }
            }
        }
        XCTAssertEqual(everything(in: inbox), [])
    }

    func testFolderDisappearsWhileCopying() async throws {
        let source = try writeLarge("a.png")
        let folder = inbox
        await FileTransfer.$onStep.withValue({ step in
            if case .publishing = step { try FileManager.default.removeItem(at: folder) }
        }) {
            await assertThrows(FileOperationError.destinationFolderMissing) { _ = try await transfer(source) }
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    /// 複製好、正要換成最終名稱時，別人先放了同名的檔案。
    func testNameTakenAtTheLastMoment() async throws {
        for mode in [TransferMode.copy, .move] {
            let source = try write("mine", to: "a.png")
            let receipt = try await FileTransfer.$onStep.withValue({ step in
                if case .publishing(let url) = step, url.lastPathComponent == "a.png" { try Data("theirs".utf8).write(to: url) }
            }) { try done(await transfer(source, mode)) }
            XCTAssertEqual(receipt.result.lastPathComponent, "a-2.png")
            XCTAssertEqual(contents("inbox/a.png"), "theirs")
            XCTAssertEqual(contents("inbox/a-2.png"), "mine")
            XCTAssertEqual(everything(in: inbox), ["a-2.png", "a.png"])
            for name in ["a.png", "a-2.png"] { try FileManager.default.removeItem(at: file("inbox/" + name)) }

            // 先放的內容相同：不留第二份，搬移時原檔不動。
            let same = try write("mine", to: "a.png")
            let outcome = try await FileTransfer.$onStep.withValue({ step in
                if case .publishing(let url) = step { try Data("mine".utf8).write(to: url) }
            }) { try await transfer(same, mode) }
            guard case .alreadyInFolder = outcome else { return XCTFail("\(outcome)") }
            XCTAssertEqual(everything(in: inbox), ["a.png"])
            XCTAssertEqual(contents("a.png"), "mine")
            try FileManager.default.removeItem(at: file("inbox/a.png"))
        }
    }

    func testConcurrentCopiesWithTheSameName() async throws {
        for clone in [true, false] {
            let folder = file("race-\(clone)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let sources = try (0..<20).map { try write("content \($0)", to: "source-\($0)/a.png") }
            let results = try await withThrowingTaskGroup(of: URL?.self) { group in
                for source in sources {
                    group.addTask {
                        try await FileTransfer.$allowsClone.withValue(clone) {
                            guard case .done(let receipt) = try await FileTransfer.transfer(source, into: folder, mode: .copy),
                                  try Data(contentsOf: receipt.result) == Data(contentsOf: source) else { return nil }
                            return receipt.result
                        }
                    }
                }
                return try await group.reduce(into: [URL?]()) { $0.append($1) }.compactMap { $0 }
            }
            XCTAssertEqual(Set(results).count, 20)
            let names = everything(in: folder)
            XCTAssertEqual(Set(names), Set(["a.png"] + (2...20).map { "a-\($0).png" }))
            XCTAssertEqual(Set(names.compactMap { text(folder.appendingPathComponent($0)) }), Set((0..<20).map { "content \($0)" }))
            for (index, source) in sources.enumerated() { XCTAssertEqual(text(source), "content \(index)") }
        }
    }

    // MARK: 搬移

    func testMoveAndUndo() async throws {
        let source = try write("x", to: "from/a.png")
        try write("other", to: "inbox/a.png")
        let receipt = try done(await transfer(source, .move))
        XCTAssertEqual(receipt.result.lastPathComponent, "a-2.png")
        XCTAssertNil(receipt.trashedOriginal, "同磁碟直接搬")
        XCTAssertEqual(contents("inbox/a-2.png"), "x")
        XCTAssertEqual(everything(in: file("from")), [])

        // 原位被佔用。
        try write("new", to: "from/a.png")
        await assertThrows(FileOperationError.destinationExists) { _ = try await undo(receipt) }
        XCTAssertEqual(contents("from/a.png"), "new")
        XCTAssertEqual(contents("inbox/a-2.png"), "x")

        try FileManager.default.removeItem(at: source)
        let trashed = try await undo(receipt)
        XCTAssertNil(trashed)
        XCTAssertEqual(contents("from/a.png"), "x")
        XCTAssertEqual(everything(in: inbox), ["a.png"])

        // 重做，然後原本的資料夾不見了。
        let redone = try done(await transfer(receipt.original, into: receipt.folder, receipt.mode))
        XCTAssertEqual(redone, receipt)
        try FileManager.default.removeItem(at: file("from"))
        await assertThrows(FileOperationError.destinationFolderMissing) { _ = try await undo(redone) }
        XCTAssertEqual(contents("inbox/a-2.png"), "x")
    }

    func testMoveWhenAlreadyInFolderKeepsTheOriginal() async throws {
        let source = try write("x", to: "a.png")
        try write("x", to: "inbox/a.png")
        let outcome = try await transfer(source, .move)
        guard case .alreadyInFolder = outcome else { return XCTFail("\(outcome)") }
        XCTAssertEqual(contents("a.png"), "x")
        XCTAssertEqual(everything(in: inbox), ["a.png"])
    }

    /// 相對路徑的連結直接搬過去會斷掉，所以搬的是內容。
    func testMoveSymbolicLink() async throws {
        let name = uniqueName()
        try write("target", to: "target.png")
        try FileManager.default.createSymbolicLink(atPath: file(name).path, withDestinationPath: "target.png")
        let receipt = try done(await transfer(file(name), .move))
        XCTAssertTrue(receipt.originalIsLink)
        XCTAssertFalse(FileNaming.isTaken(file(name)))
        XCTAssertEqual(contents("target.png"), "target", "連結指向的檔案不動")
        XCTAssertEqual(contents("inbox/" + name), "target")

        try write("new", to: name)
        await assertThrows(FileOperationError.destinationExists) { _ = try await undo(receipt) }
        XCTAssertEqual(contents("inbox/" + name), "target")
        try FileManager.default.removeItem(at: file(name))

        _ = try await undo(receipt)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: file(name).path), "target.png")
        XCTAssertEqual(everything(in: inbox), [])
    }

    // MARK: 還原複製與一批

    func testUndoCopy() async throws {
        let source = try write("x", to: uniqueName())
        let receipt = try done(await transfer(source))
        let trashed = try await undo(receipt)
        XCTAssertEqual(try text(XCTUnwrap(trashed).trashed), "x")
        XCTAssertEqual(everything(in: inbox), [])
        XCTAssertEqual(text(source), "x")
        await assertThrows(FileOperationError.sourceMissing) { _ = try await undo(receipt) }
    }

    func testBatch() async throws {
        let a = try write("a", to: uniqueName()), b = try write("b", to: uniqueName()), c = try write("c", to: uniqueName())
        try write("b", to: "inbox/" + b.lastPathComponent)
        let gone = file("gone.png")
        let results = await FileTransfer.transfer([a, gone, b, c], into: inbox, mode: .copy)
        XCTAssertEqual(results.map(\.source), [a, gone, b, c])
        XCTAssertEqual(results[1].result, .failure(.sourceMissing))
        guard case .success(.alreadyInFolder) = results[2].result else { return XCTFail("\(results[2])") }
        let receipts = results.compactMap(\.receipt)
        XCTAssertEqual(receipts.map(\.original), [a, c])

        // 其中一個已經被別人拿走，另一個照常還原。
        try FileManager.default.removeItem(at: receipts[0].result)
        let undone = await FileTransfer.undo(receipts)
        XCTAssertEqual(undone.map(\.receipt), receipts)
        XCTAssertEqual(undone[0].result, .failure(.sourceMissing))
        guard case .success(let trashed?) = undone[1].result else { return XCTFail("\(undone[1])") }
        cleanUp(trashed)
        XCTAssertEqual(everything(in: inbox), [b.lastPathComponent], "本來就在的那一個不動")
        XCTAssertEqual([a, b, c].map(text), ["a", "b", "c"])
    }

    func testExistingCopy() async throws {
        let source = try write("x", to: "a.png")
        let before = try await FileTransfer.existingCopy(of: source, in: inbox)
        XCTAssertNil(before)
        let receipt = try done(await transfer(source))
        let after = try await FileTransfer.existingCopy(of: source, in: inbox)
        let itself = try await FileTransfer.existingCopy(of: receipt.result, in: inbox)
        XCTAssertEqual(after, receipt.result)
        XCTAssertEqual(itself, receipt.result)
        XCTAssertEqual(everything(in: inbox), ["a.png"])
    }

    // MARK: 跨磁碟

    private static func hdiutil(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        guard (try? process.run()) != nil else { return false }
        if finished.wait(timeout: .now() + 60) == .timedOut {
            process.terminate()
            return false
        }
        return process.terminationStatus == 0
    }

    /// 建立並掛載一個小磁碟，測完卸載。映像檔在暫存資料夾裡，跟著一起刪除。
    private func mountVolume(_ fileSystem: String) throws -> URL {
        let image = file("volume.dmg"), mountPoint = file("volume")
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: false)
        guard Self.hdiutil(["create", "-size", "24m", "-fs", fileSystem, "-volname", "QXimgTest", image.path]) else {
            throw XCTSkip("無法建立 \(fileSystem) 映像檔")
        }
        let outside: String = directory.path
        addTeardownBlock {
            var info = stat(), parent = stat()
            stat(mountPoint.path, &info)
            stat(outside, &parent)
            guard info.st_dev != parent.st_dev else { return }
            XCTAssertTrue(Self.hdiutil(["detach", mountPoint.path]) || Self.hdiutil(["detach", "-force", mountPoint.path]), "映像檔沒有卸載")
        }
        guard Self.hdiutil(["attach", "-nobrowse", "-noautoopen", "-mountpoint", mountPoint.path, image.path]) else {
            throw XCTSkip("無法掛載 \(fileSystem) 映像檔")
        }
        return mountPoint
    }

    func testAcrossVolumesAPFS() async throws { try await checkAcrossVolumes("APFS") }
    func testAcrossVolumesExFAT() async throws { try await checkAcrossVolumes("ExFAT") }

    private func checkAcrossVolumes(_ fileSystem: String) async throws {
        let volume = try mountVolume(fileSystem)
        let name = uniqueName()
        let source = try writeLarge(name)
        let data = try Data(contentsOf: source)
        XCTAssertEqual(setxattr(source.path, "com.hotsteed.test", "tag", 3, 0, 0), 0)
        let date = Date(timeIntervalSince1970: 1_500_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: source.path)

        // 複製與撞名。
        let copy = try done(await transfer(source, into: volume))
        XCTAssertEqual(try Data(contentsOf: copy.result), data)
        XCTAssertEqual(try modified(copy.result), date)
        let copiedAgain = try await transfer(source, into: volume, .move)
        XCTAssertEqual(copiedAgain, .alreadyInFolder(copy.result))
        XCTAssertTrue(FileNaming.isTaken(source))
        _ = try await undo(copy)
        XCTAssertEqual(everything(in: volume), [], "\(fileSystem) 沒有留下附加資料的檔案")

        // 取消、丟不進垃圾桶：原檔還在，目的地是乾淨的。
        await FileTransfer.$onStep.withValue({ step in
            if case .copying = step { withUnsafeCurrentTask { $0?.cancel() } }
        }) {
            let result = await Task { await FileTransfer.transfer([source], into: volume, mode: .move) }.value
            XCTAssertEqual(result.map(\.result), [.cancelled])
        }
        XCTAssertEqual(everything(in: volume), [])
        await FileTransfer.$onStep.withValue({ if case .trashing = $0 { throw FileOperationError.permissionDenied } }) {
            await assertThrows(FileOperationError.permissionDenied) { _ = try await transfer(source, into: volume, .move) }
        }
        XCTAssertEqual(everything(in: volume), [])
        XCTAssertEqual(try Data(contentsOf: source), data)

        // 複製途中原檔被改寫：不丟原檔。
        await FileTransfer.$onStep.withValue({ step in
            if case .copying(_, let bytes) = step, bytes == 1 << 20 { utimes(source.path, nil) }
        }) {
            await assertThrows(FileOperationError.sourceChanged) { _ = try await transfer(source, into: volume, .move) }
        }
        XCTAssertEqual(everything(in: volume), [])
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: source.path)

        // 搬移。
        let receipt = try done(await transfer(source, into: volume, .move))
        XCTAssertFalse(FileNaming.isTaken(source))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(receipt.trashedOriginal).trashed), data, "原檔在垃圾桶")
        XCTAssertEqual(try Data(contentsOf: receipt.result), data)
        XCTAssertEqual(try modified(receipt.result), date)

        // 同一個磁碟裡的搬移與撞名（exFAT 走另一條路）。
        let sub = volume.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
        try Data("other".utf8).write(to: sub.appendingPathComponent(name))
        let inner = try done(await transfer(receipt.result, into: sub, .move))
        XCTAssertNil(inner.trashedOriginal)
        XCTAssertEqual(text(sub.appendingPathComponent(name)), "other")
        let innerTrash = try await undo(inner)
        XCTAssertNil(innerTrash)
        XCTAssertEqual(try Data(contentsOf: receipt.result), data)

        // 還原：原位被佔用，然後成功。
        try write("new", to: name)
        await assertThrows(FileOperationError.destinationExists) { _ = try await undo(receipt) }
        XCTAssertEqual(contents(name), "new")
        XCTAssertEqual(try Data(contentsOf: receipt.result), data)
        try FileManager.default.removeItem(at: source)
        let trashed = try await undo(receipt)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(trashed).trashed), data)
        XCTAssertFalse(FileNaming.isTaken(receipt.result))
        XCTAssertEqual(try Data(contentsOf: source), data)
        XCTAssertEqual(try modified(source), date)
        XCTAssertFalse(try names().contains { $0.hasPrefix(".") }, "原本的資料夾沒有留下暫存檔")

        // 真的把磁碟寫滿。
        let huge = try writeLarge("huge.png", megabytes: 40)
        for mode in [TransferMode.copy, .move] {
            await assertThrows(FileOperationError.diskFull) { _ = try await transfer(huge, into: volume, mode) }
        }
        // `._sub` 是系統替測試建立的資料夾存的附加資料。
        XCTAssertEqual(everything(in: volume).filter { $0 != "._sub" }, ["sub"])
        XCTAssertTrue(FileNaming.isTaken(huge))

        // 兩個同時搶同一個名稱。
        let one = try write("one", to: "1/same.png"), two = try write("two", to: "2/same.png")
        async let first = FileTransfer.transfer(one, into: sub, mode: .copy)
        async let second = FileTransfer.transfer(two, into: sub, mode: .copy)
        let outcomes = try await [first, second]
        XCTAssertEqual(Set(try outcomes.map { try done($0).result.lastPathComponent }), ["same.png", "same-2.png"])
        XCTAssertEqual(try outcomes.map { text(try done($0).result) }, ["one", "two"])
    }
}
