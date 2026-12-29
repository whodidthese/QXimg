# QXimg 開發與維護

> 狀態：Active
> 權威範圍：建置、測試與除錯參數、測試圖的內容、字串目錄的做法、開發時已知的坑

## 環境

需要 Xcode 26 以上（程式用到 Swift 6.2 的語法）與 `brew install xcodegen`。目前在 macOS 27、Xcode 27.3 上驗證過。

`QXimg.xcodeproj` 由 `project.yml` 產生。用 Xcode 開發時，增減檔案後要重新執行 `xcodegen generate`；`Scripts/build.sh` 每次都會自己做。

## 指令

| 指令 | 做什麼 | 怎麼看結果 |
|---|---|---|
| `Scripts/build.sh Debug` | 只建置目前這台 Mac 的架構 | 只印「已建置」就是成功而且沒有警告；有警告會列在前面 |
| `Scripts/build.sh` | Release，`arm64` 與 `x86_64` | 成品在 `dist/QXimg.app` |
| `Scripts/release.sh --local-test` | 用本機簽章走一次發佈的建置、檢查與打包 | 最後印出 `dist/QXimg-<版本>-local-test.dmg` 的大小與 sha256 |
| `Scripts/release.sh --skip-notarize` | 用 Developer ID 簽章與打包，不公證。**只能由 Owner 執行** | 見[發佈流程](release.md) |
| `Scripts/release.sh` | 正式發佈：簽章、公證與製作 DMG。**只能由 Owner 執行** | 見[發佈流程](release.md) |
| `Scripts/build.sh test` | 單元測試 | 最後一行 `Executed n tests, with 0 failures` |
| `Scripts/selftest.sh [-v] [--lang 語言]` | 在真正的 App 裡跑主要流程 | 最後一行 `SELFTEST n passed, 0 failed`；全部輸出在 `build/selftest/output.txt` |
| `Scripts/snapshots.sh 語言 輸出資料夾` | 拍一組標準畫面 | 圖要自己打開看；選單文字在 `menu.txt` |
| `Scripts/bench.sh decode [資料夾…]` | 逐張量測解碼時間與記憶體尖峰 | 印出表格；原始數字在 `build/bench/decode.json` |
| `Scripts/bench.sh ui` | 在真正的視窗裡量測切換、開檔、記憶體與主執行緒停頓，約 1 分鐘 | 印出摘要；原始數字在 `build/bench/ui.json` |
| `Scripts/bench.sh panel` | 和 `ui` 相同的項目，但側邊面板開著 | 原始數字在 `build/bench/panel.json` |
| `Scripts/bench.sh workspace` | 加入 200 MB 的檔案、1 萬張的網格、1000 個檔案的工作空間分頁，約 2 分鐘 | 原始數字在 `build/bench/workspace.json` |
| `Scripts/bench.sh edit` | 拖曳裁切框、旋轉、匯出、⌘C、標記（K1 到 K3）與打字，約 1 分半鐘 | 原始數字在 `build/bench/edit.json` |
| `Scripts/bench.sh export` | `large/` 的每張圖輸出成各種格式的時間與記憶體，加上標記的 K4 與計算時間，約 1 分鐘 | 印出表格；原始數字在 `build/bench/export.json` |
| `Scripts/check-strings.sh` | 檢查四種語言的翻譯有沒有缺漏 | 每個目錄都是「0 個問題」 |
| `swift Scripts/make-icon.swift` | 重新產生 App Icon（見「App Icon」） | 印出寫入的張數；圖要自己打開看 |
| `Scripts/make-test-samples.sh [資料夾] [--force]` | 產生測試圖，已存在的略過 | 測試腳本會自己呼叫；改了產生器要自己加 `--force` |

- 建置失敗或要看完整輸出時，看 `build/xcodebuild.log`。
- 警告只會列出這次有重新編譯到的檔案。要確認整個專案沒有警告，先刪掉 `build/DerivedData` 再建置。
- 單元測試的 target 直接編入 `QXimg/Imaging`、`QXimg/Editing`、`QXimg/Files`、`QXimg/Layout` 與 `QXimg/Stores`，不啟動 App。所以這些資料夾不能 import SwiftUI，也不能用到 `AppState`、`AppEnvironment` 等 App 的型別。

