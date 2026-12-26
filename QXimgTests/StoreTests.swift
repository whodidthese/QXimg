import XCTest

final class HistoryStoreTests: TemporaryFolderTestCase {
    private var json: URL { file("support/history.json") }

    @MainActor private func makeStore(saveDelay: Duration = .seconds(3600)) async -> HistoryStore {
        let store = HistoryStore(directory: file("support"), saveDelay: saveDelay)
        await store.waitUntilLoaded()
        return store
    }

    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/f/" + name) }

    @MainActor func testRecordRemoveClear() async throws {
        let store = await makeStore()
        store.record(url("a"), isFolder: false)
        store.record(url("b"), isFolder: true)
        store.record(url("c"), isFolder: false)
        store.record(url("a"), isFolder: false, at: Date(timeIntervalSince1970: 5))
        XCTAssertEqual(store.entries.map(\.path), ["/f/a", "/f/c", "/f/b"])
        XCTAssertEqual(store.entries[0].openedAt, Date(timeIntervalSince1970: 5))
        XCTAssertEqual(store.entries.map(\.isFolder), [false, false, true])
        store.remove(store.entries[1])
        XCTAssertEqual(store.entries.map(\.name), ["a", "b"])
        store.clear()
        XCTAssertEqual(store.entries, [])
    }

    @MainActor func testLimitAndReload() async throws {
        let store = await makeStore()
        for index in 0..<130 { store.record(url("\(index)"), isFolder: index.isMultiple(of: 2), at: Date(timeIntervalSince1970: Double(index))) }
        XCTAssertEqual(store.entries.count, 100)
        XCTAssertEqual(store.entries.first?.name, "129")
        XCTAssertEqual(store.entries.last?.name, "30")
        XCTAssertFalse(FileManager.default.fileExists(atPath: json.path), "還沒到時間，不寫檔")
        let saved = await store.flush()
        XCTAssertTrue(saved)
        let reloaded = await makeStore()
        XCTAssertEqual(reloaded.entries, store.entries)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: file("support").path), ["history.json"])
    }

    @MainActor func testDelayedSavesAreMerged() async throws {
        let store = await makeStore(saveDelay: .milliseconds(20))
        // 中間沒有等待，計時器沒有機會在途中觸發。
        for index in 0..<10 { store.record(url("\(index)"), isFolder: false) }
        await waitUntil("寫入") { store.saveCount > 0 }
        XCTAssertEqual(store.saveCount, 1)
        await store.flush()
        XCTAssertEqual(store.saveCount, 1, "沒有新的變動就不再寫")
        let reloaded = await makeStore()
        XCTAssertEqual(reloaded.entries.count, 10)
        // 寫過之後的變動要再寫一次。
        store.clear()
        await waitUntil("再次寫入") { store.saveCount == 2 }
    }

    /// 還沒讀完就有變動：接在讀到的內容上。
    @MainActor func testChangesBeforeLoading() async throws {
        let first = await makeStore()
        for name in ["a", "b", "c"] { first.record(url(name), isFolder: false) }
        await first.flush()

        let second = HistoryStore(directory: file("support"), saveDelay: .seconds(3600))
        second.record(url("a"), isFolder: false)
        XCTAssertFalse(second.isLoaded)
        XCTAssertEqual(second.entries.map(\.name), ["a"])
        let saved = await second.flush()
        XCTAssertTrue(saved)
        XCTAssertEqual(second.entries.map(\.name), ["a", "c", "b"])

        let third = HistoryStore(directory: file("support"), saveDelay: .seconds(3600))
        third.clear()
        await third.flush()
        XCTAssertEqual(third.entries, [])
        let last = await makeStore()
        XCTAssertEqual(last.entries, [])
    }

    @MainActor func testUnreadableFilesAreKept() async throws {
        let future = #"{"version": 2, "entries": []}"#
        for (index, text) in ["not json", future, #"{"version": 1, "entries": [{"path": 3}]}"#].enumerated() {
            try write(text, to: "support/history.json")
            let store = await makeStore()
            XCTAssertEqual(store.entries, [])
            let kept = index == 0 ? "history-unreadable.json" : "history-unreadable-\(index + 1).json"
            XCTAssertEqual(contents("support/" + kept), text)
            store.record(url("a"), isFolder: false)
            let saved = await store.flush()
            XCTAssertTrue(saved)
            let reloaded = await makeStore()
            XCTAssertEqual(reloaded.entries.map(\.name), ["a"])
        }
    }

    /// 讀不懂的檔案沒辦法改名留著時，不蓋掉它。
    @MainActor func testUnreadableFileThatCannotBeMoved() async throws {
        try write("not json", to: "support/history.json")
        let folder = file("support").path
        XCTAssertEqual(chmod(folder, 0o555), 0)
        addTeardownBlock { chmod(folder, 0o755) }
        let store = await makeStore()
        XCTAssertEqual(chmod(folder, 0o755), 0)
        store.record(url("a"), isFolder: false)
        let saved = await store.flush()
        XCTAssertFalse(saved)
        XCTAssertEqual(contents("support/history.json"), "not json")
        XCTAssertEqual(store.entries.count, 1)
    }
}

