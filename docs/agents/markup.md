# QXimg 標記的程式介面

> 狀態：Active。各節是現況。已經接到畫布、面板、選單與快捷鍵；還沒有的是文字的輸入、離開圖片前的詢問、⌘C 拷貝編輯後的圖片。
> 權威範圍：`QXimg/Editing/Markup` 的型別、簽名、用法與容易用錯的地方，標記怎麼畫、怎麼進到輸出，以及怎麼接到 `AppState` 與畫布。行為的規則在 [標記規格](../contracts/markup-spec.md)；裁切、旋轉與輸出的流程在 [編輯與輸出的程式介面](editing.md)。

什麼時候讀：碰標記的工具、選取、文字、馬賽克，或改標記在輸出裡的樣子之前。

| 檔案 | 內容 |
| --- | --- |
| `Markup.swift` | `Markup`（一個物件）、`MarkupShape`、`MarkupTool`、座標型別、旋轉、換樣式 |
| `MarkupMetrics.swift` | 八種顏色、三級大小、由長邊算出的粗細、字級與格子 |
| `MarkupDraft.swift` | 正在畫的一筆、`Markup.text`、限制在圖片內與 Shift 的計算（`MarkupGeometry`） |
| `MarkupEditing.swift` | 控制點、移動、調整、改文字 |
| `MarkupHitTest.swift` | 點到哪個物件、哪個控制點 |
| `MarkupStroke.swift` | 手繪的精簡與平滑（`StrokeCurve`） |
| `MarkupTextLayout.swift` | 文字的排版與字體 |
| `MarkupDrawing.swift` | 每個物件的 `CGPath` 與樣式、畫進 `CGContext` |
| `Mosaic.swift` | 格子的位置（`MosaicGrid`）、畫面用的 `MosaicPreview` |
| `MarkupToolChoice.swift` | 介面上的九個工具（含「選取」）與按鍵 |
| `MarkupSelectionGeometry.swift` | 選取的外框與控制點在畫布上的位置 |
| `Bitmap+Markup.swift` | 輸出時把標記疊到像素上 |

## 座標

- 單位是**旋轉之後、裁切之前**的圖片像素，左上角為原點、y 向下，和 `EditState.crop` 相同。參數 `canvas` 一律傳 `state.canvasSize`，不是裁切後的尺寸，也不是顯示用影像的寬高。粗細與字級由它的長邊決定，旋轉不會改變。
- `MarkupPoint` 建立時對齊到 1/256 像素。這種數值在圖片的尺寸範圍內加減沒有捨入誤差，所以轉四次會完全相等。標記直接存目前方向的座標，`EditState.rotatedLeft()`、`rotatedRight()` 會一起轉。
- 馬賽克的範圍是整數的 `CropRect`。文字存左上角與排版好的外框大小，旋轉時中心跟著轉。

## 資料

```swift
markup.id        // UUID。移動、換樣式、改文字、旋轉、復原與重做之後都不變，用它記住選取的是哪一個
markup.tool; markup.shape
markup.style     // MarkupStyle(color:size:)，存的是「哪一種、哪一級」；馬賽克是 nil
markup.frame     // 幾何的範圍，不含線的粗細
markup.selectionFrame(in: canvas)     // 畫選取外框用，線條類往外加半條線

state.markups                          // 由下到上；馬賽克一律畫在最下面，順序用 state.markups.inDrawingOrder
state.adding(markup); state.replacing(markup); state.removing(id); state.markup(id)
state.hasEdits                         // 有旋轉、裁切或標記（⌘C 用）
```

- `EditState` 仍然是一個值，直接放進復原紀錄。`replacing` 用 `id` 找，找不到時不變。
- `MarkupTool` 只有八種物件，沒有「選取」；介面用 `MarkupToolChoice`。

## 畫

