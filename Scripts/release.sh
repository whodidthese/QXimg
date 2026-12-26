#!/bin/bash
# 製作可以交給別人安裝的 QXimg：Developer ID 簽章 → 檢查 → Apple 公證 → 裝訂公證票證 → DMG。
# 用法：Scripts/release.sh                    成品在 dist/QXimg-<版本>.dmg
#       Scripts/release.sh --skip-notarize    用 Developer ID 簽章但不上傳，成品在 dist/QXimg-<版本>-unnotarized.dmg
#       Scripts/release.sh --local-test       只用本機簽章，確認建置、檢查與打包沒壞，成品在 dist/QXimg-<版本>-local-test.dmg
# 後兩種成品不要發給別人。前兩種會用到 Developer ID，只能由 Owner 在終端機裡執行。
# 事前準備與失敗時的處理見 docs/agents/release.md。中間檔都在 build/release/，每次執行會先清空；不會動到 dist/QXimg.app。
set -euo pipefail
cd "$(dirname "$0")/.."

TEAM_ID="${TEAM_ID:-GQLJL6AM7K}"
NOTARY_PROFILE="${NOTARY_PROFILE:-qximg-notary}"   # notarytool 存在鑰匙圈裡的登入資料名稱

BUNDLE_ID="com.hotsteed.qximg"
MIN_MACOS="15.0"
RELEASE_ARCHS=(arm64 x86_64)
LANGUAGES=(en zh-Hant zh-Hans ja)

WORK="build/release"
APP="$WORK/QXimg.app"
ARCHIVE="$WORK/QXimg.xcarchive"
LOG="$WORK/xcodebuild.log"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister

usage() { echo "用法：Scripts/release.sh [--skip-notarize|--local-test]" >&2; exit 2; }
step() { printf '\n==> %s\n' "$1"; }
fail() { printf '\n發佈中止：%s\n' "$1" >&2; exit 1; }

[ $# -le 1 ] || usage
case "${1:-}" in
  "") MODE=notarize ;;
  --skip-notarize) MODE=skip-notarize ;;
  --local-test) MODE=local-test ;;
  *) usage ;;
esac

# ---- 開始之前 ----

# Developer ID 簽章與公證只能由 Owner 執行。AI 與自動化的指令環境沒有終端機，在這裡就會停下來。
if [ "$MODE" != local-test ] && [ ! -t 0 ]; then
  fail "這個模式會用到 Developer ID，只能由 Owner 在終端機裡執行。
只想確認建置、檢查與打包時，改用 Scripts/release.sh --local-test"
fi

command -v xcodegen >/dev/null || fail "找不到 xcodegen，請先安裝：brew install xcodegen"