## 執行 App 的規則

- 只透過 `selftest.sh`、`snapshots.sh` 與 `bench.sh` 執行除錯版。需要別的參數組合時，照腳本的寫法用 `open -g -n -W --stderr <檔案> -a <App> --args …`，並且帶 `--isolated`。
- 要給 App 讀的檔案放在暫存資料夾。除錯版與 `xctest` 沒有「文件」與外接磁碟的存取權限，直接讀專案裡的檔案會卡在系統的詢問視窗，看起來像當掉。腳本已經處理；單元測試的建置成品因此在 `$TMPDIR/qximg-unit-tests`，不在 `build/`。
- 從 Xcode 直接按「Test」時沒有上述處理，專案若在外接磁碟，第一次會跳出詢問。
- 執行完用 `lsregister -u` 取消登記，Finder 的「打開方式」才不會出現重複的 QXimg（腳本已經處理）。
- 除錯版的 Bundle ID 是 `com.hotsteed.qximg.debug`，和已安裝的正式版不共用設定。

## 除錯參數

只有除錯版有，完整說明在 `QXimg/App/DebugHarness.swift` 開頭。

| 參數 | 作用 |
|---|---|
| `--isolated <資料夾>` | 設定寫到 `<資料夾>/defaults.plist`，其他資料寫到 `<資料夾>/support`。同一個資料夾再啟動一次會沿用，可以用來測「記住上次的狀態」 |
| `--snapshot <png>` | 截視窗圖後結束 |
| `--open <路徑>` | 開檔，可重複，全部算成一次開檔要求 |
| `--appearance dark\|light`、`--window-size <寬>x<高>`、`--delay <秒>` | 外觀、整個視窗的大小（含標題列）、截圖前等多久 |
| `--show <檔名>`、`--zoom <百分比>`、`--frame <第幾格>` | 切到這一張、設定倍率、動畫暫停在這一格 |
| `--settings on\|restart` | 打開設定視窗，截圖改拍它；`restart` 是改了語言、出現「重新啟動」說明的樣子 |
| `--filmstrip on\|off`、`--full-screen-look on` | 縮圖列的開關、全螢幕的配色（不真的進入全螢幕） |
| `--visit <路徑>` | 在 `--open` 之前逐一打開，可重複，用來產生歷史 |
| `--workspace <資料夾>`、`--panel workspace\|folders\|history` | 選工作空間（不必存在）、打開側邊面板的分頁 |
| `--grid small\|medium\|large`、`--select <位置,位置…>` | 進入網格、選取（從 0 起算） |
| `--add on` | 把目前這張或選取的加入工作空間，會真的寫進 `--workspace` 的資料夾 |
| `--edit on` | 打開編輯面板 |
| `--crop-ratio <比例>`、`--rotate <次數>`、`--crop <x>,<y>,<寬>,<高>`、`--crop-drag on` | 先轉、再換比例、再擺裁切框（像素，只用在自由比例）；停在正在拖曳的樣子。要搭配 `--edit on` |
| `--markups on`、`--markup-tool <工具>`、`--markup-select <第幾個>` | 每種標記各放一個（`App/MarkupSamples.swift`）、選工具、選取（從 0 起算）。要搭配 `--edit on` |
| `--text-input <文字>` | 停在正在輸入文字的樣子，`/` 是換行。要搭配 `--edit on` |
| `--long-side <像素>`、`--percent <數字>`、`--format <格式>`、`--quality <數字>` | 輸出設定，要搭配 `--edit on` |
| `--export on` | 匯出目前這張，會真的寫進 `--workspace` 的資料夾或原圖旁 |
| `--then-open <路徑>` | 開檔之後再開一次，用來拍不支援的檔案的訊息 |
| `--trash on` | 把目前這張丟進垃圾桶，拍完放回 |
| `--present info\|rename\|discard`、`--rename-to <名稱>` | 打開資訊視窗、改名輸入框或放棄標記的詢問；填入名稱並送出 |
| `--menu <txt>` | 把選單的文字寫成檔案 |
| `--selftest <樣本> --selftest-work <資料夾>` | 跑 `SelfTest` |
| `--bench-ui <樣本> --bench-work <資料夾> --bench-out <json>`、`--bench-part closed\|panel\|workspace\|edit` | 跑 `UIBench` 的其中一部分 |
| `--bench-decode <資料夾> --bench-out <json>` | 量測資料夾第一層每張圖的解碼時間後結束，資料夾可重複 |
| `--bench-export <資料夾> --bench-out <json>` | 量測資料夾第一層每張圖輸出成各種格式的時間與記憶體後結束 |

