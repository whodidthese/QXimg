import Foundation
import Observation

/// 開啟過的一個檔案或資料夾。只記路徑，不存內容。
struct HistoryEntry: Codable, Hashable, Sendable, Identifiable {
    let path: String
    let isFolder: Bool
    let openedAt: Date

    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
    var url: URL { URL(fileURLWithPath: path, isDirectory: isFolder) }
}

/// 開啟的歷史，存成 JSON。最新的在前，同一個路徑只留一筆。
///
/// 讀檔與寫檔都在背景。建立之後 `entries` 先是空的，讀完才補上；讀完之前的變動會接在讀到的內容上，不會遺失。
@MainActor
@Observable
final class HistoryStore {
    static let limit = 100

    private(set) var entries: [HistoryEntry] = []
    private(set) var isLoaded = false

    /// 實際寫了幾次檔。
    @ObservationIgnored private(set) var saveCount = 0

    @ObservationIgnored private let file: HistoryFile
    @ObservationIgnored private let saveDelay: Duration
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var saving: Task<Void, Never>?
    /// 讀完之前的變動，讀完後依序套用到讀到的內容上。
    @ObservationIgnored private var pending: [(inout [HistoryEntry]) -> Void] = []
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var savedRevision = 0

    /// - Parameters:
    ///   - directory: 放 `history.json` 的資料夾，不存在時會在第一次寫入時建立。
    ///   - saveDelay: 第一個變動之後等這麼久才寫入，期間的變動一起寫。
    init(directory: URL, saveDelay: Duration = .milliseconds(500)) {
        let file = HistoryFile(directory: directory)
        self.file = file
        self.saveDelay = saveDelay
        loading = Task { [weak self] in
            let loaded = await file.load()
            self?.finishLoading(loaded)
        }
    }

    /// 記錄一次開啟。已經有的移到最前面。
    func record(_ url: URL, isFolder: Bool, at date: Date = .now) {
        let entry = HistoryEntry(path: FolderListing.path(of: url), isFolder: isFolder, openedAt: date)
        change { entries in
            entries.removeAll { $0.path == entry.path }
            entries.insert(entry, at: 0)
        }
    }

    func remove(_ entry: HistoryEntry) {
        change { entries in entries.removeAll { $0.path == entry.path } }
    }

    /// 只清紀錄，不動檔案。
    func clear() {
        change { $0 = [] }
    }

    func waitUntilLoaded() async {
        await loading?.value
    }

    /// 立刻寫入還沒寫的變動，回傳時已經寫完。App 結束前呼叫。
    ///
    /// - Returns: 寫入失敗時是 `false`。變動仍在記憶體裡，下一次寫入會再試。
    @discardableResult
    func flush() async -> Bool {
        saving?.cancel()
        saving = nil
        await waitUntilLoaded()
        while savedRevision < revision {
            let current = revision
            switch await file.save(entries, revision: current) {
            case .saved: saveCount += 1
            case .upToDate: break
            case .failed: return false
            }
            savedRevision = max(savedRevision, current)
        }
        return true
    }

    private func change(_ body: @escaping (inout [HistoryEntry]) -> Void) {
        if !isLoaded { pending.append(body) }
        apply(body)
        guard saving == nil else { return }
        saving = Task { [weak self, saveDelay] in
            do { try await Task.sleep(for: saveDelay) } catch { return }
            await self?.flush()
        }
    }

    private func apply(_ body: (inout [HistoryEntry]) -> Void) {
        var changed = entries
        body(&changed)
        entries = Array(changed.prefix(Self.limit))
        revision += 1
    }

    private func finishLoading(_ loaded: [HistoryEntry]) {
        var seen: Set<String> = []
        entries = Array(loaded.filter { seen.insert($0.path).inserted }.prefix(Self.limit))
        isLoaded = true
        let changes = pending
        pending = []
        changes.forEach(apply)
    }
}

/// `history.json` 的讀寫。
private actor HistoryFile {
    enum SaveResult { case saved, upToDate, failed }

    private struct Header: Decodable { let version: Int }
    private struct Document: Codable {
        static let currentVersion = 1
        var version = Self.currentVersion
        var entries: [HistoryEntry]
    }

    private let directory: URL
    private let url: URL
    private var writtenRevision = 0
    /// 讀不懂的檔案沒辦法改名留著時，這次執行就不寫入，不蓋掉它。
    private var canSave = true

    init(directory: URL) {
        self.directory = directory
        url = directory.appendingPathComponent("history.json", isDirectory: false)
    }

    func load() -> [HistoryEntry] {
        guard FileNaming.isTaken(url) else { return [] }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard try decoder.decode(Header.self, from: data).version == Document.currentVersion else {
                throw CocoaError(.coderReadCorrupt)
            }
            return try decoder.decode(Document.self, from: data).entries
        } catch {
            canSave = setAside()
            return []
        }
    }

    /// `history.json` → `history-unreadable.json`，撞名加編號。
    private func setAside() -> Bool {
        while true {
            let destination = FileNaming.uniqueURL(in: directory, baseName: "history-unreadable", fileExtension: "json")
            do {
                try FileOperations.move(url, to: destination)
                return true
            } catch FileOperationError.destinationExists {
                continue
            } catch {
                return false
            }
        }
    }

    /// 較舊的內容晚到時不寫，才不會蓋掉新的。
    func save(_ entries: [HistoryEntry], revision: Int) -> SaveResult {
        guard canSave else { return .failed }
        guard revision > writtenRevision else { return .upToDate }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try encoder.encode(Document(entries: entries)).write(to: url, options: .atomic)
            writtenRevision = revision
            return .saved
        } catch {
            return .failed
        }
    }
}