PROJECT_VERSION="$(awk '$1 == "MARKETING_VERSION:" { gsub(/"/, "", $2); print $2 }' project.yml)"
[[ "$PROJECT_VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] \
  || fail "project.yml 的 MARKETING_VERSION 要像 0.1.0 這樣，現在是「${PROJECT_VERSION}」"

COMMIT="$(git rev-parse --short HEAD)" || fail "讀不到目前的 commit"
CHANGES="$(git status --porcelain)" || fail "讀不到 git 的狀態"
if [ -n "$CHANGES" ]; then
  echo "警告：工作目錄有還沒 commit 的修改，成品會和 commit ${COMMIT} 的內容不同："
  echo "$CHANGES"
  COMMIT="$COMMIT，另有還沒 commit 的修改"
fi

if [ "$MODE" = local-test ]; then
  IDENTITY="-"
  SIGN_TEAM=""
  TIMESTAMP="--timestamp=none"
else
  # 只用「憑證種類 + Team ID」找憑證，取它的 SHA-1 來簽章，不必把持有人姓名寫進檔案。
  IDENTITY="$(security find-identity -v -p codesigning \
    | awk -v team="($TEAM_ID)" '/"Developer ID Application: / && index($0, team) && !found { print $2; found = 1 }')"
  [ -n "$IDENTITY" ] || fail "鑰匙圈裡沒有 Team ID ${TEAM_ID} 的有效 Developer ID Application 憑證。
請到 Xcode 的 Settings → Accounts → Manage Certificates 確認憑證還在、沒有過期"
  SIGN_TEAM="$TEAM_ID"
  TIMESTAMP="--timestamp"
fi

if [ "$MODE" = notarize ]; then
  step "確認公證用的登入資料"
  # 查一次公證紀錄：讀得到就表示登入資料存在而且有效。紀錄的內容不需要，只在失敗時印出原因。
  if ! NOTARY_CHECK="$(xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" --output-format json 2>&1)"; then
    echo "$NOTARY_CHECK" >&2
    fail "用不了公證的登入資料「${NOTARY_PROFILE}」，還沒有開始建置。
還沒存過或已經失效時，執行下面這一行，依提示輸入 App 專用密碼，再重新執行 Scripts/release.sh：
  xcrun notarytool store-credentials \"${NOTARY_PROFILE}\" --apple-id \"<Apple ID>\" --team-id ${TEAM_ID}
已經存過的話，請確認螢幕沒有鎖定、網路正常"
  fi
  echo "登入資料可以使用：${NOTARY_PROFILE}"
fi

# ---- 檢查 ----

# 檢查一個已簽章的項目（執行檔或 DMG）是誰簽的；第二個參數起是額外的 codesign 選項。
check_signer() {
  local target="$1" info
  shift
  info="$(codesign -d --verbose=4 "$@" "$target" 2>&1)" || fail "讀不到簽章：${target}"
  if [ "$MODE" = local-test ]; then
    grep -qx 'Signature=adhoc' <<< "$info" || fail "測試版應該只有本機簽章：${target}"
    return
  fi
  grep -q '^Authority=Developer ID Application: ' <<< "$info" || fail "不是用 Developer ID Application 簽章：${target}"
  grep -qx "TeamIdentifier=$TEAM_ID" <<< "$info" || fail "簽章的 Team ID 不是 ${TEAM_ID}：${target}"
  grep -q '^Timestamp=' <<< "$info" || fail "簽章沒有安全時間戳記，請確認網路正常後再執行一次：${target}"
}

plist_value() { plutil -extract "$1" raw -o - "$APP/Contents/Info.plist" 2>/dev/null || true; }

# check_plist <欄位> <應該的值>
check_plist() {
  local value
  value="$(plist_value "$1")"
  [ "$value" = "$2" ] || fail "Info.plist 的 $1 應該是 $2，實際是「${value}」"
}

check_info() {
  local build
  check_plist CFBundleIdentifier "$BUNDLE_ID"
  check_plist CFBundleShortVersionString "$PROJECT_VERSION"
  check_plist LSMinimumSystemVersion "$MIN_MACOS"
  build="$(plist_value CFBundleVersion)"
  [[ "$build" =~ ^[0-9]+(\.[0-9]+)*$ ]] || fail "Info.plist 的 CFBundleVersion 格式不正確：「${build}」"
  echo "通過：Info.plist（${BUNDLE_ID}，${PROJECT_VERSION}（${build}），macOS ${MIN_MACOS} 以上）"
}

check_resources() {
  local resources="$APP/Contents/Resources" language
  check_plist CFBundleIconFile AppIcon
  [ -s "$resources/AppIcon.icns" ] || fail "App 裡沒有 App Icon（AppIcon.icns）"
  [ -s "$resources/Assets.car" ] || fail "App 裡沒有 Assets.car"
  for language in "${LANGUAGES[@]}"; do
    [ -s "$resources/$language.lproj/Localizable.strings" ] || fail "App 裡沒有這個語言的翻譯：${language}"
  done
  echo "通過：App Icon 與 ${#LANGUAGES[@]} 種語言（${LANGUAGES[*]}）"
}

# 檢查 App 裡的一個執行檔或函式庫，每個架構都看。
check_macho() {
  local file="$1" arch info entitlements minos libraries rpaths others library
  codesign --verify --strict --all-architectures "$file" || fail "簽章無效：${file}"
  for arch in "${RELEASE_ARCHS[@]}"; do
    lipo "$file" -verify_arch "$arch" || fail "缺少 ${arch}：${file}"
    check_signer "$file" --architecture "$arch"
    info="$(codesign -d --verbose=4 --architecture "$arch" "$file" 2>&1)" || fail "讀不到簽章（${arch}）：${file}"
    grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<< "$info" \
      || fail "沒有開啟強化執行環境（hardened runtime，${arch}）：${file}"
    entitlements="$(codesign -d --entitlements - --xml --architecture "$arch" "$file" 2>/dev/null)" \
      || fail "讀不到授權項目（${arch}）：${file}"
    if grep -q 'get-task-allow' <<< "$entitlements"; then
      fail "含有除錯用的 get-task-allow，公證會被退回（${arch}）：${file}"
    fi
    minos="$(vtool -arch "$arch" -show-build "$file" | awk '$1 == "minos" { print $2 }')" \
      || fail "讀不到最低系統版本（${arch}）：${file}"
    [ "$minos" = "$MIN_MACOS" ] || fail "最低系統版本應該是 ${MIN_MACOS}，實際是「${minos}」（${arch}）：${file}"

    # 只能連結系統函式庫，或以 @ 開頭、從 App 內尋找的函式庫；搜尋路徑（rpath）也一樣。
    libraries="$(otool -arch "$arch" -L "$file" | awk '/compatibility version/ { print $1 }')" \
      || fail "讀不到連結的函式庫（${arch}）：${file}"
    [ -n "$libraries" ] || fail "讀不到連結的函式庫（${arch}）：${file}"
    rpaths="$(otool -arch "$arch" -l "$file" | awk '$1 == "cmd" { rpath = ($2 == "LC_RPATH") } rpath && $1 == "path" { print $2 }')" \
      || fail "讀不到函式庫的搜尋路徑（${arch}）：${file}"
    others="$(printf '%s\n' "$libraries" "$rpaths" \
      | awk 'NF && !/^@(rpath|executable_path|loader_path)(\/|$)/ && !/^\/usr\/lib\// && !/^\/System\/Library\//')" \
      || fail "無法檢查連結的函式庫（${arch}）：${file}"
    [ -z "$others" ] || fail "連結到 App 與系統以外的路徑（${arch}）：${file} → ${others}"
    while IFS= read -r library; do
      case "$library" in @*) ;; *) continue ;; esac
      [ -n "$(find "$APP/Contents" -name "${library##*/}" -print)" ] \
        || fail "連結的函式庫不在 App 裡（${arch}）：${file} → ${library}"
    done <<< "$libraries"
  done
}

check_app() {
  local file count=0
  codesign --verify --deep --strict --all-architectures "$APP" || fail "App 簽章無效"
  check_info
  check_resources
  [ -f "$APP/Contents/MacOS/QXimg" ] || fail "App 裡沒有主程式"
  while IFS= read -r -d '' file; do
    case "$(file -b "$file")" in *Mach-O*) ;; *) continue ;; esac
    check_macho "$file"
    count=$((count + 1))
    echo "通過：${file#"$APP"/}（${RELEASE_ARCHS[*]}）"
  done < <(find "$APP" -type f -print0)
  [ "$count" -ge 1 ] || fail "App 裡找不到任何執行檔"
}