```swift
guard var draft = MarkupDraft(tool: tool, at: 圖片座標, style: style, canvas: state.canvasSize) else { return }  // 起點不在圖片內是 nil
draft.move(to: 圖片座標, shift: 有沒有按 Shift)     // 每次移動。Shift 變了而指標沒動時，用同一個位置再呼叫一次
draft.markup                                        // 目前的樣子；還沒離開起點時是 nil。拖曳期間 id 都相同
if let new = draft.finished(scale: scale) { state = state.adding(new) }     // 放開。拖不到 3 pt 是 nil
```

- `scale` 是圖片一個像素在畫面上幾點，全部的函式都一樣。
- 箭頭與直線按 Shift 時，斜的長度取兩個方向的平均。矩形類按 Shift 時邊長取較長的那個方向，受圖片限制。
- 矩形、橢圓、馬賽克每邊至少 1 像素。馬賽克的範圍往外取整：碰到的像素都算在內。
- 手繪時按 Shift 是直線，放開 Shift 回到畫過的線（期間經過的點照記）。

### 手繪的線

- 加點時去掉離前一點不到粗細四分之一的，最後一點永遠是指標的位置。加一個點的時間和已經有幾個點無關。
- 存的是經過的點，畫的時候才平滑：每一點往前後兩點的中間挪一點（最多粗細的四分之一），再用 centripetal Catmull-Rom 曲線通過。線離指標經過的點不超過粗細的一半。
- 所以改大小之後曲線會有很小的差別；點很稀疏時（很快地拖），轉角會是圓弧。

## 選取與修改

```swift
state.markups.hit(at: point, scale: scale, canvas: canvas)      // 點到哪一個物件，nil 是空白處
selected.handle(at: point, scale: scale)                         // 點到選取物件的哪個控制點，nil 就再問上面那個
selected.handles                                                 // [(handle, position)]，畫控制點用，單位是像素

let start = selected                                             // 按下時記住
state = state.replacing(start.moved(by: 總位移, in: canvas))
state = state.replacing(start.resized(handle, by: 總位移, shift: shift, in: canvas))
state = state.replacing(start)                                   // Esc

selected.with(color: .blue); selected.with(size: .large, in: canvas)
selected.with(text: 新內容, in: canvas)                           // nil：沒有看得到的字，要刪除
```

- **`moved` 與 `resized` 一定要對按下時的物件呼叫**，位移是從按下到現在的總和，單位是圖片的像素。
- 沒有變化時回傳相等的值，用 `!=` 判斷要不要記復原。
- 點擊從線的**邊緣**往外算 6 pt，不是從中心線，粗的線才整條都點得到。
- 控制點的感應半徑是 12 pt，和裁切框相同。物件在畫面上很小時會縮小，讓線的中段與每一邊仍有地方可以按住移動。
- 調整時可以拖過對邊，`handle` 不必換。Shift 拖邊時，另一個方向以中心對稱。
- 線的兩端拖到疊在一起時留 1 像素。
- 移動、限制都只看 `frame`：線的粗細可以有一半在圖片外。
- 文字可以在圖片外，但一移動就會照規格推回來（位移是零時不動）。

## 文字

```swift
let layout = MarkupTextLayout(content, fontSize: MarkupMetrics(canvas: canvas).fontSize(style.size))
layout.size; layout.lineHeight; layout.lines     // 外框、行高、每一行的 text、top、baseline、width；空字串是寬 0、高一行
layout.font as NSFont                            // 輸入框的字體，就是 NSFont.boldSystemFont(ofSize:)
Markup.text(content, at: 點的位置, style: style, canvas: canvas)     // 沒有看得到的字（只有空白與換行）是 nil
```