- 每個參數都要帶值，落單的參數會被 AppKit 當成要開啟的文件。
- `--snapshot`、`--selftest`、`--bench-ui`、`--bench-decode` 與 `--bench-export` 沒有搭配 `--isolated` 會直接結束。超過 180 秒（`--bench-ui` 與 `--bench-export` 是 420 秒）沒跑完也會強制結束。
- 用到這些參數時，剪貼簿、Finder、打開與儲存對話框、放棄標記的詢問、搶焦點、重新啟動都換成替身，不影響正在使用這台 Mac 的人。垃圾桶是真的，所以測試檔名要含 UUID 或程序編號，用完放回再刪。
- 介面語言用 `-AppleLanguages "(zh-Hant)"` 指定，不要寫進設定。
- App 自己的設定一律經過 `AppEnvironment.defaults`。用 `UserDefaults.standard` 或沒指定 store 的 `@AppStorage`，隔離就會失效。

## 單元測試

| 檔案 | 測什麼 |
|---|---|
| `TestSamplesTests` | 測試圖本身是對的 |
| `ImageDecoderTests` | 格式判斷、解碼（方向、上限、色彩、錯誤）、`ImageInfo` |
| `ImagePipelineTests` | 去重、快取、預載、取消、優先順序。解碼換成 `FakeDecoder`，可以擋住解碼再檢查排程 |
| `AnimationTests` | 格數、延遲、循環、合成、目前格的計算 |
| `CanvasGeometryTests` | 倍率、留白、縮放錨點、置中、邊界、慣性、滑動換圖、旋轉後的位置、裁切框的位置；螢幕倍率 1 與 2 |
| `FolderListingTests` | 列資料夾、開啟要求、清單比對、插入位置、1 萬個檔案的時間 |
| `FolderWatcherTests`、`FileOperationsTests`、`FileNamingTests` | 監看、改名與垃圾桶、命名 |
| `FileTransferTests` | 複製與搬移進資料夾、撞名、同時寫入、中途失敗與取消、還原、一批處理；跨磁碟（APFS 與 exFAT 映像檔） |
| `FolderBrowserTests` | 子資料夾、上層鏈、讀不到的資料夾、不在的路徑、工作空間清單的排序 |
| `PanelAndGridGeometryTests` | 兩個面板打開時視窗往哪邊加寬、各種開關順序、網格的排列、方向鍵、捲動位置；螢幕倍率 1 與 2 |
| `NewFileTests` | 新檔寫進資料夾（撞名、同時寫入、失敗、取消）、暫存檔的清理（每一種差一點符合的名稱與種類） |
| `EditStateTests` | 裁切的規則（固定種子的大量拖曳加手算的例子）、換比例、旋轉、點擊判定；輸出尺寸、格式與檔名的決定 |
| `ImageExporterTests` | 輸出的像素逐點比對、方向、中繼資料、色彩、透明度、縮小、動畫格、單邊上限、錯誤與取消。測試圖大多在測試裡產生 |
| `MarkupTests` | 標記的大小表、建立、Shift、手繪的精簡與平滑、旋轉、點擊判定、控制點、移動與調整、文字的外框 |
| `MarkupExportTests` | 標記輸出後的像素：沒蓋到的不變、裁切、方向、馬賽克的平均、顏色與透明度、畫面與輸出一致、PNG 資料、馬賽克的預覽 |
| `MarkupInterfaceTests` | 標記的工具與按鍵、樣式的保存、選取的外框與控制點 |
| `MarkupTextInputTests` | 結束輸入的結果、換行與 Tab 的整理、輸入游標的位置、離開前要不要問 |
| `LanguageSettingsTests` | 系統的語言代碼對應到四種語言之一、語言設定的讀寫；重新啟動的小程序會等舊的程序結束、參數原封不動 |
| `StoreTests` | `HistoryStore`（去重、上限、合併寫入、壞掉的檔案）、`WorkspaceSettings` 與 `EditSettings` |