# ---- 公證 ----

# notarize <要上傳的檔案> <名稱>：上傳並等待結果，不是 Accepted 就印出公證紀錄並中止。
notarize() {
  local file="$1" result="$WORK/notary-$2.json" id status rc=0
  echo "上傳並等待 Apple 的結果，通常要幾分鐘。這段時間請不要鎖定螢幕。"
  xcrun notarytool submit "$file" --keychain-profile "$NOTARY_PROFILE" --wait --output-format json > "$result" || rc=$?
  id="$(plutil -extract id raw -o - "$result" 2>/dev/null)" || id=""
  status="$(plutil -extract status raw -o - "$result" 2>/dev/null)" || status=""
  if [ "$rc" -ne 0 ] || [ "$status" != "Accepted" ]; then
    echo "notarytool 的回應（結束碼 ${rc}）：" >&2
    cat "$result" >&2
    if [ -n "$id" ]; then
      echo "公證紀錄：" >&2
      xcrun notarytool log "$id" --keychain-profile "$NOTARY_PROFILE" >&2 || true
    fi
    fail "公證沒有通過：${file}（狀態：${status:-不明}）。
狀態是 Invalid 時，原因在上面的公證紀錄；其他情況多半是網路中斷或螢幕鎖定，處理後再執行一次"
  fi
  echo "公證通過：${file}（${id}）"
}

# staple <檔案>：把公證票證裝訂上去。
staple() {
  xcrun stapler staple "$1" || fail "裝訂公證票證失敗：$1。
公證已經通過，多半是 Apple 的伺服器還沒更新或網路中斷，過幾分鐘再執行一次 Scripts/release.sh"
}

# ---- 建置 ----

if [ "$MODE" = local-test ]; then
  step "建置發佈版（本機簽章，只供測試）"
else
  step "建置發佈版（Developer ID 簽章）"
  echo "第一次簽章時 macOS 可能會詢問是否允許使用鑰匙圈裡的金鑰，請在畫面上回答。"
