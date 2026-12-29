# QXimg 架構

> 狀態：Active。各節是現況。
> 權威範圍：程式怎麼分層、哪一層可以做什麼、影像從檔案到畫面的路徑。行為的規則在 [產品行為規格](../contracts/product-spec.md)；指令與除錯工具在 [開發文件](development.md)。

什麼時候讀：新增或搬動模組、碰解碼與快取、碰畫布、或想在主執行緒上做檔案與影像工作之前。

## 分層

| 目錄 | 內容 | 可以依賴 |
| --- | --- | --- |
| `QXimg/Imaging` | 格式判斷、解碼、中繼資料、快取與預載、動畫格、畫布的幾何計算 | Foundation、CoreGraphics、ImageIO、UniformTypeIdentifiers |
| `QXimg/Files` | 列資料夾、解析開檔要求、清單比對、監看資料夾、命名、改名、垃圾桶、複製與搬移進資料夾、資料夾瀏覽、重新啟動用的小程序 | Foundation |
| `QXimg/Editing` | 裁切與旋轉的計算、裁切框的樣子、標記的資料與畫法、輸出的預告、算圖與編碼 | `Imaging`、`Files`（檔名與錯誤型別）、Foundation、CoreGraphics、CoreText、ImageIO、Accelerate |
| `QXimg/Stores` | 歷史、工作空間設定、輸出設定與介面語言的保存 | `Files`、`Editing`、Foundation、Observation |
| `QXimg/Layout` | 網格與面板加寬視窗的幾何計算。純函式 | CoreGraphics |
| `QXimg/App` | `AppState`（唯一的狀態來源）、視窗、快捷鍵、除錯工具 | 上面五層 |
| `QXimg/Views` | SwiftUI 畫面，以及包在 `NSViewRepresentable` 裡的 AppKit 畫布、縮圖列、網格與面板清單 | `AppState` |

- `Imaging`、`Files` 與 `Editing` 不 import SwiftUI，不讀寫 `AppState`，不碰 `UserDefaults`。
- `Stores` 不 import SwiftUI，存放位置（資料夾、`UserDefaults`）由建構時傳入，不使用 `AppEnvironment`。
- 測試 target 直接把 `Imaging`、`Files`、`Editing`、`Layout`、`Stores` 編進去，所以它們必須能在沒有 App 的情況下執行。
- `Imaging` 與 `Files` 互不依賴，由 `App` 接起來：把 `ImageFormat.canOpen` 傳給檔案層當過濾條件；把 `FileItem` 的路徑、大小、修改時間填進 `ImageRef` 交給影像層。
- 影像一律以 `CGImage` 傳遞，不用 `NSImage`。
- 畫面只讀 `AppState` 並呼叫它的方法，不自己保存另一份狀態，也不直接呼叫 `Imaging`、`Files`。

## 執行緒規則

- 主執行緒只處理畫面與狀態。**禁止**在主執行緒建立 `CGImageSource`、解碼、讀檔案屬性、列資料夾（規格 P4）。
- 解碼結果在背景就完成解壓（`kCGImageSourceShouldCacheImmediately`），回到主執行緒後直接設給圖層，不會在第一次顯示時才解壓。
- Swift 6 語言模式。介面與狀態型別標 `@MainActor`；跨執行緒傳遞的型別是 `Sendable` 的值型別，或用 actor 保護。

## 影像層

| 檔案 | 內容 |
| --- | --- |
| `ImageFormat.swift` | 依副檔名判斷能不能開。系統能解的型別清單只取一次，不另外增減 |
| `ImageDecoder.swift` | 檔案 → `DecodedImage`（影像、原圖尺寸、有沒有縮小、是不是動畫）；錯誤型別 `ImageDecodeError` |
| `ImagePipeline.swift` | 排程、去重、預載、取消、三個等級的快取 |
| `Animation.swift` | `AnimationInfo`、`AnimationDecoder`（逐格取圖）、`AnimationTimeline`（算現在是第幾格） |
| `CanvasGeometry.swift` | 倍率、留白、置中、縮放錨點、邊界、拖曳慣性、滑動換圖的計算。純函式，螢幕倍率由參數傳入 |
| `ImageInfo.swift` | 資訊視窗的欄位。位置資訊只有 `hasLocation`，不要加入座標 |

### 解碼等級與快取