- 需要寫檔的測試繼承 `TemporaryFolderTestCase`；等待用 `waitUntil`（條件成立就繼續，逾時算失敗），不要用固定秒數。
- 測垃圾桶時檔名要含 UUID，並經由 `FileOperationsTests.trash` 丟棄，測試失敗時才會清掉。`FileTransferTests` 用自己的 `transfer`、`undo` 與 `cleanUp`。
- 跨磁碟的測試用 `hdiutil` 在暫存資料夾建立並掛載 24 MB 的映像檔，測完卸載。建立或掛載不了時會略過，總結的那一行會出現 `skipped`。測試途中被強制結束時，用 `hdiutil info` 找出路徑含 `qximg-tests-` 的，自己卸載。
- `FileTransfer.onStep`（只有除錯版）可以在複製到一半、換成最終名稱前、丟原檔前插入動作，用來製造搶名稱、寫滿與取消，不必靠時間差。
- 丟垃圾桶失敗的測試會讓 Foundation 在 log 裡印出錯誤與呼叫堆疊，是預期的。
- 測試的 log 裡會有 `ImageDecoder.swift … Thread running at … quality-of-service`：這是執行時的提示，指 ImageIO 解 HEIC 與 AVIF 時等待系統自己的執行緒，不是編譯警告。`build.sh test` 不會列出它。

## 自我測試

`Scripts/selftest.sh`，共 980 項，約 2 分鐘。檢視的部分在 `App/SelfTest.swift`，側邊面板、加入工作空間、歷史與網格在 `App/SelfTest+Workspace.swift`，編輯、匯出、另存與暫存檔的清理在 `App/SelfTest+Edit.swift`，標記在 `App/SelfTest+Markup.swift`，標記的文字輸入在 `App/SelfTest+MarkupText.swift`，離開前的詢問與拷貝編輯後的圖片在 `App/SelfTest+MarkupLeaving.swift`，設定視窗、全螢幕的外觀與面板控制項的寬度在 `App/SelfTest+Settings.swift`。

