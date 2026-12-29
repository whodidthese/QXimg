#!/bin/bash
# 用指定的語言拍一組標準畫面，用來驗收翻譯與排版。
# 在背景執行，使用隔離的設定，不動到你平常的使用紀錄。
# 用法：Scripts/snapshots.sh <en|zh-Hant|zh-Hans|ja> <輸出資料夾>
# 選單不會出現在截圖裡，文字列在 menu.txt。
set -euo pipefail
CALLER="$(pwd)"
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
case "${1:-}" in
  en|zh-Hant|zh-Hans|ja) ;;
  *) echo "用法：Scripts/snapshots.sh <en|zh-Hant|zh-Hans|ja> <輸出資料夾>" >&2; exit 2 ;;
esac
[ -n "${2:-}" ] || { echo "請指定輸出資料夾" >&2; exit 2; }
LANGUAGE="$1"
case "$2" in /*) OUT="$2" ;; *) OUT="$CALLER/$2" ;; esac

Scripts/build.sh Debug
SAMPLES="$ROOT/build/test-samples"
Scripts/make-test-samples.sh "$SAMPLES" >/dev/null
APP="$ROOT/build/DerivedData/Build/Products/Debug/QXimg.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# 除錯版沒有「文件」與外接磁碟的存取權限，檔案都放暫存資料夾，拍完再複製出來。
WORK="$(mktemp -d "${TMPDIR:-/tmp}/qximg-snapshots.XXXXXX")"
cleanup() {
  rm -rf "$WORK"
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
}
trap cleanup EXIT
cp -R "$SAMPLES" "$WORK/samples"
mkdir -p "$WORK/shots" "$OUT"

# shot <檔名> <參數…>。每個參數都要帶值，落單的參數會被 AppKit 當成要開啟的文件。
shot() {
  local name="$1"; shift
  rm -f "$WORK/log.txt"
  # 同一個參數出現兩次時以前面的為準，所以預設的大小放在後面。
  # 每張圖用自己的隔離資料夾：同一個路徑刪掉重建時，系統的設定服務可能還留著舊的內容。
  open -g -n -W --stderr "$WORK/log.txt" -a "$APP" --args --isolated "$WORK/isolated-$name" \
    --snapshot "$WORK/shots/$name.png" "$@" --window-size 960x640 -AppleLanguages "($LANGUAGE)"
  if [ ! -f "$WORK/shots/$name.png" ]; then
    echo "沒有拍到：$name" >&2; cat "$WORK/log.txt" >&2; exit 1
  fi
  cp "$WORK/shots/$name.png" "$OUT/$name.png"
  echo "$name.png  $(grep -E '^snapshot' "$WORK/log.txt" | tail -1)"
}

# 側邊面板、加入工作空間與網格。資料夾的名稱會出現在畫面上，所以用一般人會取的名字。
panels() {
  local inbox="$WORK/$look/Inbox" photo="$S/basic/photo_3000x2000.jpg"
  mkdir -p "$inbox" "$S/tree/Travel/2024" "$S/tree/Travel/2025 Autumn in Kyoto and Osaka" "$S/tree/Travel/Family"
  cp "$photo" "$S/basic/wide_p3.png" "$S/orientation/o1.jpg" "$S/tree/Travel/"
  # 逐一複製，加入的先後才分得出來。
  for file in orientation/o1.jpg basic/alpha_800x600.png naming/img1.png basic/photo.heic basic/wide_p3.png; do cp "$S/$file" "$inbox/"; sleep 0.05; done
  cp "$S/naming/img2.png" "$inbox/a very long file name that has to be truncated in the middle of the row.png"
  take panel-workspace --workspace "$inbox" --panel workspace --open "$inbox/img1.png"
  take panel-folders --panel folders --visit "$S/animated/anim.gif" --visit "$S/orientation" --open "$S/tree/Travel"
  take panel-history --panel history --visit "$S/naming/img1.png" --visit "$S/orientation" --visit "$S/animated/anim.gif" --open "$photo"
  take panel-workspace-none --panel workspace --open "$photo"
  take panel-workspace-empty --panel workspace --workspace "$S/empty" --open "$photo"
  take panel-workspace-missing --panel workspace --workspace "$S/Unplugged Disk" --open "$photo"
  take panel-folders-none --panel folders
  take panel-folders-empty --panel folders --open "$S/empty"
  take panel-history-empty --panel history
  take panel-minimum --panel workspace --workspace "$inbox" --open "$photo" --window-size 480x412
  take grid-small --grid small --select 0,2,3 --open "$S/naming"
  take grid-medium --grid medium --select 0,2,3 --open "$S/basic" --workspace "$inbox"
  take grid-large --grid large --select 1,2 --open "$S/basic"
  take grid-panel --grid medium --select 2 --open "$S/basic" --panel workspace --workspace "$inbox"
  take grid-minimum --grid medium --select 0 --open "$S/basic" --panel folders --window-size 480x412
  # 最後才加入，前面幾張的工作空間內容才固定。
  take added --workspace "$inbox" --open "$photo" --add on
  take added-panel --workspace "$inbox" --panel workspace --open "$S/naming/img10.png" --add on
}

# 編輯面板。加寬之後的視窗比 960 寬 280。
edits() {
  local photo="$S/basic/photo_3000x2000.jpg" inbox="$WORK/$look/Exports"
  mkdir -p "$inbox"
  take edit --edit on --open "$photo"
  take edit-16x9 --edit on --crop-ratio 16:9 --open "$photo" --long-side 1600 --format heic
  take edit-dragging --edit on --crop 600,400,1500,1000 --crop-drag on --open "$photo"
  take edit-markup --edit on --markups on --markup-select 1 --open "$photo"
  take edit-markup-tool --edit on --markups on --markup-tool highlighter --crop 500,300,1500,1000 --open "$photo"
  take edit-text --edit on --markups on --text-input "Text 文字 👍/第二行" --open "$photo"
  take edit-text-minimum --edit on --text-input "Text 文字" --open "$photo" --window-size 480x412
  take edit-discard --edit on --markups on --markup-select 0 --open "$photo" --present discard
  take edit-discard-minimum --edit on --markups on --open "$photo" --present discard --window-size 480x412
  take edit-rotated --edit on --rotate 1 --open "$S/orientation" --percent 50
  take edit-zoomed --edit on --crop 1400,920,200,160 --zoom 200 --open "$photo" --format png
  take edit-both-panels --edit on --crop-ratio 1:1 --panel workspace --workspace "$inbox" --open "$photo"
  take full-screen-panels --edit on --crop-ratio 4:3 --panel workspace --workspace "$inbox" --open "$photo" --full-screen-look on
  take edit-minimum --edit on --crop-ratio 4:3 --long-side 2048 --open "$photo" --window-size 480x412
  take edit-both-minimum --edit on --panel folders --open "$photo" --window-size 480x412
  take edit-animation --edit on --open "$S/animated/anim.gif" --frame 5
  take edit-alpha --edit on --crop 100,100,500,300 --open "$S/basic/alpha_800x600.png" --format jpeg
  take edit-empty --edit on
  take edit-broken --edit on --open "$S/naming/broken.jpg"
  take edit-too-large --edit on --open "$S/large/huge_20000x1200.png"
  take edit-exported --edit on --crop-ratio 3:4 --workspace "$inbox" --open "$photo" --export on
}

# 每張畫面的參數都在這裡；參數的意思見 QXimg/App/DebugHarness.swift。
S="$WORK/samples"
mkdir -p "$S/empty"
suite() {
  local look="$1" suffix="$2"
  take() { local name="$1"; shift; shot "$name$suffix" --appearance "$look" "$@"; }
  take empty
  take photo --open "$S/basic/photo_3000x2000.jpg"
  take portrait --open "$S/portrait/portrait_2000x3000.jpg"
  take small --open "$S/basic/small_64x48.png"
  take zoom-100 --open "$S/large/large_8000x6000.jpg" --zoom 100
  take zoom-800 --open "$S/naming/img1.png" --zoom 800
  take alpha --open "$S/basic/alpha_800x600.png"
  take filmstrip --open "$S/naming" --show img1.png
  take filmstrip-off --open "$S/basic/photo_3000x2000.jpg" --filmstrip off
  take animation --open "$S/animated/anim.gif" --frame 5
  take info --open "$S/basic/photo.heic" --present info
  take rename --open "$S/naming/img2.png" --present rename
  take rename-exists --open "$S/naming/img2.png" --present rename --rename-to img1.png
  # 檔名帶程序編號，丟進垃圾桶後不會和使用者的檔案混在一起；拍完會放回原位。
  mkdir -p "$S/trash" && cp "$S/naming/img1.png" "$S/trash/img1.png" && cp "$S/naming/img2.png" "$S/trash/img2-qximg-$$.png"
  take trash --open "$S/trash/img2-qximg-$$.png" --trash on --delay 0.6
  take broken --open "$S/naming/broken.jpg"
  take empty-folder --open "$S/empty"
  take unsupported --open "$S/animated/anim.gif" --frame 5 --then-open "$S/naming/notes.txt"
  take minimum --open "$S/basic/photo_3000x2000.jpg" --window-size 480x412
  take full-screen --open "$S/naming" --show img1.png --full-screen-look on
  take settings --settings on
  take settings-restart --settings restart
  panels
  edits
}
suite light ""
suite dark -dark
shot menu --menu "$WORK/shots/menu.txt"
rm "$OUT/menu.png"
cp "$WORK/shots/menu.txt" "$OUT/menu.txt"
echo "已存到：$OUT"
