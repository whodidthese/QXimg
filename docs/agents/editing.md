# QXimg 編輯與輸出的程式介面

> 狀態：Active。各節是現況。
> 權威範圍：`QXimg/Editing` 的型別、簽名、用法與容易用錯的地方，`EditSettings`，以及它們怎麼接到 `AppState`、畫布與編輯面板。行為的規則在 [編輯規格](../contracts/edit-spec.md)；把檔案寫進資料夾在 [工作空間與保存的程式介面](workspace-internals.md)。

什麼時候讀：碰裁切、旋轉、匯出，或要從原檔產生新的圖檔之前。標記（`Editing/Markup`）的型別、畫法與畫布上的操作在 [標記的程式介面](markup.md)。

| 檔案 | 內容 |
| --- | --- |
| `CropGeometry.swift` | `CropRect`、`Rotation`、`CropRatio`、`CropHandle`、`CropDrag`（含點擊判定）、`CropSizes`（某個比例可用的框的大小） |
| `CropOverlayGeometry.swift` | 裁切框在畫布上的位置：框、變暗的範圍、三等分線、控制點。純函式 |
| `EditState.swift` | 一張圖的編輯內容與每一種操作。純函式 |
| `OutputFormat.swift` | 格式的能力與副檔名、格式與尺寸的選擇、`ExportSettings` |
| `ExportPlan.swift` | `ExportSource`（原檔的資訊）、`ExportPlan`（輸出的預告）、`ExportError` |
| `PixelTransform.swift` | EXIF 方向與使用者的旋轉合併成一次轉換 |
| `Bitmap.swift` | 像素的解壓、鋪白、切出一塊、縮放、旋轉（vImage） |
| `ImageExporter.swift` | 解碼、處理、編碼、寫到指定的路徑，或回傳 PNG 的資料 |
| `Markup/` | 標記，見 [標記的程式介面](markup.md) |

## 編輯狀態

`EditState` 是 `Sendable`、`Equatable` 的值，每個操作回傳新的值，整個值可以直接放進復原紀錄。

```swift
let state = EditState(imageSize: decoded.pixelSize, ratio: 記住的比例)   // 框是這個比例下最大、置中的
state.rotation; state.crop; state.ratio
state.canvasSize          // 旋轉之後的圖片尺寸，crop 的座標以它為準
state.isCropped           // 框等於整張圖就是沒有裁切
state.markups             // 標記，座標和 crop 相同；旋轉時跟著轉，裁切不影響它
state.hasEdits            // 有旋轉、裁切或標記
state.rotatedLeft(); state.rotatedRight(); state.with(ratio: .square); state.reset()

// 拖曳。point 以圖片的左上角為原點、y 向下、單位是畫面的點；scale 是一個像素在畫面上幾點
let drag = CropDrag.hit(at: point, crop: state.crop, scale: scale, radius: 12)   // .resize(控制點)、.move，或 nil（改做平移）
let start = state                                                                  // 按下時記住
state = start.dragging(drag, by: CGSize(width: dx / scale, height: dy / scale))    // 每次移動都從 start 算
state = start                                                                      // Esc
CropHandle.topLeft.position(on: state.crop)                                        // 畫控制點用，單位是像素
```

- **`dragging` 一定要對按下時的狀態呼叫**，位移是從按下到現在的總和。接在上一次的結果後面會累積誤差，也會在碰到邊界後對不上指標。
- `imageSize` 是套用 EXIF 方向之後的**原圖**尺寸（`DecodedImage.pixelSize`），不是顯示用影像的寬高。
- `crop` 就是會輸出的範圍，不必再取整。面板的寬高直接讀 `state.crop`。
- 旋轉會把 `ratio` 換成對應的（4:3 變 3:4）。面板記住的比例要跟著 `state.ratio` 更新。
- 固定比例拖邊時另一個方向以中心對稱，框的上緣或下緣貼著圖片時，拖左右兩邊就不能再變大。拖角不受影響。
- 拖角時，指標的位置投影到框的對角線上，所以只往一個方向拖，框也會連續變化。
- `with(ratio:)` 選了相同的比例時回傳原來的值；`reset()` 已經是最大時也一樣。用 `!=` 判斷要不要記一步復原。
- 很窄的圖（短邊放不下 16 像素的固定比例框）用放得下的最大框，會小於 16 像素；連一個單位都放不下時是最接近比例的整數框。
- 框在畫面上很小時，每個控制點往內最多佔三分之一，中間仍然可以移動。