fi
rm -rf "$WORK"
mkdir -p "$WORK" dist
xcodegen generate >/dev/null || fail "xcodegen 產生 Xcode 專案失敗"
# CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO：不要讓 Xcode 自動加上 get-task-allow。
xcodebuild -project QXimg.xcodeproj -scheme QXimg -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$WORK/DerivedData" -archivePath "$ARCHIVE" \
  ARCHS="${RELEASE_ARCHS[*]}" ONLY_ACTIVE_ARCH=NO \
  ENABLE_HARDENED_RUNTIME=YES \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$IDENTITY" DEVELOPMENT_TEAM="$SIGN_TEAM" \
  OTHER_CODE_SIGN_FLAGS="$TIMESTAMP" CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  archive > "$LOG" 2>&1 \
  || { grep -E "error:|errSec" "$LOG" | head -40 >&2 || true; fail "建置失敗，完整的記錄在 ${LOG}"; }
ditto "$ARCHIVE/Products/Applications/QXimg.app" "$APP" || fail "建置成品裡沒有 QXimg.app，記錄在 ${LOG}"
echo "已建置：${APP}"

step "檢查 App"
check_app

case "$MODE" in
  notarize) DMG_NAME="QXimg-$PROJECT_VERSION.dmg" ;;
  *) DMG_NAME="QXimg-$PROJECT_VERSION-${MODE/skip-notarize/unnotarized}.dmg" ;;
esac

if [ "$MODE" = notarize ]; then
  step "公證 App"
  ditto -c -k --keepParent "$APP" "$WORK/QXimg.zip" || fail "壓縮 App 失敗"
  notarize "$WORK/QXimg.zip" app
  staple "$APP"
fi

# ---- DMG ----

# 先在 build/release 做好，全部完成才放進 dist，避免留下做到一半的成品。
step "製作 DMG"
STAGE="$WORK/dmg"
DMG="$WORK/$DMG_NAME"
mkdir "$STAGE"
ditto "$APP" "$STAGE/QXimg.app" || fail "複製 App 失敗"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname QXimg -srcfolder "$STAGE" -fs APFS -format UDZO "$DMG" > "$WORK/hdiutil.log" 2>&1 \
  || { cat "$WORK/hdiutil.log" >&2; fail "製作 DMG 失敗"; }
codesign --sign "$IDENTITY" "$TIMESTAMP" "$DMG" || fail "DMG 簽章失敗"
codesign --verify --strict "$DMG" || fail "DMG 簽章無效"
check_signer "$DMG"
echo "已製作：${DMG}"

if [ "$MODE" = notarize ]; then
  step "公證 DMG"
  notarize "$DMG" dmg
  staple "$DMG"
fi

# ---- 最後確認 ----

step "最後確認"
codesign --verify --deep --strict --all-architectures "$APP" || fail "App 簽章無效"
case "$MODE" in
  notarize)
    xcrun stapler validate "$APP" || fail "App 沒有裝訂好公證票證"
    xcrun stapler validate "$DMG" || fail "DMG 沒有裝訂好公證票證"
    spctl -a -vv -t exec "$APP" || fail "Gatekeeper 不接受 App"
    spctl -a -vv -t open --context context:primary-signature "$DMG" || fail "Gatekeeper 不接受 DMG"
    ;;
  skip-notarize)
    echo "未公證，Gatekeeper 顯示 rejected 是正常的："
    spctl -a -vv -t exec "$APP" || true
    spctl -a -vv -t open --context context:primary-signature "$DMG" || true
    ;;
  local-test)
    echo "本機簽章，略過公證票證與 Gatekeeper 的檢查。"
    ;;
esac
mv -f "$DMG" "dist/$DMG_NAME" || fail "無法把成品放進 dist，成品還在 ${DMG}"

# 建置時 Xcode 會向系統登記中間檔裡的 App。取消登記，Finder 的「打開方式」才不會出現重複的 QXimg。
find "$WORK" -type d -name QXimg.app -prune -exec "$LSREGISTER" -u "$PWD/{}" \; >/dev/null 2>&1 || true

echo
echo "成品：dist/${DMG_NAME}"
echo "大小：$(stat -f %z "dist/$DMG_NAME") 位元組"
echo "sha256：$(shasum -a 256 "dist/$DMG_NAME" | cut -d' ' -f1)"
echo "commit：${COMMIT}"
case "$MODE" in
  skip-notarize) echo "這個檔案沒有公證，只供測試，不要發給別人。" ;;
  local-test) echo "這個檔案只有本機簽章，只供測試，不要發給別人。" ;;
esac