- 滑鼠用合成的 `NSEvent` 直接交給檢視，按鍵用 `press`，往外拖用 `app.startDrag` 攔下，選資料夾用 `app.chooseFolder`、儲存對話框用 `app.runSavePanel` 代替，「一天以前」用 `app.currentDate` 換掉現在的時間。
- 還原「加入」會把複本丟進垃圾桶。App 丟進垃圾桶的每一個檔案都經過 `app.didTrash` 記下位置，全部測完後逐一刪掉。**途中強制結束 App 會留下它們**，檔名是 `a1-`、`m2-`、`g07-` 之類的開頭加 8 個十六進位字元（編輯的是 `e1-`、`f1-`、`s1-`、`u1-` 等，標記的是 `m1-`、`p-`、`r1-`），以及一個 `.qximg-<UUID>`。
- App 在背景時系統一律回答沒有主要視窗。「設定視窗在最前面」是把 `app.keyWindow` 換成替身；⌘W 分成選單項目與 `performClose` 兩段檢查。
- 設定視窗與面板標題的選單是 SwiftUI 畫的，用真的滑鼠事件點，選單打開後由 `MenuSpy` 記下內容再關掉。測試期間畫面上會閃一下選單。
- 標記的畫面和輸出逐點比對：`cacheDisplay` 截畫布，另外用 `CARenderer` 合成一次，後者才看得出馬賽克的最近點放大。沒有 Metal 時略過後者，在輸出裡記一行。
- 離開前的詢問用 `app.askToDiscard` 換成計數與指定的回答，每一個入口都測「取消後什麼都沒變」與「放棄後做完」。真正的對話框只檢查 `DiscardAlert.make()` 的按鈕。「結束 App」用 `app.replyToQuit` 攔下，不會真的結束。
- 輸入法用 `setMarkedText` 模擬選字中的狀態，沒有經過真的輸入法。
- 輸入框的還原以「系統處理過一個事件」分組。測試裡要分成兩步時用 `nextEvent()` 送一個空事件，只等時間不會分開。
- 最後一步是在設定視窗還開著、有還沒輸出的標記時關閉主視窗（替身回答「放棄」），App 要自己結束；30 秒內沒有結束算失敗。
- App 結束後，腳本會檢查結束前才記的一筆歷史有寫進檔案，以及結束前才按的匯出有完整寫完、沒有留下暫存檔。
- 全螢幕的行為用通知模擬，不真的進入全螢幕。

## 量測結果

`Scripts/bench.sh` 各種模式最近一次的數字與解讀在 [量測結果](measurements.md)。量測時不要同時建置或跑別的測試，整台 Mac 忙的時候數字會差很多。

## 測試圖

在 `build/test-samples`（不進版控），由 `Scripts/make-test-samples.swift` 產生，內容每次都相同。`QXimgTests/TestSamplesTests.swift` 會檢查它們的內容是對的。

| 資料夾 | 內容與用途 |
|---|---|
| `basic/` | 各種格式：`photo_3000x2000.jpg`；`alpha_800x600.png`（四周透明、圓形不透明、方塊半透明）；`small_64x48.png`；`wide_p3.png`（由左到右是 Display P3 的純紅、純綠、純藍）；`gray_16bit.tiff`（512×256）；`photo.heic`、`photo.avif`、`photo.bmp`（1200×800） |
| `orientation/` | `o1.jpg` 到 `o8.jpg`，EXIF 方向 1 到 8。正確套用後八張完全相同：300×200，左上紅、右上綠、左下藍、右下白。5 到 8 儲存的像素是 200×300 |
| `portrait/` | `portrait_2000x3000.jpg`：真正的直幅圖。和手機拍的一樣，像素存成 3000×2000、EXIF 方向 6，套用後是 2000×3000 |
| `animated/` | `anim.gif`：10 格，每格 0.1 秒，無限循環。`anim.png`：APNG 8 格，從第 1 格起依序是 0.1、0.2、0.1、0.2… 秒，用來確認有照每一格自己的延遲播放。`still.gif`：1 格。畫面上的數字是第幾格 |
| `naming/` | 排序與資料夾掃描：`img1`、`img2`、`img10`（自然排序）、大寫副檔名、中文與空白檔名、隱藏檔、`._img1.png`（AppleDouble，不是圖片）、`notes.txt`、`broken.jpg`（內容是亂碼）、`album.jpg/`（名稱像圖片的空資料夾）、`nested/inner.png` |
| `large/` | 解碼速度與記憶體：4800 萬像素的 JPEG、2400 萬像素的 HEIC、2500 萬像素的 PNG、`huge_20000x1200.png`（單邊超過 16384，超出單一 GPU 貼圖的上限） |

沒有 WebP：這個版本的 macOS 能讀但不能寫。

## 字串