## 輸出

```swift
let source = try await ExportSource.load(path: path, frame: 動畫的第幾格或 nil)     // 換圖後在背景讀一次，不解碼
let plan = ExportPlan(source: source, edit: 面板開著 ? state : nil, settings: editSettings.exportSettings)
plan.outputSize; plan.format; plan.fileName      // 面板的「1600 × 1200 · JPEG」
plan.markups                                      // 由 edit 帶進來
plan.problem                                      // 不用解碼就知道的原因：超過 2.5 億像素、超過格式的單邊上限
```

匯出是「預告 → 寫進資料夾 → 還原」：

```swift
let result = try await NewFile.create(named: plan.fileName, in: folder) { temporary in
    try await ImageExporter.write(plan, from: path, frame: frame, to: temporary)
}
let trashed = try await FileOperations.trash(result)      // ⌘Z
try await FileOperations.restore(trashed)                 // ⇧⌘Z
```

另存：`NewFile.create(named: plan.format.fileName(from: 使用者填的名稱), in: 選的資料夾)`，撞名時回傳的檔名會有編號。

- 預告與輸出用同一個 `ExportPlan`，寬高與格式一定相同。使用者按下匯出的那一刻建立 `plan`，之後的換圖與調整就不影響它。
- `ImageExporter.pngData(plan, from: path, frame: frame)` 不寫檔，回傳 PNG 的 `Data`（⌘C 拷貝編輯後的圖片用）。和 `write` 走同一條路，不管 `plan.format` 是什麼。
- `ImageExporter.write` 在背景執行，取消呼叫它的 `Task` 會在下一個步驟之間停下（解碼、編碼本身不能中斷）。`url` 必須還沒有檔案；失敗與取消不留檔案。
- 錯誤有三類：`ExportError`（原檔與格式的問題）、`FileOperationError`（寫入的問題）、`CancellationError`。
- `FileOperationError.sourceChanged` 是原檔在顯示之後被換成另一種尺寸，裁切框已經對不上。
- **一次只做一張**：一張 2.5 億像素的圖要用 2 到 3 GB 記憶體。
- 編碼的緩衝區先留了足夠的容量（沒寫到的部分不佔實際的記憶體），連續匯出才不會越用越多；量到的數字在[量測結果](measurements.md)的「輸出的時間」，原因在[開發文件](development.md)的「已知的坑」。
- App 在背景久了會被系統放慢（App Nap），輸出會慢好幾倍（量過 2 到 6 倍）。匯出期間用 `ProcessInfo.beginActivity`。
- `frame` 只給動畫圖用。不是動畫時傳 `nil`，多尺寸的 ICO 等檔案才會用系統指定的主要影像。

### 格式

| | JPEG | PNG | HEIC | AVIF | TIFF |
| --- | --- | --- | --- | --- | --- |
| 品質 | 有 | — | 有 | 有 | —（LZW） |
| 透明度 | 鋪白 | 保留 | 保留 | 保留 | 保留 |
| 16 位元 | — | 保留 | — | — | 保留 |
| 單邊上限 | 65,535 | 200,000 | 131,072 | 131,072 | 200,000 |