| 等級 | 長邊上限 | 用途 | 快取 |
| --- | --- | --- | --- |
| `.thumbnail` | 160 像素 | 縮圖列、側邊面板、小的網格 | 依總量（96 MB）淘汰最久沒用到的 |
| `.preview` | 512 像素 | 網格裡較大的縮圖。排程和 `.thumbnail` 相同 | 依總量（128 MB）淘汰，和縮圖分開 |
| `.screen` | 目前螢幕較長一邊的實體像素 | 「符合視窗」與預載 | 目前這張加前後各 2 張 |
| `.full` | 原始尺寸，單邊不超過 16384 | 放大超過螢幕等級時 | 只留目前這一張 |

數字都在 `ImagePipeline.Configuration`，16384 在 `ImageDecoder.maximumPixelSize`。

- 螢幕等級的上限取自螢幕而不是畫布，視窗改變大小時不需要重新解碼。視窗換到別的螢幕時呼叫 `setScreenPixelLimit`。
- 每個等級都用 `CGImageSourceCreateThumbnailAtIndex` 加 `kCGImageSourceCreateThumbnailWithTransform` 解碼，方向在這一步套用。`CGImageSourceCreateImageAtIndex` 不會套用方向，不要直接拿它的結果顯示。
- 水平與垂直 DPI 不同的圖，上面的做法會連像素比例一起校正，寬高就不對。`ImageDecoder.frame` 會發現並改成自己套用方向。
- 快取的鍵是路徑、檔案大小、修改時間、等級與長邊上限。大小與修改時間由呼叫端從列資料夾的結果帶入，管線不讀檔案屬性。
- 同一個鍵同時只解碼一次，後來的要求共用結果。執行中的解碼無法中斷：離開範圍後會跑完再丟棄，期間又需要它時直接接上。
- 同時最多解碼 4 張（核心少的機器較少）。優先順序：目前這張 > 預載 > 縮圖；最後一個名額只給目前這張。

### 介面

`ImagePipeline` 的方法都可以在主執行緒直接呼叫，不會等待解碼：

```swift
init(configuration: Configuration = .init(), decode: @escaping Decode = ImageDecoder.decode)   // decode 供測試替換
func setScreenPixelLimit(_ pixels: Int)
func focus(on index: Int, in files: some RandomAccessCollection<ImageRef>)   // 索引是 Int
func cachedImage(for ref: ImageRef, level: ImageLevel) -> DecodedImage?
func image(for ref: ImageRef, level: ImageLevel) async throws -> DecodedImage
```

切換圖片的順序：

```swift
pipeline.focus(on: index, in: items.lazy.map { ImageRef(path: $0.path, fileSize: $0.fileSize, modificationDate: $0.modificationDate) })
if let ready = pipeline.cachedImage(for: ref, level: .screen) {
    show(ready)                                   // 已預載：同一個畫面更新就換圖
} else {
    loading = Task { show(try await pipeline.image(for: ref, level: .screen)) }   // 期間維持舊圖
}
```

- `focus` 要先呼叫，之後的要求才知道哪一張是「目前」。清單內容改變時也要再呼叫。
- `image` 丟出 `CancellationError`（自己的 `Task` 被取消，或 `focus` 移走了）時不要顯示錯誤；其他錯誤都是 `ImageDecodeError`。
- 縮圖不受 `focus` 影響，捲出畫面時由呼叫端取消 `Task`。
- `cachedImage(level: .full)` 在螢幕等級的影像沒有縮小過時會直接回傳那一張。`wasDownscaled` 是 `false` 就不必要求完整等級。
- 解碼失敗不記錄，再要求一次會再試一次。

其他在背景執行、用 `await` 呼叫的：

```swift
ImageInfo.load(path: String) async throws -> ImageInfo
AnimationDecoder.open(path: String) async throws -> AnimationDecoder      // decoder.info 可以同步讀
decoder.frame(at: Int, maxPixelSize: Int = 16384) async throws -> CGImage
```

播放動畫：`DecodedImage.isAnimated` 是 `true` 才開 `AnimationDecoder`。用 `AnimationTimeline(decoder.info)` 的 `position(at: 經過秒數)` 得到目前格、是否播完、下一次換格的時間；暫停就是停止增加經過時間，從某一格繼續時由 `start(ofFrame:)` 起算。`loopCount` 是總播放次數，0 是無限。