- **一律用圖片像素的字級排版，再把整個檢視縮放到畫面的大小**（圖層的轉換或 `scaleUnitSquare`）。系統字體在不同字級的字距不同，直接用畫面上的字級，寬度會和輸出對不上。表情符號的字寬也不和字級成正比。
- 每一行一樣高，和有沒有中文、表情符號無關。輸入框要設 `NSParagraphStyle` 的 `minimumLineHeight`、`maximumLineHeight` 都是 `layout.lineHeight`，`lineFragmentPadding` 與 `textContainerInset` 是 0，也不自動換行。
- **輸入框用 TextKit 2**（`NSTextView(usingTextLayoutManager: true)`）。同樣的設定，TextKit 2 的基線和這裡相差不到 0.1 像素；TextKit 1 的中文行約低字級的 7%、空白行約 21%（macOS 27，只用排版物件比對過，沒有看過真的輸入框）。碰到 `layoutManager` 會讓 `NSTextView` 換回 TextKit 1。
- Tab 的寬度沒有特別處理，和輸入框可能不同。

## 畫法

輸出與畫面都用 `MarkupDrawing`，兩邊才會一致。

```swift
// 一次畫全部。context 要先轉成「圖片的像素、左上角為原點、y 向下」
state.markups.draw(in: context, canvas: canvas, mosaics: previews)      // previews: [Markup.ID: MosaicPreview]

// 或給 CAShapeLayer
let drawing = MarkupDrawing(markup, canvas: canvas)      // 馬賽克是 nil
drawing.path                  // 像素座標，圖層用 affineTransform 縮放
drawing.lineWidth             // nil：填滿 path（箭頭、文字，nonzero）；否則沿 path 畫線、不填色
drawing.lineCap; drawing.lineJoin; drawing.color.cgColor(); drawing.opacity
drawing.hasColorGlyphs        // 有表情符號：path 裡沒有它們，要改用 drawing.draw(in:)
```

- `CAShapeLayer` 的 `fillColor` 預設是黑色，畫線的要設成 `nil`。螢光筆的不透明度設在 `strokeColor` 或圖層的 `opacity`，不要兩邊都設。
- 箭頭的頭長與寬都是粗細的 5 倍；整個箭頭比頭短時沒有桿子，頭等比例縮小。整個箭頭是一條外框，填色一次畫完。
- 矩形的角是直角，其他線條是圓的。線的中心在 `frame` 上，粗細往兩邊各一半。
- 文字畫的是字的外框路徑，不用系統的文字繪製，後者會依畫面調整筆畫。
- 建立 `MarkupDrawing` 要排版或算曲線，內容沒變時留著重用，不要每一格畫面重做。

### 馬賽克的預覽

```swift
let preview = await MosaicPreview.make(rect: rect, image: decoded.image, imageSize: state.imageSize, rotation: state.rotation)
```

- 在背景計算，取消時是 `nil`。`image` 是**還沒旋轉**的顯示用影像，可以比原圖小；`rect` 是旋轉之後的座標。
- 結果是一格一個像素的小圖。放在 `preview.frame`，用最近點放大（`magnificationFilter = .nearest`），再用 `preview.clip` 裁掉最右與最下多出來的部分。直接把小圖撐滿 `clip`，格子的大小就不對。
- 格子的位置與大小和輸出相同；`image` 比原圖小時顏色只是接近。
- 旋轉之後格子從新的左上角重新排，要重新計算。動畫換格、換成完整解析度之後也是。
- 數字在[量測結果](measurements.md)。

## 接到 App

狀態與操作在 `App/AppState+Markup.swift`，畫布在 `Views/ImageCanvasView.swift` 與 `Views/MarkupCanvas.swift`，面板在 `Views/MarkupSection.swift`。

### 狀態

- `markupTool`：打開或關掉面板都回到 `.select`，換圖時留著。`markupSelection` 只有 `id`、種類與樣式，移動時不變，面板與選單才不會跟著重算；`edit` 每次改變後由 `syncMarkupSelection()` 更新，物件不在就清掉。
- `markupSettings`（`MarkupSettings`）是之後新物件的樣式。面板讀 `markupStyle`：有選取時是那個物件的。
- `markupDrag` 是正在畫、移動或調整的那一個。**放開之前不動 `edit`**，畫布另外畫 `markupDrag.markup`；放開時用 `change(to:from:)` 記一步。裁切的拖曳則會一直改 `edit`。`isDraggingEdit`、`cancelEditDrag()` 兩種都管，拖曳中其他調整不作用。
- 復原沿用 `EditStep`，`startEditing()` 丟掉標記與步驟。