- 原文是英文，程式裡寫英文，翻譯放在 `QXimg/Support/Localizable.xcstrings`；Finder 顯示的檔案類型名稱在 `InfoPlist.xcstrings`。有 en、zh-Hant、zh-Hans 與 ja，新增的字串四種都要有。
- 命令列建置不會自動同步字串目錄。新增或修改字串時，要自己加上條目、翻譯，以及給譯者看的說明（出現在哪裡、是什麼意思）。
- `Text("…")`、`Button("…")` 會自動查表；View 以外的字串用 `String(localized:)`；檔名這類不翻譯的用 `Text(verbatim:)`。
- 簡體中文與日文的用語以 macOS 為準，不從繁體中文轉換。系統 App 的對照表可以直接查：「預覽程式」等 App 是 `Contents/Resources/*.loctable`（二進位 plist，用 Python 的 `plistlib` 讀，語言代碼是 `zh_CN`、`ja`）；Finder 不是，要看 `Finder.app/Contents/Resources/<語言>.lproj/*.strings`，先用 `plutil -convert xml1` 轉換。系統沒有的詞先看 `../QXfc` 的字串目錄。
- 固定的用語：workspace 是工作区／ワークスペース，image 是图像／画像，filmstrip 是缩略图栏／サムネールバー，crop 是裁剪／切り取り，export 是导出／書き出す，undo 是撤销／取り消す，reset 是还原／リセット。簡體中文的「还原」是重設，不是 undo。
- 用 `-AppleLanguages` 指定語言啟動時，App 自己的設定裡沒有語言（`LanguageSettings` 讀到的是「跟隨系統」），所以設定視窗的語言選單不會顯示成那個語言，這是正常的。
- 改了字串或版面之後，四種語言各拍一組快照來看。最容易放不下的是側邊面板的三個分頁鈕（日文的字級會自動縮小）與輸出尺寸的三段。

## App Icon

圖示由 `Scripts/make-icon.swift` 畫出來，成品（10 張 PNG 與 `Contents.json`）在 `QXimg/Support/Assets.xcassets/AppIcon.appiconset`，要進版控。改圖樣時：

1. 改 `drawViewfinder`。16 與 32 像素各有自己的畫法，要分別調整。
2. `swift Scripts/make-icon.swift --sheet <png>` 看各尺寸的對照表，`--preview <png> [--size N]` 看單張。這兩個不動到專案裡的檔案。
3. 在專案根目錄執行 `swift Scripts/make-icon.swift` 寫進專案，再重新建置。

確認成品要看 `NSWorkspace.shared.icon(forFile:)` 交出來的圖，不要只看 PNG：系統會自己套上圓角與邊緣的亮線。Finder 與 Dock 會快取舊的圖示，看到舊圖不代表沒有換成功。

## 已知的坑

**SwiftUI 與 AppKit**