`ImageDecoder` 的函式是同步的，會佔住執行緒，只給管線與量測工具用。

## 畫布

`Views/ImageCanvasView.swift`。`NSScrollView` 加置中的 clip view，文件 view 裡的 `ImageLayer` 的 `contents` 直接放 `CGImage`。

- **不覆寫 `draw(_:)` 畫圖片**：縮放與平移交給圖層合成（規格 P7）。唯一自己畫的是透明圖後面的棋盤格，它固定在畫面上，不跟著縮放。
- 文件 view 的大小是「原始像素尺寸 ÷ 螢幕的 backing scale」，所以倍率 1.0 就是 100%。從螢幕等級換成完整等級時只換 `contents`（`replace`），位置與倍率不變。
- 倍率與捲動位置都由 `CanvasGeometry` 算好再套用，並對齊實體像素。要改縮放或邊界的規則，改這個檔案並補測試，不要寫在 view 裡。
- 400% 以上圖層的放大濾鏡換成最近鄰；縮小用 trilinear。
- 新圖還沒好之前不呼叫 `show`，舊圖留在畫面上（規格 P3）。`blankCount` 記錄圖層變空的次數，自我測試與量測用它確認沒有閃動。
- 拖曳時可以超出邊界、放開後彈回，靠 `CanvasClipView.allowsOverscroll` 暫時放寬。
- 動畫由 `AnimationPlayer` 在背景先解好下一格，時間到了用 `replace` 換上。
- 編輯面板開著時，畫布另外有一份 `edit`：旋轉是圖層的轉換，裁切框是疊在上面的單色圖層，標記是文件 view 裡的向量圖層，文字輸入框是疊在最上面的子 view，都不重畫圖片（見 [editing.md](editing.md)、[markup.md](markup.md)）。`edit` 是 `nil` 時行為和沒有編輯功能一樣。

## 狀態

`AppState`（`@MainActor @Observable`，`AppState.shared`）是唯一的狀態來源，畫面不另存一份。

| 檔案 | 內容 |
| --- | --- |
| `AppState.swift` | 清單、目前位置、顯示中的影像、縮放、監看資料夾、訊息 |
| `AppState+Files.swift` | 改名、丟垃圾桶、復原與重做、拷貝圖片與路徑、在 Finder 顯示 |
| `AppState+Workspace.swift` | 加入與搬移到工作空間、「已加入」的狀態、側邊面板三個分頁的動作與資料（`WorkspaceModel`、`FolderPanelModel`、`HistoryDetails`） |
| `AppState+Grid.swift` | 進出網格、選取、縮圖大小 |
| `AppState+Edit.swift` | 編輯面板、裁切、旋轉與它們的復原、匯出與另存、暫存檔的清理 |
| `AppState+Markup.swift` | 標記的工具、選取、樣式與拖曳 |
| `AppState+MarkupText.swift` | 標記的文字：開始與結束輸入 |
| `AppState+Discard.swift` | 離開這張圖之前問要不要放棄標記 |
| `AppState+Settings.swift` | 設定視窗在前面時擋下哪些指令、全螢幕的外觀、重新啟動 |
| `AppCommand.swift` | 全部指令。選單、按鍵、工具列、右鍵選單都呼叫 `perform(_:)`，不能做的時候由它判斷 |
| `Presentation.swift` | 狀態換成介面文字：副標題、倍率、資訊欄位、錯誤訊息 |
| `AnimationPlayer.swift` | 播放、暫停、逐格 |
| `KeyShortcuts.swift` | 沒有修飾鍵的單鍵快捷鍵，以及選單對不到的 ⌘= |

