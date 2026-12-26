#!/bin/bash
# 在本機建置 QXimg（不需要開發者憑證，使用本機簽章）。
# 用法：Scripts/build.sh [Debug|Release]      預設 Release，成品複製到 dist/QXimg.app
#       Scripts/build.sh test                 執行單元測試
# 完整的輸出在 build/xcodebuild.log。我們自己的程式碼有編譯警告時會列出來（只列這次有重新編譯到的檔案）。
set -euo pipefail
cd "$(dirname "$0")/.."
MODE="${1:-Release}"
case "$MODE" in Debug|Release|test) ;; *) echo "用法：Scripts/build.sh [Debug|Release|test]" >&2; exit 2 ;; esac
command -v xcodegen >/dev/null || { echo "找不到 xcodegen，請先安裝：brew install xcodegen" >&2; exit 1; }
xcodegen generate >/dev/null

# Release 要同時包含 arm64 與 x86_64，所以目的地用不指定機型的 generic。
DESTINATION="platform=macOS,arch=$(uname -m)"
[ "$MODE" = "Release" ] && DESTINATION='generic/platform=macOS'
COMMON=(-project QXimg.xcodeproj -scheme QXimg -destination "$DESTINATION"
        CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)
mkdir -p build
LOG=build/xcodebuild.log
# Xcode 建置時會向系統登記建置資料夾裡的 App。結束時取消登記，Finder 的「打開方式」才不會出現好幾個 QXimg。
# 取消登記之後仍然可以用路徑啟動（自我測試與快照就是這樣用除錯版）。
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
unregister() { "$LSREGISTER" -u "$1" >/dev/null 2>&1 || true; }
# 測試執行時，系統會把「等待較低優先順序的執行緒」這類提示也印成 warning 的格式。那是 ImageIO 內部的行為，
# 不是編譯警告，所以不列出來（仍在完整的 log 裡）。
warnings() { grep -E "/(QXimg|QXimgTests)/[^:]*:[0-9]+:.*warning:" "$LOG" | grep -v "Thread running at" | sort -u || true; }

if [ "$MODE" = "test" ]; then
  # 執行測試的 xctest 沒有「文件」與外接磁碟的存取權限。專案放在那些地方時，它一啟動就會卡在系統的詢問視窗，
  # 所以測試的建置成品與測試圖都放在暫存資料夾（重開機後會重新建置）。
  WORK="${TMPDIR:-/tmp}/qximg-unit-tests"
  mkdir -p "$WORK"
  trap 'unregister "$(cd "$WORK" && pwd -P)/DerivedData/Build/Products/Debug/QXimg.app"' EXIT
  Scripts/make-test-samples.sh >/dev/null
  rm -rf "$WORK/samples"
  cp -R build/test-samples "$WORK/samples"
  # 名稱以 TEST_RUNNER_ 開頭的環境變數，xcodebuild 會去掉開頭後交給測試。
  export TEST_RUNNER_QXIMG_TEST_SAMPLES="$WORK/samples"
  xcodebuild "${COMMON[@]}" -derivedDataPath "$WORK/DerivedData" test > "$LOG" 2>&1 || { grep -E "error:|failed|XCTAssert" "$LOG" | head -40; exit 1; }
  warnings
  grep -E "Executed [0-9]+ tests" "$LOG" | tail -1
  exit 0
fi

PRODUCT="build/DerivedData/Build/Products/$MODE/QXimg.app"
trap 'unregister "$PWD/$PRODUCT"' EXIT
xcodebuild "${COMMON[@]}" -derivedDataPath build/DerivedData -configuration "$MODE" build > "$LOG" 2>&1 || { grep -E "error:" "$LOG" | head -40; exit 1; }
warnings
if [ "$MODE" = "Release" ]; then
  mkdir -p dist
  rm -rf dist/QXimg.app
  cp -R "$PRODUCT" dist/QXimg.app
  echo "已建置：dist/QXimg.app"
else
  echo "已建置：$PRODUCT"
fi