- 能寫哪些看 `OutputFormat.writable`（執行時查系統）。選的格式不能寫時，`ExportPlan` 當成「與原檔相同」。
- JPEG 的上限是格式的規定；其他的是 macOS 27 實測，HEIC 與 AVIF 超過就寫不出來，PNG 與 TIFF 寫得出來但系統讀不回來。
- 「與原檔相同」看檔案內容的型別，不看副檔名：內容是 PNG 的 `a.jpg` 會輸出成 `a.png`。
- HEIC 與 AVIF 存成灰階加透明度時，系統讀不回來，所以灰階而且有透明度的圖在這兩種格式會變成 sRGB。

### 像素怎麼處理

順序是：解碼 → 裁切 → 換成 8 或 16 位元 → 鋪白 → 標記 → 縮小 → 套用方向與旋轉 → 編碼。有馬賽克時，裁切先多留被切到的格子，加完標記再切掉。標記的部分見 [標記的程式介面](markup.md) 的「輸出」。

- **不要用 `CGContext` 處理有透明度的圖**：它只接受預乘的格式，半透明的像素會失真。`Bitmap` 維持檔案原本的存法。
- 解碼用 `CGImageSourceCreateImageAtIndex`，不套用方向。動畫也用它，得到的是合成好的整格；`AnimationDecoder` 走縮圖功能，半透明的像素會變成預乘的，只給播放用。
- 沒有描述檔的圖，ImageIO 給的已經是 sRGB 或灰階 Gamma 2.2。
- 超過 8 位元的來源（包含 10 位元的 HEIC）輸出 PNG 或 TIFF 時是 16 位元。
- 有透明度的圖縮小時，改用預乘、只佔一半範圍的 16 位元計算，邊緣才不會多一圈亮邊。
- `outputProperties` 只列出要寫的。**不要把來源的屬性字典傳給輸出**，裡面有拍攝資訊與位置。
- 輸出的 JPEG、PNG、HEIC、AVIF 裡仍有一小段 EXIF，是 ImageIO 自己寫的，只有寬高、色彩空間與 DPI（HEIC 與 AVIF 的 DPI 只能存在那裡）。

## 設定

```swift
let settings = EditSettings(defaults: AppEnvironment.defaults)     // @MainActor @Observable，整個 App 一個
settings.sizeMode; settings.longSide; settings.percent              // .original／.longSide／.percent；預設 2048、50
settings.format; settings.quality                                   // FormatChoice，預設 .original；品質預設 90
settings.saveFolder                                                 // 上次另存的資料夾，沒有是 nil；不檢查還在不在
settings.exportSettings                                             // 交給 ExportPlan
```

- 直接指定就會保存。輸入欄位的範圍用 `longSideRange`、`percentRange`、`qualityRange`；超出範圍的值會存進去，但 `exportSettings` 會限制，下次啟動回到預設。
- 比例與面板的開關不在這裡，它們不保存。

## 接到 App

`App/AppState+Edit.swift`，面板是 `Views/EditPanel.swift`。

### 編輯狀態

- `AppState.edit` 屬於 `displayed` 那一張，面板關著或沒有圖片時是 `nil`。`cropRatio` 是執行期間記住的比例，跟著 `edit.ratio` 走。
- `startEditing()` 丟掉舊的、從頭開始。`present`、`presentFailure`、`showNothing` 與面板開關都經過它。例外：同一個檔案被外部改寫而且尺寸相同時，編輯留著。改名也留著。標記還沒輸出時，會離開這張圖的操作先經過 `confirmLeaving`（見 [標記的程式介面](markup.md)）。
- 切換途中畫面上還是舊圖（`displayed.item != current`），這時裁切不作用；旋轉記在 `pendingTurns`，新圖出現後才轉。網格裡按旋轉也走這條路。
- `exportInput` 是背景讀好的 `ExportSource`，附上屬於哪一張的哪一格；`exportPreview` 是面板顯示的 `ExportPlan`。
- 打開面板、或面板開著時換到動畫圖，用 `AnimationPlayer.pause()`：它會繼續把檔案打開，才知道有幾格、可以換格。關閉面板不會自動繼續播放。

### 復原