### 畫布

- `MarkupRenderer` 的圖層放在文件 view 裡、圖片之上，座標是圖片像素，用一個 `affineTransform` 換算。縮放、捲動與裁切框的拖曳都不必碰它；`CAShapeLayer` 在任何倍率都清楚。只重算 `Markup` 有變的物件。
- 有表情符號的文字畫成一張圖當圖層內容，長邊最多 2048 像素，再放大會比輸出模糊。
- 馬賽克每個物件一次算一個，算的期間又變了就只補算最後一次。
- 外框與控制點是 `MarkupSelectionView`，在裁切框之上，跟著 `updateCropOverlay()` 更新。
- `mouseDown` 的順序：畫圖的工具 → `markupTarget(at:)`（控制點、物件）→ 點兩下縮放 → 裁切 → 平移。空白處要沒有拖動就放開才取消選取。
- `cacheDisplay` 不套用最近點放大，截圖裡的馬賽克是模糊的；自我測試用 `CARenderer` 檢查真正的樣子。

### 接下一步的地方

- **文字工具**：從 `MarkupToolChoice.available` 的排除拿掉，面板、選單與 `T` 就會出現；`beginDrawing` 對文字會是 `nil`，要在 `mouseDown` 的那一段另外處理。輸入框放進文件 view，或疊在 `selectionOverlay` 的位置並跟著 `positionChanged()` 移動。點兩下文字目前是選取，接在 `beginMarkupDrag(at:)`。焦點是 `NSText` 時單鍵快捷鍵已經不作用。
- **離開前詢問**：會丟掉標記的入口是 `show(at:)`、`open(urls:)`、`setEditPanel(false)`、`enterGrid()`、丟垃圾桶與搬移、關閉視窗與結束 App。`startEditing()` 是丟掉的那一刻，太晚了。還沒有「上次匯出之後又改過」的記錄。
- **⌘C**：`copyImage()`（`AppState+Files.swift`），用 `state.hasEdits` 判斷，`makeExportRequest()` 與 `ImageExporter.pngData` 產生內容。

## 輸出

`ExportPlan.markups` 由 `EditState` 帶進來，`ImageExporter.write` 與 `pngData` 走同一條路：

解碼（裁切的範圍，加上被它切到的馬賽克格子）→ 換成 8 或 16 位元 → 鋪白 → 馬賽克 → 其他標記 → 切成裁切的範圍 → 縮小 → 套用方向與旋轉 → 編碼。

- **馬賽克**：把格子換算到儲存的方向，在原本的存法上平均。有透明度時用預乘的值平均。全部的馬賽克先算好平均才填，重疊時才都是從原圖算的，上面的蓋住下面的。整格的像素都寫過，沒有原本的值留下來。
- **其他標記**：畫在 512×512 的透明 `CGContext`（16 位元、預乘、圖片的色彩空間），再自己疊到像素上；完全透明的像素不碰，所以沒蓋到的一個值都不變。分塊一律是旋轉之後的方向，從圖的左上角排起，再依位址換算到儲存的方向，所以裁切、EXIF 方向與旋轉都不影響抗鋸齒，字也不會鏡像。記憶體只多一塊（2 MB）。
- 顏色由 CoreGraphics 從 sRGB 換算到圖片的色彩空間。灰階的圖、描述檔只能讀不能寫的圖，有馬賽克以外的標記時先轉成 sRGB；看的是有沒有標記，不管它在不在裁切框內。
- 解出來的尺寸和檔頭差幾個像素時（部分 RAW），標記照比例換算。
- 同一條線畫在大小不同的 `CGContext` 裡，CoreGraphics 給邊緣像素的覆蓋率偶爾差 1/255。比對畫面與輸出時要容許這個差。
