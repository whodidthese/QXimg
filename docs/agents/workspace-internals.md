# QXimg 工作空間與保存的程式介面

> 狀態：Active。各節是現況。
> 權威範圍：把新檔寫進資料夾、暫存檔的清理、複製與搬移進資料夾、工作空間的清單、資料夾瀏覽、歷史與設定的保存，這幾個模組的簽名、用法與容易用錯的地方。分層與執行緒規則在 [架構](architecture.md)。

什麼時候讀：碰 `NewFile`、`TemporaryFile`、`FileTransfer`、`WorkspaceListing`、`FolderBrowser`、`HistoryStore`、`WorkspaceSettings`，或要寫新的「把檔案寫進資料夾」的功能之前。

規格在 [工作空間](../contracts/workspace-spec.md)。讀寫磁碟的函式都用 `await` 呼叫，在背景執行。

## 把新檔寫進資料夾

```swift
NewFile.create(named: String, in: URL, contents: @Sendable (URL) async throws -> Void) async throws -> URL
```

- `contents` 把內容寫到交給它的暫存路徑（同一個資料夾的 `.qximg-<UUID>`，那裡還沒有檔案）。完成後換成最終名稱，撞名加 `-2`、`-3`…，**不比對內容**，每次都是新檔。
- 回傳實際的位置，路徑的寫法和 `FileItem.path` 相同。
- 失敗丟出 `FileOperationError` 或 `contents` 自己的錯誤，取消丟出 `CancellationError`，資料夾裡都不留東西。資料夾不在或不能寫時，不會呼叫 `contents`。
- 還原就是 `FileOperations.trash(result)`，重做是 `restore`。
- 同一個檔案裡的 `publish`、`findPlace` 與 `TemporaryFile.claim`／`release` 是 `FileTransfer` 與 `create` 共用的步驟。**自己寫暫存檔時一定要用 `claim` 與 `release`**，清理才會避開正在寫的。

## 清理留下的暫存檔

```swift
let trashed = await TemporaryFile.clean(in: workspace)     // olderThan 預設一天、now 預設現在，給測試用
```

- 只看第一層，而且名稱完全是 `.qximg-` 加大寫 UUID、是一般檔案、超過一天沒有動過、不是這個程序正在寫的，才丟進垃圾桶。其他檔案一律不碰。
- 不丟錯誤。丟不進垃圾桶的略過；資料夾讀不到時回傳空的。不用顯示訊息，也不進復原紀錄。
- 「沒有動過」看的是修改時間與狀態變更時間裡較晚的那一個（`TemporaryFile.lastTouched`）。複本會沿用來源的修改時間（clone，或複製完設回去），只看它的話，另一個 QXimg 正在寫的暫存檔會被當成舊的收走。狀態變更時間由系統記錄，程式不能設成過去；測試因此要把 `now` 往後移，不能把檔案改舊。

## 複製與搬移

```swift
// 一個：失敗丟出 FileOperationError，取消丟出 CancellationError
FileTransfer.transfer(_: URL, into: URL, mode: .copy | .move) async throws -> TransferOutcome
//   .done(TransferReceipt)     有動到檔案；憑據拿來還原
//   .alreadyInFolder(URL)      已有內容相同的檔案，沒有動作（搬移時原檔也不動）
//   .sourceIsInFolder          來源就在這個資料夾，沒有動作

// 一批：依序執行，不丟錯誤，結果的順序與輸入相同
FileTransfer.transfer(_: [URL], into: URL, mode:) async -> [TransferItem]     // item.source、item.result、item.receipt
FileTransfer.undo(_: TransferReceipt) async throws -> TrashedFile?
FileTransfer.undo(_: [TransferReceipt]) async -> [TransferUndo]               // 從最後一個做起

// 工具列按鈕的「已加入」；不改動任何東西
FileTransfer.existingCopy(of: URL, in: URL) async throws -> URL?
```

加入、還原、重做：

```swift
let items = await FileTransfer.transfer(urls, into: workspace, mode: .copy)
let receipts = items.compactMap(\.receipt)                       // 只有這些可以還原；是空的就不要註冊復原
let undone = await FileTransfer.undo(receipts)
let again = await FileTransfer.transfer(receipts.map(\.original), into: receipts[0].folder, mode: receipts[0].mode)
```

