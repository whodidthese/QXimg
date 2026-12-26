# 發佈流程

> 狀態：Active
> 權威範圍：製作可以交給別人安裝的 DMG（`Scripts/release.sh`）、事前準備、失敗時的處理、發佈之後要做的事

**Developer ID 簽章、公證與上傳只能由 Owner 執行。** AI 只能執行 `Scripts/release.sh --local-test`。另外兩種模式在標準輸入不是終端機時會直接結束，不要想辦法繞過（例如用 `script` 或 `expect` 假裝成終端機）。

`Scripts/build.sh` 的成品 `dist/QXimg.app` 是本機簽章，帶有除錯用的 `get-task-allow`，只適合在自己這台 Mac 上用，不能拿去公證或發給別人。

## 事前準備（Owner，只需要做一次）

1. 鑰匙圈裡要有 Team ID `GQLJL6AM7K` 的 Developer ID Application 憑證。憑證屬於開發者帳號，不屬於某一個 App，所以和 QXfc 共用同一張。
2. 到 Apple 帳號網站（account.apple.com）產生一組 App 專用密碼。
3. 在終端機執行下面這一行，把 `<Apple ID>` 換成自己的，再依提示輸入 App 專用密碼。登入資料會以 `qximg-notary` 為名存進鑰匙圈。

```bash
xcrun notarytool store-credentials "qximg-notary" --apple-id "<Apple ID>" --team-id GQLJL6AM7K
```

密碼只在提示出現時輸入：不要寫進指令（會留在終端機的歷史紀錄）、不要寫進專案，也不要貼給 AI。

## 三種模式

| 指令 | 誰執行 | 做什麼 | 成品 |
| --- | --- | --- | --- |
| `Scripts/release.sh` | Owner | 簽章、檢查、公證、裝訂票證、製作 DMG | `dist/QXimg-<版本>.dmg` |
| `Scripts/release.sh --skip-notarize` | Owner | 用 Developer ID 簽章與打包，不上傳給 Apple 公證 | `dist/QXimg-<版本>-unnotarized.dmg` |
| `Scripts/release.sh --local-test` | AI 或 Owner | 用本機簽章走一次建置、檢查與打包，不連網 | `dist/QXimg-<版本>-local-test.dmg` |

- 只有第一種成品可以發給別人。
- `--skip-notarize` 仍然需要網路，因為安全時間戳記要向 Apple 的伺服器取得。
- 可以用環境變數 `TEAM_ID` 與 `NOTARY_PROFILE` 換掉 Team ID 與登入資料的名稱。
- 每次執行都會先清空 `build/release/`，中間檔與記錄都放在那裡。不會動到 `dist/QXimg.app`。

## 發佈前

1. 版本號改在 `project.yml`：`MARKETING_VERSION`（例如 `0.1.0`），`CURRENT_PROJECT_VERSION` 每次發佈加 1。
2. 要發佈的內容都已經 commit。有還沒 commit 的修改時，腳本會警告但不會停。
3. AI 先跑過 `Scripts/release.sh --local-test`，確認建置與檢查都通過。
4. Owner 在終端機執行 `Scripts/release.sh`。整個過程要有網路，螢幕不能鎖定。

## 腳本依序做的事

1. 確認在終端機裡執行、找得到憑證，並向 Apple 查一次公證紀錄，確認登入資料可以用。任何一項不對，都會在開始建置之前結束。
2. 另外建置一份發佈版（`arm64` 與 `x86_64`），不帶 `get-task-allow`。
3. 檢查 App，有一項不對就停下來，不會上傳：
   - 整個 App 的簽章有效。
   - `Info.plist` 的 Bundle ID、版本號（要和 `project.yml` 相同）與最低系統版本。
   - App Icon 與四種語言的翻譯都在。
   - 每個執行檔的每個架構：兩個架構都有、簽署者與時間戳記正確、開啟強化執行環境、沒有 `get-task-allow`、最低系統版本是 15.0、只連結系統或 App 內的函式庫。
