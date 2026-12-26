# QXimg

macOS 圖片檢視與輕量編輯工具：SwiftUI 外殼加 AppKit 圖片畫布。Bundle ID `com.hotsteed.qximg`，需要 macOS 15 以上，不啟用沙盒。

開工先讀 [docs/human/project-status.md](docs/human/project-status.md)。其他文件從 [docs/README.md](docs/README.md) 找，只讀跟手上工作有關的那幾份。

## 一定要遵守

- **不覆寫、不永久刪除使用者的檔案。** 輸出一律寫新檔，撞名時加 `-2`、`-3`…；刪除只能丟進垃圾桶；改名、搬移、丟垃圾桶都要能用 ⌘Z 復原。細節在 [產品行為規格](docs/contracts/product-spec.md) 的「檔案安全」。
- **不連網、不蒐集使用資料。**
- **不做 Developer ID 簽章、公證或上傳。** 這些由 Owner 處理。本機建置用 `Scripts/build.sh` 的本機簽章；`Scripts/release.sh` 只能執行 `--local-test`，其他模式由 Owner 在終端機執行（見 [發佈流程](docs/agents/release.md)）。
- **測試與自我測試只在暫存資料夾讀寫**，不碰使用者的圖片資料夾。
- **介面文字放進字串目錄**（`QXimg/Support/Localizable.xcstrings`），不寫死在程式裡。
- **`QXimg.xcodeproj` 由 `project.yml` 產生，不進版控。** 改專案設定請改 `project.yml`。
- **改產品行為之前**先讀 [決定檔](docs/human/decisions.md) 對應的一節；那裡的每一列都是 Owner 確認過的，要改先問 Owner。
- **commit 與 push 由製作人（主對話）在驗收後執行**，工作包不自行 commit。
- **commit 的作者與提交者只能用 GitHub 的 noreply 信箱**，和現有的 commit 相同。這個 repo 的身分設在 `git config --local`；重新 clone 之後要先設好再 commit。push 之前用 `git log --format='%ae %ce' | sort -u` 確認沒有別的信箱。

## 參考專案（唯讀，不要修改）

- `../QXfc`：同作者的音效工具。專案結構、建置腳本、除錯工具與自我測試的寫法以它為範本。
- `../apple-badview`：這個 App 的前身（Badviews）。只用來查原有行為與已知問題。
- `../apple-tauri-badcrops`：裁切工具。編輯面板的裁切與輸出規則參考它。
