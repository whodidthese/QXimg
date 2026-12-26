#!/bin/bash
# 在真正的 App 裡把主要流程跑一遍（開啟、切換、縮放、手勢、動畫、檔案操作、快捷鍵、縮圖列）。
# 丟垃圾桶的項目用自己產生的檔案，測完會放回並清掉；剪貼簿、Finder 與打開對話框用替身。
# 在背景執行，設定與資料寫在暫存資料夾，不動到你平常的使用紀錄。
# 完整的輸出在 build/selftest/output.txt。
# 用法：Scripts/selftest.sh                                  只列出沒通過的項目與總結
#       Scripts/selftest.sh -v                               列出每一項
#       Scripts/selftest.sh --lang en|zh-Hant|zh-Hans|ja     介面用指定的語言（預設跟隨系統）
#       Scripts/selftest.sh --wake                           螢幕關著時先喚醒，測完關回去（不會解鎖）
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
VERBOSE=""
WAKE=""
LANG_ARGS=()
while [ $# -gt 0 ]; do
  case "$1" in
    -v) VERBOSE=1; shift ;;
    --wake) WAKE=1; shift ;;
    --lang)
      case "${2:-}" in
        en|zh-Hant|zh-Hans|ja) ;;
        *) echo "--lang 要接 en、zh-Hant、zh-Hans 或 ja" >&2; exit 2 ;;
      esac
      # 用啟動參數指定語言，只對這一次有效，不會寫進任何設定。
      LANG_ARGS=(-AppleLanguages "($2)"); shift 2 ;;
    *) echo "不認得的參數：$1" >&2; exit 2 ;;
  esac
done
Scripts/build.sh Debug
SAMPLES="$ROOT/build/test-samples"
Scripts/make-test-samples.sh "$SAMPLES" >/dev/null
APP="$ROOT/build/DerivedData/Build/Products/Debug/QXimg.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# 專案可能放在「文件」或外接磁碟裡，除錯版沒有那裡的存取權限，讀檔會卡在系統的詢問視窗，所以檔案都放暫存資料夾。
WORK="$(mktemp -d "${TMPDIR:-/tmp}/qximg-selftest.XXXXXX")"
cleanup() {
  rm -rf "$WORK"
  # 取消登記建置成品，Finder 的「打開方式」才不會出現重複的 QXimg。
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
}
trap cleanup EXIT
cp -R "$SAMPLES" "$WORK/samples"
# 螢幕關著（包含鎖定後熄滅）時，系統不跑捲動的動畫：滾輪平移、拖曳的慣性與彈回、縮圖列捲到目前這張都會失敗。
display_asleep() {
  /usr/bin/python3 -c 'import ctypes, sys
cg = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
sys.exit(0 if cg.CGDisplayIsAsleep(cg.CGMainDisplayID()) else 1)'
}
KEEP_AWAKE=()
WAS_ASLEEP=""
if display_asleep; then
  if [ -n "$WAKE" ]; then
    WAS_ASLEEP=1
    # -u 喚醒螢幕，-d 在 App 執行期間不讓它熄滅。
    KEEP_AWAKE=(caffeinate -u -d)
  else
    echo "注意：螢幕是關的，和捲動有關的 5 項會失敗（不是程式的問題）。加 --wake 可以在測試期間喚醒螢幕。" >&2
  fi
fi
# -g：不搶走目前視窗的焦點。-W：等 App 結束。
# small_64x48.png 直接交給 open，走的是 Finder「打開方式」的同一套機制；--open 是除錯參數，兩條路徑都要測。
${KEEP_AWAKE[@]+"${KEEP_AWAKE[@]}"} open -g -n -W --stderr "$WORK/output.txt" -a "$APP" "$WORK/samples/basic/small_64x48.png" \
  --args --isolated "$WORK/isolated" --selftest "$WORK/samples" --selftest-work "$WORK/files" \
  --open "$WORK/samples/basic/photo_3000x2000.jpg" ${LANG_ARGS[@]+"${LANG_ARGS[@]}"}
# 原本是關的就關回去。
[ -n "$WAS_ASLEEP" ] && pmset displaysleepnow
RESULT="$ROOT/build/selftest/output.txt"
mkdir -p "$ROOT/build/selftest"
cp "$WORK/output.txt" "$RESULT"
PATTERN="^(FAIL|SELFTEST)"
[ -n "$VERBOSE" ] && PATTERN="^(PASS|FAIL|SELFTEST)"
grep -E "$PATTERN" "$RESULT" || { echo "自我測試沒有跑完：" >&2; cat "$RESULT" >&2; exit 1; }
# 自我測試最後是在設定視窗還開著時關閉主視窗，App 要自己結束。時限在 DebugHarness。
! grep -E "^FAIL  關閉主視窗|強制結束" "$RESULT" >&2 || exit 1
# 自我測試最後記的一筆歷史離結束不到半秒，要靠結束前的寫入才會在檔案裡。
grep -q "written-at-quit.png" "$WORK/isolated/support/history.json" || { echo "FAIL  結束 App 時沒有把歷史寫入" >&2; exit 1; }
# 最後才按的匯出在 App 結束時還在進行，結束前要完整寫完，也不留下暫存檔。
/usr/bin/python3 - "$WORK/files/quit" <<'PY' || exit 1
import os, struct, sys
names = os.listdir(sys.argv[1])
data = open(os.path.join(sys.argv[1], names[0]), "rb").read() if names == ["large_8000x6000.png"] else b""
if not (data.startswith(b"\x89PNG") and data.endswith(b"IEND\xaeB`\x82") and struct.unpack(">II", data[16:24]) == (8000, 6000)):
    print(f"FAIL  結束 App 時沒有把匯出做完：{names}，{len(data)} 位元組", file=sys.stderr)
    sys.exit(1)
PY
grep -q "^SELFTEST [0-9]* passed, 0 failed" "$RESULT"