- **換圖不經過 SwiftUI**：`show(at:)` 直接呼叫 `ImageCanvas`，已預載的圖在同一次呼叫裡就換好；標題與縮圖列之後才更新。
- `current` 是使用者選的那一張，`displayed` 是畫面上的那一張。切換中兩者不同，畫面相關的操作（縮放、動畫）看 `displayed`，檔案操作看 `selectedItems`（單張時是 `current` 那一張，網格裡是選取的全部）。
- `listRevision` 在清單改變時加一，畫面用它判斷要不要重新整理，不比較整份清單。
- `items` 由 App 自己改動時（改名、丟垃圾桶、放回），用 `FolderListing.insertionIndex` 找位置，不在主執行緒重排整份清單。
- `source` 是清單的來源：資料夾、工作空間、指定的檔案。`.workspace` 的順序是加入時間，有變動時整份換掉，不插入。
- 檔案操作排成一列依序執行（`fileTask`）。復原紀錄是 `fileChanges`（`FileChange`：改名、丟垃圾桶、加入或搬移、匯出，中間兩種一筆可以有很多檔案），註冊在 `AppState.undoManager`；操作失敗時那筆紀錄作廢。
- `undoManager` 是自己的一份，不是視窗的，而且關掉 `groupsByEvent`：系統預設把同一輪事件裡的登記併成一組，接連完成的兩個檔案工作會被一次 ⌘Z 一起復原。
- 編輯的步驟（`EditStep`）登記在同一個 `undoManager`，每一步是獨立的對象，換圖時才能只移除它們。
- 還原時，檔案只放回原本那一份清單（`FileChange.listNumber` 等於現在的 `listNumber`）；已經換了清單就只還原檔案。
- 重做加入或搬移會得到新的憑據，`FileChange` 裡換成新的。只有成功的那些會進入紀錄。
- 剪貼簿、Finder、打開對話框、選工作空間（`chooseFolder`）、儲存對話框（`runSavePanel`）、放棄標記的詢問（`askToDiscard`）、回覆系統能不能結束（`replyToQuit`）、清理時的現在（`currentDate`）、開始拖曳（`startDrag`）、把視窗帶到前面、目前的主要視窗（`keyWindow`）、重新啟動（`relaunch`）都是可替換的屬性，除錯工具用它們隔離使用者的環境。新增會碰到系統的動作時照做。
- 拷貝圖片直接用 `ImageDecoder` 解完整等級，不經過管線，才不會擠掉目前畫面的快取。編輯面板開著而且有編輯時，改成拷貝編輯後的 PNG（見 [markup.md](markup.md)）。
- **會離開目前這張圖的操作都要經過 `confirmLeaving`**，標記還沒輸出時才會先問。入口列在 [markup.md](markup.md) 的「離開前的詢問」。

### 加一個指令

1. `AppCommand` 加一項，在 `perform(_:)` 接到 `AppState` 的函式。網格開著時先經過 `performInGrid`，它處理意思不同的指令（方向鍵、縮放、Esc），並擋掉只對單張有意義的。
2. 選單項目在 `QXimgApp.swift`；沒有修飾鍵的按鍵在 `KeyShortcuts.swift`，網格專用的在 `handleInGrid`。
3. 有快捷鍵的項目不停用、標題固定，不能做的時候由函式自己判斷。「標記」子選單的項目沒有選單快捷鍵，可以依面板與選取停用。
4. 會新增、搬移、改名或丟棄檔案的，加進 `AppCommand.changesFiles`，設定視窗在最前面時才會擋下。

### 結束 App

`applicationShouldTerminate` 回傳 `.terminateLater`，標記還沒輸出時先問（取消就回覆不結束），再等進行中的檔案工作（包含匯出）與 `history.flush()` 完成才回覆。關閉主視窗就結束（`WindowController.onClose`），不靠系統的「最後一個視窗關閉」，因為設定視窗可能還開著。

## 設定視窗

SwiftUI 的 `Settings` 場景，內容是 `Views/SettingsView.swift`，視窗記在 `AppState.settingsWindow`。

- 語言是 `LanguageSettings`：讀寫 App 自己設定檔裡的 `AppleLanguages`，和「系統設定」為個別 App 指定的是同一個鍵。`AppState` 建立時記下啟動時的值，不同才顯示「重新啟動」。
- 重新啟動（`AppRestart`）走一般的結束流程，回覆可以結束之前才啟動 `RelaunchHelper`：它等這個程序消失，再用 `open` 打開 App 與原本那張圖。
- 設定視窗在最前面時擋指令的地方只有 `perform` 開頭那一行。右鍵選單不會讓主視窗變成主要視窗，所以 `FileMenu` 執行前先切過去。

## 全螢幕的外觀

`AppState.isFullScreen` 改變時由 `applyAppearance()` 設定 `NSApp.appearance`：全螢幕是深色，平常是 `baseAppearance`（`nil`，跟著系統）。所有視窗一起變，AppKit 的檢視不用另外處理。

## 面板與視窗的寬度