- 不要在主佇列的工作裡直接呼叫 `NSApp.terminate`：`.terminateLater` 會在裡面再跑一層事件迴圈，主佇列被外層佔住，等待的工作永遠不會完成。用 `RunLoop.main.perform`。
- `UndoManager` 預設把同一輪事件的登記併成一組。App 在背景時沒有事件，兩個檔案工作會變成一次復原（見架構文件的「狀態」）。
- SwiftUI 的 `.onDrop` 是一個疊在內容上、不參與點擊的檢視，用 `hitTest` 找不到。測試時依登記的拖放類型與範圍找。
- 接收拖放不要用 `.dropDestination(for: URL.self)`：一次拖多個檔案時，交出來的順序每次都不同。用 `.onDrop(of: [.fileURL])`，依 provider 的順序逐一取出。
- `NSOpenPanel` 設定 `allowedContentTypes` 時，會依類型把 `canChooseDirectories` 改掉。先設類型（要含 `.folder`），再設 `canChooseDirectories`。
- 選單項目不要依狀態停用，標題也不要隨狀態改變。App 在背景時選單的啟用狀態不會更新，停用中的項目會把快捷鍵吃掉而不執行。不能做的時候由動作自己判斷。
- SwiftUI 在視窗剛建立時還會再調整一次大小，所以 `WindowController` 會在下一輪再設定一次外框，之後才開始記錄。
- SwiftUI 分段的 `Picker` 寬度由最長的文字決定，短的不會撐滿，長的會把固定寬度的面板撐開；彈出選單的 `Picker` 在 macOS 26 以前也不能撐滿。面板裡用 `FullWidthSegments` 與 `FullWidthMenu`，大小要用 `.controlSize()` 指定，直接設在 AppKit 控制項上的 `controlSize` 會被 SwiftUI 用環境的值蓋掉。
- 不要直接設定主視窗的 `appearance`，系統外觀改變時 SwiftUI 會改回 `nil`。`preferredColorScheme` 從 `.dark` 換回 `nil` 時視窗會恢復，但包在 `NSViewRepresentable` 裡的檢視會停在深色。要整個換外觀時設定 `NSApp.appearance`。
- SwiftUI 的按鈕與選單在按下之後自己從事件佇列等放開。測試送滑鼠事件時先用 `NSApp.postEvent` 排入放開，再送按下；直接接著送放開會卡住。
- `NSMenu.cancelTrackingWithoutAnimation()` 之後還要有一個事件，選單的事件迴圈才會結束。選單開著時 `RunLoop.main.perform` 不會執行，App 也不能結束。
- 「編輯」選單裡的「書寫工具」「自動填寫」「啟動聽寫」「表情符號與符號」是系統加的，沒有公開的方法可以全部關掉：`NSMenu.automaticallyInsertsWritingToolsItems` 只管右鍵選單（在 App 啟動時或之後對「編輯」選單設定都沒有作用），其他三項沒有對應的介面。維持原樣。
- `UndoManager` 不會留住登記的對象。每一步用獨立的對象時要自己放在別處，否則按 ⌘Z 沒有反應。
- `NSSavePanel` 設了 `allowedContentTypes` 會自己補或改副檔名。要自己決定檔名時不要設，改用 delegate 的 `panel(_:userEnteredFilename:confirmed:)`。
- 動畫在讀到格數之前就暫停，`frameCount` 會一直是 0、不能換格。暫停要用 `AnimationPlayer.pause()`。
- 主視窗上有 sheet 時，`NSApp.terminate` 會被拒絕。除錯工具結束前先關掉 sheet。
- `NSView` 預設不裁切：`draw(_:)` 收到的範圍可能比自己大，畫出去的部分也看得到。自己畫圖的 view 要設 `clipsToBounds`。
- `NSCollectionView` 用自訂的 layout 時不會照內容撐寬，超出畫面的項目捲不到。`FilmstripCollectionView` 自己設定寬度。它也會自己把捲軸打開。
- `NSImageView` 預設會接收拖放，會擋住視窗的 `.onDrop`。蓋在畫面上的要呼叫 `unregisterDraggedTypes()`。
- 選單比對的是鍵盤配置翻譯出來的字元。測試選單快捷鍵時用 `CGEvent` 產生按鍵，再交給 `mainMenu.performKeyEquivalent`；自己填字元的 `NSEvent` 對不到含 Shift 的組合。
- 「進入全螢幕」由 App 自己放在選單裡，並用 `NSFullScreenMenuItemEverywhere = false` 關掉系統自動加的那一個。
- App 在背景超過約 30 秒會進入 App Nap，計時器變慢，量到的時間會多出 100 毫秒以上。量測期間用 `ProcessInfo.beginActivity`。
- 縮圖用 `.utility` 優先權解碼。整台 Mac 很忙時可能好幾秒才出現，不是漏掉要求。
- 自我測試有等待時限。整台 Mac 的負載很高時（`uptime` 的負載平均超過核心數的好幾倍，例如別的工作在跑模擬器），「外部改寫目前的圖：重新載入」與「縮圖列：載入途中有變動…」會逾時失敗。先看 `uptime`，等負載降下來再重跑；負載正常時仍失敗才是真的問題。量測（`bench.sh`）同樣要在負載正常時跑。
- **螢幕關著時（包含鎖定後熄滅），和捲動有關的 5 項自我測試會失敗**：滾輪平移、拖曳放開後的慣性與彈回、縮圖列捲到目前這張與外框。畫面不更新時系統不跑捲動的動畫，舊版程式在同樣情況下也失敗，不是程式的問題。Owner 不在電腦前時用 `Scripts/selftest.sh --wake`：喚醒螢幕（不會解鎖）、測完關回去。單元測試、快照與量測不受影響。
- 快照是 App 自己把畫面畫進點陣圖（`cacheDisplay`），不經過系統的畫面合成。所以快照看不出：圖層的取樣方式（400% 以上的像素格在快照裡是模糊的）、毛玻璃材質、彈出視窗與 sheet 的外框與圓角、視窗在前景時的顏色。這些用自我測試檢查設定值，實際的樣子要在真的畫面上看。