- **重做會產生新的憑據**，要換掉舊的。撞名的情況可能和第一次不同，檔名也就可能不同。
- 一批還原可能只成功一部分。只有 `.success` 的那些已經還原，重做時只做這些。
- 要取消就取消呼叫它的 `Task`。已經完成的不會退回，仍在結果裡、仍可還原。搬移開始丟原檔之後不再理會取消。
- `TransferReceipt.result` 是實際的位置，路徑的寫法和 `FileItem.path` 相同，用字串直接比對。
- 磁碟空間不足是 `FileOperationError.diskFull`，來源在途中被改寫是 `.sourceChanged`。每一種錯誤對應的介面文字在 `AppState+Files.swift` 的 `message(name:)`。
- 寫入內容時先寫到同一個資料夾的 `.qximg-<UUID>`，完整之後才用不覆寫的改名換成最終名稱。同一個 APFS 磁碟用 clone。App 在途中被強制結束時，這個隱藏檔會留下。
- 跨磁碟的搬移：複製、比對內容、換成最終名稱、原檔丟垃圾桶。丟不進垃圾桶（例如沒有垃圾桶的網路磁碟）就收回複本，算失敗。還原是複製回原位、再把工作空間那份丟垃圾桶；第一次丟掉的原檔仍留在垃圾桶。
- 來源是符號連結時，複製的是它指向的內容。搬移時連結丟進垃圾桶、指向的檔案不動，還原時放回連結。
- exFAT 不支援不覆寫的改名，會先用空檔佔住最終名稱再換上（見[架構](architecture.md)的「檔案層」），所以那一瞬間看得到大小是 0 的檔案。
- 「已鎖定」的來源可以複製，複本不鎖定；搬移會失敗（`.permissionDenied`）。
- `FileTransfer.onStep` 與 `allowsClone` 只給測試用。

## 清單與資料夾瀏覽

```swift
WorkspaceListing.items(in: URL, isImage: ImageFormat.canOpen) async throws -> [WorkspaceItem]   // .item 是 FileItem、.addedDate
FolderBrowser.subfolders(of: URL) async throws -> [FolderEntry]                                 // .path、.name、.url
FolderBrowser.ancestors(of: URL) async -> [FolderEntry]                                         // 第一個是自己，最後一個是磁碟
FileOperations.missing(among: [String]) async -> Set<String>                                    // 已經不在的路徑
```

- 畫布的清單是 `items.map(\.item)`，順序與面板相同。它不是依檔名排序，**不要**對它用 `FolderListing.sorted` 或 `insertionIndex`；有變動時重新列一次，用 `ListReconciler` 比對。監看用 `FolderWatcher`，一樣先監看再列。
- 清單與子資料夾讀不到時丟出 `FolderAccessError`：`.missing` 是找不到，`.permissionDenied` 是沒有權限。空陣列就是真的沒有東西。
- `ancestors` 只看路徑，不會失敗：資料夾讀不到時，使用者仍要能往上離開。
- 加入時間來自檔案系統。exFAT 沒有這個資料，用建立時間代替：複製進去的正確，同磁碟搬移進去的會排在它原本的建立時間。

## 保存

這兩個 store 都是 `@MainActor @Observable`，整個 App 各建立一個。輸出設定的 `EditSettings` 在 [編輯與輸出的程式介面](editing.md)。

```swift
let history = HistoryStore(directory: AppEnvironment.supportDirectory)      // history.json
history.entries                                       // 最新的在前，最多 100 筆；entry.path、isFolder、openedAt
history.record(url, isFolder: false); history.remove(entry); history.clear()
await history.flush()                                 // 結束前呼叫

let settings = WorkspaceSettings(defaults: AppEnvironment.defaults)
settings.workspace; settings.setWorkspace(url)        // nil 是關閉
settings.recentWorkspaces                             // 最多 8 個，不包含目前這一個
settings.recentFolders; settings.noteFolder(url)      // 最多 8 個，包含目前這一個
settings.advancesAfterAdding
```

- `HistoryStore` 在背景讀檔，剛建立時 `entries` 是空的，`isLoaded` 之後才完整。讀完之前就可以 `record`，會接在讀到的內容上。
- 變動後 0.5 秒內的寫入合併成一次。結束 App 時要用 `applicationShouldTerminate` 回傳 `.terminateLater`，`await history.flush()` 之後再 `reply(toApplicationShouldTerminate: true)`；直接結束會少掉最後半秒的紀錄。
- `history.json` 帶版本號。壞掉或版本不認得時改名成 `history-unreadable.json`（撞名加編號），從空的開始。改名失敗時這次執行不寫檔，`flush` 回傳 `false`。
- `WorkspaceSettings` 不檢查資料夾還在不在；由列清單時的 `FolderAccessError.missing` 得知。