側邊面板在左（300 pt），編輯面板在右（280 pt），可以同時開著。

- 面板開關後呼叫 `WindowController.panelChanged()`。`PanelExpansion`（`SidePanelGeometry.swift`）記住視窗為每個面板各加寬了多少，關閉時從當時的外框扣掉，所以任何開關順序、開著時移動或改過大小都成立。
- 順序是全部往面板那一邊、全部往另一邊、左右都用、壓縮畫布。關掉一個讓出空間後，另一個被壓縮的部分會補回來。
- 視窗外框和面板的開關要在同一次更新裡改變，畫布才不會先變窄再變寬。自我測試記錄畫布途中的每一個大小來檢查。
- 記住的視窗大小（`WindowController.frameKey`）不含任何面板。編輯面板每次啟動都是關的。
- 全螢幕裡開關不動外框，離開全螢幕後再補上或拿掉。
- 最小寬度在 `Layout.minContentWidth`。兩個都開著時畫布最少 320 pt（平常 480），1024 點寬的螢幕才放得下。

## 側邊面板

`Views/SidePanel.swift` 是三個分頁，清單共用 `Views/PanelList.swift`（`NSTableView`，重複使用看得到的列，不接受鍵盤焦點）。分頁按鈕、編輯面板的標記大小、輸出尺寸與格式選單在 `Views/FullWidthControls.swift`：和面板一樣寬，文字放不下時縮小字級。

- **工作空間分頁**的資料在 `WorkspaceModel`。監看從選了工作空間就一直開著，因為工具列的「已加入」也要跟著變；面板的清單只在這個分頁看得到時才讀。畫布的清單是工作空間時，由 `AppState` 自己的監看更新。
- **「已加入」**（`isInWorkspace`）：切換後停 150 毫秒才在背景比對，再切換就取消，結果有快取，工作空間一有變動就清掉。
- **資料夾分頁**顯示 `browsedFolder`：清單的來源，或目前這張圖所在的資料夾。沒有圖片或沒有權限的資料夾也切過去，由 `emptyKind` 說明；不在的不切。
- **歷史**在 `AppState.recordOpening` 記錄，只有開檔的要求會走到，← → 不會。一次開很多檔案時最多記 10 筆。
- 工作空間分頁自己有一個 `.onDrop`，放下就是加入；視窗其他地方的是開檔，並且不理會自己拖出去的。

## 網格

`Views/GridView.swift`，`NSCollectionView` 加自己的 `GridLayout`，位置都由 `GridGeometry` 算，只算看得到的列。

- 網格**蓋在**單張畫面上，畫布不移除、不改大小，進出網格才不會重新解碼。
- 選取以 `AppState.gridSelection` 為準，畫面只是跟著它。清單有變動時 `remapGridSelection` 讓選取跟著同一個檔案。
- 單擊、⇧、⌘、往外拖由 `GridCollectionView` 自己處理；從空白處開始的拖曳交給系統做框選。
- 目前這一張（`index`）有外框，選取是底色，兩者可以不同。離開網格時才把 `index` 換成選取的那一張。
- 縮圖不超過 200 個實體像素時用 `.thumbnail`，否則用 `.preview`；較大的還沒好之前先顯示小的。

## 縮圖列

`Views/FilmstripView.swift`，`NSCollectionView` 加自己的 `FilmstripLayout`：只算看得到的範圍，1 萬個項目也不用先算完。項目出現時才向管線要縮圖，捲出畫面就取消。縮圖本身是 `Views/ThumbnailView.swift`，面板與網格也用它。

縮圖列、網格與面板的項目往外拖都經過 `FileDrag`，只允許複製，拖到 Finder 不會變成搬移。

## 檔案層

| 檔案 | 內容 |
| --- | --- |
| `FolderListing.swift` | `FileItem`（路徑、大小、修改時間）；列資料夾、略過規則、排序 |
| `OpenRequest.swift` | 把一次收到的一組網址變成清單、起始位置、來源與被拒絕的項目 |
| `ListReconciler.swift` | 資料夾變動後決定顯示哪一張。純函式 |
| `FolderWatcher.swift` | 監看資料夾，0.25 秒內的事件合併成一次通知 |
| `FileOperations.swift` | 檢查名稱、改名、丟垃圾桶、放回、哪些路徑已經不在 |
| `FileTransfer.swift` | 複製或搬移進資料夾、還原，一個或一批 |
| `NewFile.swift` | 把新檔寫進資料夾、不覆寫的換名稱（`FileTransfer` 也用它）、清理留下的暫存檔 |
| `WorkspaceListing.swift` | 工作空間的清單，依加入時間排序 |
| `FolderBrowser.swift` | 子資料夾、上層鏈；讀不到資料夾的錯誤 `FolderAccessError` |
| `FileNaming.swift` | 輸出檔案時找不撞名的名稱 |