**Swift 6**

- 沒有開「預設隔離在 MainActor」。介面與狀態型別自己標 `@MainActor`；`Imaging/` 與 `Files/` 用 `Sendable` 的值型別或 actor。
- 讓 `@MainActor` 的類別實作 AppKit 的舊協定時，如果出現 `ConformanceIsolation` 錯誤，把協定寫成 `@MainActor NSDraggingInfo` 這種形式。
- `NotificationCenter` 與 `NSEvent` 監聽的 closure 不算在 MainActor 上，裡面要用 `MainActor.assumeIsolated`（監聽時指定 `queue: .main`）。

**檔案與圖片**

- `FileManager` 列資料夾時會自己略過 `._` 開頭的檔案，沒有加 `.skipsHiddenFiles` 也一樣；用 `readdir` 或使用者直接指定路徑時仍然會遇到。
- 內容是亂碼的檔案，`CGImageSourceCreateWithURL` 一樣會回傳物件。要看 `CGImageSourceGetCount` 是不是 0，或實際解碼。

- 縮圖功能（`kCGImageSourceCreateThumbnailWithTransform`）除了方向，也會校正水平與垂直 DPI 不同的圖，結果的寬高和像素尺寸不成比例。
- 動畫字典裡的 `DelayTime` 是系統調整過的值（0.01 秒會變成 0.1 或 0.05），要用 `UnclampedDelayTime`。`LoopCount` 是總播放次數，GIF 沒有寫循環時讀到 1。
- 能開哪些格式完全以系統的清單為準。macOS 27 的清單裡有 JPEG XL，但系統不能寫這個格式，所以沒有測試圖，實際解碼沒有驗證過。
- vImage 不認得解出來是 10 位元、擠在一起的影像（HEIC、AVIF），`vImageBuffer_InitWithCGImage` 回傳 `kvImageInvalidImageFormat`。
- `CGImageDestinationFinalize` 失敗時不說原因，而且資料是全部編好才一次寫出。所以輸出先編在記憶體裡，自己寫檔才知道是權限還是空間不足。
- 交給 `CGImageDestinationCreateWithData` 的 `NSMutableData` 要先留足容量。讓它邊寫邊長大的話，每次換大一點的區塊，放掉的舊區塊系統不會馬上收回，連續輸出時每一張多留一份輸出檔大小的記憶體（4800 萬像素的 TIFF 每張 50 MB）。`ImageExporterTests.testRepeatedExportsDoNotPileUpMemory` 會擋住。`malloc_zone_pressure_relief` 對這種區塊沒有作用。
- 同一條線畫在大小不同的 `CGContext` 裡，邊緣像素的覆蓋率偶爾差 1/255（macOS 27 實測）。要逐點相同的結果，分塊的大小與位置必須固定。
- 系統字體的字寬不和字級成正比（字距依字級調整），表情符號也是。要畫成別的大小時縮放整個結果，不要換字級重排。
- 固定行高時，TextKit 1 會把含替代字體的行（中文、表情符號）與空白行的基線往下放，TextKit 2 不會。
- 外接硬碟常見的 exFAT 不支援 `RENAME_EXCL`（`ENOTSUP`）。

**簽章**

- 本機簽章的除錯版，Xcode 會自動關掉強化執行環境（hardened runtime）；Release 成品是開著的。只在 Release 才出現的載入或權限問題，先往這裡查。