final class WorkspaceSettingsTests: TemporaryFolderTestCase {
    /// 用路徑當名稱，設定檔就在暫存資料夾裡（和 `AppEnvironment.defaults` 的隔離做法相同），不會留在使用者的偏好設定。
    @MainActor private func makeSettings() throws -> WorkspaceSettings {
        WorkspaceSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: file("defaults").path)))
    }

    private func folder(_ name: String) -> URL { URL(fileURLWithPath: "/f/" + name, isDirectory: true) }

    @MainActor func testWorkspaces() throws {
        let settings = try makeSettings()
        XCTAssertNil(settings.workspace)
        XCTAssertEqual(settings.recentWorkspaces, [])
        settings.setWorkspace(folder("a"))
        // 結尾沒有斜線的寫法是同一個資料夾。
        settings.setWorkspace(URL(fileURLWithPath: "/f/a", isDirectory: false))
        XCTAssertEqual(settings.workspace, folder("a"))
        XCTAssertEqual(settings.recentWorkspaces, [])
        settings.setWorkspace(folder("b"))
        settings.setWorkspace(folder("a"))
        XCTAssertEqual(settings.recentWorkspaces, [folder("b")], "不包含目前這一個")
        settings.setWorkspace(nil)
        XCTAssertEqual(settings.recentWorkspaces, [folder("a"), folder("b")])
        XCTAssertNil(try makeSettings().workspace)

        for index in 0..<12 { settings.setWorkspace(folder("\(index)")) }
        let expected = (3...10).reversed().map { folder("\($0)") }
        XCTAssertEqual(settings.recentWorkspaces, expected)
        let reloaded = try makeSettings()
        XCTAssertEqual(reloaded.workspace, folder("11"))
        XCTAssertEqual(reloaded.recentWorkspaces, expected)
    }

    @MainActor func testRecentFoldersAndAdvance() throws {
        let settings = try makeSettings()
        XCTAssertFalse(settings.advancesAfterAdding)
        settings.advancesAfterAdding = true
        for index in 0..<10 { settings.noteFolder(folder("\(index)")) }
        settings.noteFolder(folder("5"))
        // 組合字與分解字是同一個名稱。
        settings.noteFolder(folder("caf\u{e9}"))
        settings.noteFolder(folder("cafe\u{301}"))
        XCTAssertEqual(settings.recentFolders.map(\.lastPathComponent), ["café", "5", "9", "8", "7", "6", "4", "3"])
        let reloaded = try makeSettings()
        XCTAssertEqual(reloaded.recentFolders.map(\.path), settings.recentFolders.map(\.path))
        XCTAssertTrue(reloaded.advancesAfterAdding)
    }
}

final class EditSettingsTests: TemporaryFolderTestCase {
    private var defaults: UserDefaults {
        get throws { try XCTUnwrap(UserDefaults(suiteName: file("defaults").path)) }
    }

    @MainActor func testDefaultsAndReload() throws {
        let settings = EditSettings(defaults: try defaults)
        XCTAssertEqual(settings.exportSettings, ExportSettings(size: .original, format: .original, quality: 90))
        XCTAssertEqual([settings.longSide, settings.percent], [2048, 50])
        XCTAssertNil(settings.saveFolder)

        settings.sizeMode = .longSide
        settings.longSide = 1200
        settings.percent = 30
        settings.format = .format(.heic)
        settings.quality = 75
        settings.saveFolder = URL(fileURLWithPath: "/f/輸出", isDirectory: true)
        let reloaded = EditSettings(defaults: try defaults)
        XCTAssertEqual(reloaded.exportSettings, ExportSettings(size: .longSide(1200), format: .format(.heic), quality: 75))
        XCTAssertEqual(reloaded.percent, 30)
        XCTAssertEqual(reloaded.saveFolder?.path, "/f/輸出")
        reloaded.sizeMode = .percent
        reloaded.format = .original
        reloaded.saveFolder = nil
        let again = EditSettings(defaults: try defaults)
        XCTAssertEqual(again.exportSettings, ExportSettings(size: .percent(30), format: .original, quality: 75))
        XCTAssertNil(again.saveFolder)
        again.quality = 0
        XCTAssertEqual(again.exportSettings.quality, 1)
    }

    @MainActor func testBadValuesFallBack() throws {
        let bad: [[String: Any]] = [
            ["edit.sizeMode": "huge", "edit.longSide": 0, "edit.percent": 101, "edit.format": "webp", "edit.quality": -5, "edit.saveFolder": ""],
            ["edit.sizeMode": 3, "edit.longSide": "many", "edit.percent": Data([1]), "edit.format": [1], "edit.quality": 1000, "edit.saveFolder": [2]],
        ]
        for values in bad {
            for (key, value) in values { try defaults.set(value, forKey: key) }
            let settings = EditSettings(defaults: try defaults)
            XCTAssertEqual(settings.exportSettings, ExportSettings())
            XCTAssertEqual([settings.longSide, settings.percent], [2048, 50])
            XCTAssertNil(settings.saveFolder)
        }
    }
}