4. 把 App 上傳公證，通過後裝訂票證。
5. 製作 DMG（裡面是 `QXimg.app` 與「應用程式」的連結）並簽章，再公證、裝訂一次。
6. 用 `stapler validate` 與 `spctl` 確認 App 與 DMG 都會被 macOS 接受。
7. 把 DMG 移到 `dist/`，印出大小、sha256 與建置用的 commit。

`--skip-notarize` 略過公證與裝訂。`--local-test` 另外略過憑證、時間戳記與 `spctl`，改成檢查成品只有本機簽章。

## 常見的失敗

中途失敗時 `dist/` 不會有新的成品，但上一次的同名檔案會留著，不要誤認。處理完原因後重新執行一次即可，腳本會從頭做。

| 狀況 | 處理 |
| --- | --- |
| 「只能由 Owner 在終端機裡執行」 | 在「終端機」App 裡執行。從 AI 的對話裡執行、或把輸入接到別的地方都會被擋下 |
| 「鑰匙圈裡沒有…憑證」 | 用 `security find-identity -v -p codesigning` 看有效的憑證；到 Xcode 的 Settings → Accounts → Manage Certificates 處理 |
| 「用不了公證的登入資料」 | 還沒存過或密碼已經撤銷：照「事前準備」再存一次。已經存過：確認螢幕沒有鎖定、網路正常 |
| 第一次簽章時跳出視窗，問是否允許使用鑰匙圈裡的金鑰 | 輸入 Mac 的登入密碼並允許。視窗可能被其他視窗蓋住，建置停著不動時先找它 |
| 建置失敗，出現 `errSecInternalComponent` | 讀不到簽章用的金鑰，多半是螢幕鎖定，或沒有允許使用金鑰。解鎖後再執行 |
| 「簽章沒有安全時間戳記」或時間戳記服務的錯誤 | 網路或 Apple 的時間戳記伺服器有問題，稍後再執行 |
| 其他建置失敗 | 看 `build/release/xcodebuild.log` |
| 公證結果是 `Invalid` | 腳本會印出公證紀錄，裡面列出有問題的檔案與原因。要再看一次時，用下面的指令 |
| 公證等到一半中斷 | 同樣用下面的指令看結果，或直接重新執行 |
| 裝訂票證失敗 | 公證通過後，票證有時要幾分鐘才拿得到。過幾分鐘再執行 |

```bash
xcrun notarytool history --keychain-profile "qximg-notary"
xcrun notarytool log <上面列出的 id> --keychain-profile "qximg-notary"
```

紀錄的內容可以貼給 AI 查原因，裡面沒有密碼。

## 發佈之後

1. Owner 從 `dist/QXimg-<版本>.dmg` 實際安裝一次，確認打得開；再上傳到 GitHub Releases：標籤 `v<版本>`、標題 `QXimg <版本>`、附上 DMG，說明先英文後繁體中文，並寫上 DMG 的 SHA-256。標籤指向腳本印出的 commit，或之後只多了文件的 commit。
2. `v*` 標籤建立之後不能修改也不能刪除，`main` 不能強制 push（GitHub 上的 repo 規則）。發佈的檔案有問題時，改用新的版本號重新發佈。
3. AI 更新 `README.md` 與 `README.zh-Hant.md` 的「安裝」：下載連結與安裝步驟。
4. AI 在 `docs/devlog/` 寫一頁發佈紀錄：版本、日期、commit、檔案大小、sha256、驗證過與沒有驗證的項目；並在[文件索引](../README.md)加上連結。

## 收到 DMG 的人怎麼安裝

需要 macOS 15 以上，Apple 晶片與 Intel 都可以。

1. 打開 DMG，把 QXimg 拖到「應用程式」（Applications）。
2. 退出 DMG，從「應用程式」打開 QXimg。第一次開啟時 macOS 會說明這是從網路下載的 App，按「打開」。