除了 `ListReconciler`、`FileOperations.problem` 與 `FolderListing.sorted` 是純計算，其他都會讀寫磁碟，用 `await` 呼叫，在背景執行。

```swift
// 開檔
let request = await OpenRequest.prepare(urls, isImage: ImageFormat.canOpen)
if let first = request.immediate { … }          // 只開一個檔案時，先顯示這一張
let result = await request.resolve()            // result.list 是 nil 時清單不變；result.rejected 要顯示訊息

// 監看（result.list.source 是 .folder(folder, pinned) 時）
let watcher = try await FolderWatcher.start(folder) { … }      // 在主執行緒呼叫
watcher.follow(currentItem.path)                               // 目前這張換了就再呼叫一次
let items = try await FolderListing.images(in: folder, pinned: pinned, isImage: ImageFormat.canOpen)
switch ListReconciler.reconcile(old: old, current: index, new: items) { … }
watcher.stop()

// 檔案操作
FileOperations.problem(withName: String, renaming: URL) -> FileNameProblem?
FileOperations.rename(_: URL, to: String) async throws -> RenamedFile      // 復原：undo(_: RenamedFile)
FileOperations.trash(_: URL) async throws -> TrashedFile                   // 復原：restore(_: TrashedFile)
```

- 先開始監看、再列資料夾，中間的變動才不會漏掉。
- 資料夾的事件不包含「檔案內容被直接改寫」，所以目前這張圖要另外用 `follow` 留意。
- 使用者直接打開的隱藏檔不會出現在一般的列表裡，`pinned` 讓它在重新列資料夾之後還在。
- App 自己改名後，先把清單裡那一項換成新路徑，再列資料夾比對，畫面才會跟著同一張圖。
- 搬移用 `renamex_np` 加 `RENAME_EXCL`，目的地存在就失敗。exFAT 不支援這個旗標，改成先用「已存在就失敗」的方式建立空檔佔住名稱，再搬過去。
- 失敗的原因是 `FileNameProblem` 或 `FileOperationError`，介面依它顯示文字。這一層不碰 `UndoManager`。

## 編輯與輸出

`QXimg/Editing`。編輯內容是一個值（`EditState`），每個操作都是純函式；`ExportPlan` 算出實際的寬高、格式與檔名；`ImageExporter` 從原檔重新解碼並編碼，由 `NewFile` 放進資料夾。輸出不使用 `ImageDecoder` 與快取的影像，它們會縮小、會變成預乘。面板是 `Views/EditPanel.swift`。簽名、介面怎麼接與容易用錯的地方在 [編輯與輸出的程式介面](editing.md)。標記在 `Editing/Markup`，是 `EditState` 裡的一份清單，畫面與輸出用同一份畫法（`MarkupDrawing`），見 [標記的程式介面](markup.md)。

## 工作空間與保存

複製與搬移進資料夾（`FileTransfer`）、工作空間的清單、資料夾瀏覽、`HistoryStore` 與 `WorkspaceSettings` 的簽名與用法在 [工作空間與保存的程式介面](workspace-internals.md)。

## 除錯與量測

除錯版（`#if DEBUG`）才有，參數的完整清單在 [開發文件](development.md)：

- `--isolated`：設定與資料寫到指定的資料夾。
- `--snapshot`：把視窗擺成指定狀態、存成 PNG 後結束。
- `--selftest`：在真正的 App 裡跑一遍主要流程。
- `--bench-decode`：逐張量測解碼時間與記憶體尖峰，輸出 JSON。
- `--bench-export`：量測輸出成各種格式的時間與記憶體。
- `--bench-ui`：在真正的視窗裡量測切換、開檔、記憶體與主執行緒停頓（規格 P1 到 P5），以及加入、網格與工作空間分頁、編輯與標記（E1 到 E3、K1 到 K3）。