- 換比例、重設、旋轉、一次拖曳與標記的每一次變動各是一個 `EditStep`（前後兩個 `EditState`），登記在 `AppState.undoManager`，和 `FileChange` 同一個順序。
- `UndoManager` 不會留住對象，所以另外放在 `editSteps`。`startEditing()` 對每一個呼叫 `removeAllActions(withTarget:)`，復原與重做兩邊的編輯都會消失，檔案操作的先後不變，也不會留下按了沒反應的空步驟。
- 拖裁切框的途中 `edit` 一直在變，但只在放開時記一步（標記的拖曳放開才改 `edit`）。Esc、⌘Z 與 ⇧⌘Z 在拖曳途中都只取消這一次拖曳。
- 拖曳途中面板只重算顯示尺寸的小檢視（`CropSizeText` 等）。讀 `edit` 的檢視要小，不要讓整個面板跟著重算。

### 畫布

- `ImageCanvas.show(…, edit:)` 換圖時一起給，之後的改變用 `setEdit`。
- **旋轉**是 `ImageLayer` 的 `affineTransform`，像素不動；文件 view 的大小與交給 `CanvasGeometry` 的 `pixelSize` 都是轉過的，倍率、置中與邊界不用另外處理。畫面中心跟著同一個圖片位置轉。換成完整解析度只換 `contents`，轉換不變。
- **裁切框**是 `CropOverlayView`：蓋在捲動區上、不參與點擊，全部是沒有隱含動畫的單色 `CALayer`，位置由 `CropOverlayGeometry` 算。變暗的範圍只算到畫布邊緣，倍率很高時才不會有幾十萬點寬的圖層。
- 「符合視窗」的留白是 `CanvasGeometry.fitMargin`，`edit` 不是 `nil` 時才是 20。
- 滑鼠按下時先看標記，再問 `cropDrag(at:)`，`nil` 才平移。框就是整張圖時沒有地方可以移動，在框內拖曳是平移。
- 拖曳的位移用圖片的像素算，不是畫面的點，所以拖到一半捲動或縮放也對得上。

### 匯出

- `makeExportRequest()` 在按下的那一刻記住圖片、第幾格、編輯與設定。`exportInput` 還沒讀好、或面板關著時，在佇列裡才讀原檔的資訊；圖還沒顯示出來時，框依記住的比例放。
- `export(_:named:to:)` 排進 `fileTask`，一次一張。從按下起就用 `beginActivity`，300 毫秒後 `isExportingSlowly` 才是 `true`。
- 成功後登記 `FileChange(.export(位置, trashed: nil))`：還原是丟進垃圾桶並記下位置，重做是放回。放回後畫面留在原圖。
- 匯出、另存或 ⌘C 成功後用 `noteSaved` 記下當時的標記，離開時才不會問。
- 工作裡只留路徑、格數、設定與編輯，不留影像或輸出的資料。
- 錯誤的文字在 `ExportError.message` 與 `reportExport`。
- 按 ⌘E 不放只匯出一次（`isKeyRepeat`）。數值欄位裡還沒按 Return 的內容會先套用。

### 另存

- 先在背景讀原檔的資訊與上次的資料夾還在不在，再用 sheet 顯示 `NSSavePanel`（`runSavePanel` 可以替換）。
- 不設定 `allowedContentTypes`：設了系統會自己處理副檔名，和規格的規則不同。
- `SavePanelNaming` 是對話框的 delegate。按下儲存時，系統先問它要用什麼名稱，再檢查有沒有同名檔；它在這時換成格式的副檔名並加上編號，所以系統不會問「要取代嗎」。就算問了、使用者也按了取代，`NewFile` 仍然只會存成加編號的檔名。

### 輸入欄位

`NumberField` 包 `NSTextField`：打字時只留數字，Return 或離開欄位才套用並夾到範圍，Esc 放棄。Return 之後把焦點交出去，單鍵快捷鍵才會恢復作用。
