#!/bin/bash
# 量測解碼速度：逐張印出三個等級與「舊做法」（前身 App 的做法：整張原圖解壓）的毫秒數，每項量 3 次取中位數。
# 完整的數字在 build/bench/decode.json。圖片先複製到暫存資料夾才量，不會改動原檔。
#       Scripts/bench.sh ui：在真正的 App 裡量測切換、開檔、記憶體與主執行緒，數字在 build/bench/ui.json。約 1 分鐘。
#       Scripts/bench.sh panel：同上，但開著側邊面板（1000 個檔案的工作空間分頁），數字在 build/bench/panel.json。
#       Scripts/bench.sh workspace：量測加入大檔案、1 萬張的網格與工作空間分頁，數字在 build/bench/workspace.json。約 2 分鐘。
#       Scripts/bench.sh edit：在真正的 App 裡量測拖曳裁切框、旋轉、匯出、⌘C 與標記，數字在 build/bench/edit.json。約 1 分半鐘。
#       Scripts/bench.sh export：large 的每張圖輸出成各種格式的時間與記憶體，數字在 build/bench/export.json。約 1 分鐘。
# 用法：Scripts/bench.sh decode [資料夾…] | ui | panel | workspace | edit | export
#       decode 沒有指定資料夾時，量測試圖的 large 與 basic，加上系統內附的桌面圖片（最多 12 張）。
set -euo pipefail
CALLER="$(pwd)"
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
MODE="${1:-}"
case "$MODE" in decode|ui|panel|workspace|edit|export) ;; *) echo "用法：Scripts/bench.sh decode [資料夾…] | ui | panel | workspace | edit | export" >&2; exit 2 ;; esac
shift
FOLDERS=()
for FOLDER in "$@"; do
  case "$FOLDER" in /*) ;; *) FOLDER="$CALLER/$FOLDER" ;; esac
  [ -d "$FOLDER" ] || { echo "找不到資料夾：$FOLDER" >&2; exit 2; }
  FOLDERS+=("$FOLDER")
done
Scripts/build.sh Debug
APP="$ROOT/build/DerivedData/Build/Products/Debug/QXimg.app"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
# 除錯版沒有「文件」與外接磁碟的存取權限，要讀的檔案都放暫存資料夾（同 selftest.sh）。
WORK="$(mktemp -d "${TMPDIR:-/tmp}/qximg-bench.XXXXXX")"
cleanup() {
  rm -rf "$WORK"
  "$LSREGISTER" -u "$APP" >/dev/null 2>&1 || true
}
trap cleanup EXIT

if [ "$MODE" = "export" ]; then
  Scripts/make-test-samples.sh >/dev/null
  cp -R build/test-samples/large "$WORK/large"
  open -g -n -W --stderr "$WORK/output.txt" -a "$APP" --args --isolated "$WORK/isolated" \
    --bench-export "$WORK/large" --bench-out "$WORK/export.json"
  [ -s "$WORK/export.json" ] || { echo "量測沒有跑完：" >&2; cat "$WORK/output.txt" >&2; exit 1; }
  mkdir -p build/bench
  cp "$WORK/export.json" build/bench/export.json
  uptime
  python3 - build/bench/export.json <<'PY'
import json, sys
r = json.load(open(sys.argv[1]))
print(f"輸出一張圖的時間（毫秒，3 次的中位數；括號裡是期間的記憶體尖峰 MB）。除錯版，開始之前 {r['idleMemory']:.0f} MB。")
print("half2048 是裁掉一半、縮到長邊 2048、存成 JPEG。markups20 是加上 20 個標記存成 JPEG。")
jobs = list(dict.fromkeys(row["job"] for row in r["rows"]))
print(f"{'':24}" + "".join(f"{j:>15}" for j in jobs))
for name in dict.fromkeys(row["name"] for row in r["rows"]):
    cells = {row["job"]: f"{row['time']:.0f} ({row['peakMemory']:.0f})" for row in r["rows"] if row["name"] == name}
    print(f"{name:24}" + "".join(f"{cells.get(j, '-'):>15}" for j in jobs))
for row in r["rows"]:
    if row["name"] == "cropped_6000x4000.jpg" and row["job"] == "jpeg":
        print(f"E3 2400 萬像素的 JPEG 原尺寸存成 JPEG（要求 2000）：{row['time']:.0f}")
    if row["job"] == "markups20":
        print(f"K4 同一張加上 20 個標記（要求 3000）：{row['time']:.0f}，記憶體尖峰 {row['peakMemory']:.0f} MB")
m = r["markups"]
if m:
    print(f"一筆 {m['points']:.0f} 個點：加一個點 {m['addPoint']:.4f}，重新算出路徑 {m['strokePath']:.2f}")
    print(f"{m['hitTestObjects']:.0f} 個物件的點擊判定（全部都沒點到）：{m['hitTest']:.2f}")
    print(f"馬賽克的預覽，佔畫面四分之一（要求 20）：完整解析度 {m['mosaicPreviewFull']:.1f}，螢幕等級 {m['mosaicPreviewScreen']:.1f}")
for failure in r["failures"]: print("失敗：" + failure)
PY
  exit 0
fi

if [ "$MODE" != "decode" ]; then
  PART="$MODE"; [ "$MODE" != "ui" ] || PART=closed
  Scripts/make-test-samples.sh >/dev/null
  cp -R build/test-samples "$WORK/samples"
  open -g -n -W --stderr "$WORK/output.txt" -a "$APP" --args --isolated "$WORK/isolated" \
    --bench-ui "$WORK/samples" --bench-work "$WORK/files" --bench-out "$WORK/ui.json" --bench-part "$PART"
  [ -s "$WORK/ui.json" ] || { echo "量測沒有跑完：" >&2; cat "$WORK/output.txt" >&2; exit 1; }
  mkdir -p build/bench
  cp "$WORK/ui.json" "build/bench/$MODE.json"
  uptime
  python3 - "build/bench/$MODE.json" <<'PY'
import json, statistics, sys
r = json.load(open(sys.argv[1]))
def summary(times): return f"中位數 {statistics.median(times):.1f}，最大 {max(times):.1f}"
print(f"毫秒。螢幕等級的長邊上限 {r['screenPixelSize']} 像素，除錯版。")
e = r.get("edit")
if e:
    print(f"E2 旋轉到畫面更新（{len(e['rotate'])} 次，要求 100）：{summary(e['rotate'])}")
    print(f"  放大到 100% 時（{len(e['rotateZoomed'])} 次）：{summary(e['rotateZoomed'])}")
    print(f"E3 2400 萬像素的 JPEG 存成 JPEG（{len(e['export'])} 次，要求 2000）：{summary(e['export'])}")
    print(f"K3 拖曳馬賽克，預覽跟上（{len(e['mosaicDelay'])} 次，要求 50）：{summary(e['mosaicDelay'])}")
    print(f"  完整解析度（{len(e['mosaicDelayFull'])} 次）：{summary(e['mosaicDelayFull'])}")
    print(f"⌘C 2400 萬像素加 20 個標記，到剪貼簿有內容（{len(e['copy'])} 次）：{summary(e['copy'])}")
    print(f"K1 的線條留下 {e['strokePoints']} 個點")
    print("主執行緒單次被佔住的最長時間（E1、K1、K2、K3、打字要求 20，E3、⌘C 要求 50）")
    for name, value in r["longestStall"].items(): print(f"  {name}：{value:.1f}")
    print(f"拖曳期間解碼的次數：{e['decodesWhileDragging']}；出現空白的次數：{r['blankCount']}")
    sys.exit()
w = r.get("workspace")
if w:
    print(f"⌘D 複製 200 MB（{len(w['copy'])} 次，不用 clone）")
    print(f"  到複製完成：{summary(w['copy'])}")
    print(f"  期間切換到沒有預載的圖，到圖層更新（{len(w['switching'])} 次）：{summary(w['switching'])}")
    print("1 萬張的網格")
    print(f"  進入到可以操作（{len(w['enterGrid'])} 次，要求 1000）：{summary(w['enterGrid'])}")
    print(f"  進入到看得到的縮圖都出現：{summary(w['gridThumbnails'])}")
    print(f"  建立的項目最多 {w['gridItems']} 個")
    print("  記憶體（MB；進入前，之後三種大小輪流捲、共五輪）：" + " ".join(f"{m:.0f}" for m in w["gridMemory"]))
    print("1000 個檔案的工作空間分頁")
    print(f"  第一次打開（{len(w['openTab'])} 次）：{summary(w['openTab'])}")
    print(f"  關掉再打開：{summary(w['reopenTab'])}")
    print("主執行緒單次被佔住的最長時間（網格要求 100）")
    for name, value in r["longestStall"].items(): print(f"  {name}：{value:.0f}")
    print(f"P3 出現空白的次數：{r['blankCount']}")
    sys.exit()
print(f"P1 已預載的切換（{len(r['preloaded'])} 次，要求 50）")
print(f"  到圖層更新：{summary(r['preloaded'])}")
print(f"  主執行緒忙的時間：{summary(r['preloadedBusy'])}")
print("P2 沒有預載，到螢幕尺寸版本出現（各 5 次，要求 200）")
for s in r["uncached"]: print(f"  {s['name']}：{summary(s['times'])}")
print("P4 開一張圖（各 5 次，1 萬個檔案的清單要求 1000）")
for f in r["folders"]: print(f"  {f['files']} 個檔案：第一張圖 {summary(f['firstImage'])}；清單完成 {summary(f['list'])}")
print("P5 依序看 200 張大圖，每 10 張的記憶體用量（MB，第一個是開始之前）")
print("  " + " ".join(f"{m:.0f}" for m in r["memory"]))
print("快速連續切換（每 30 毫秒一次、40 張，5 輪）")
for b in r["bursts"]: print(f"  停下到最後一張出現 {b['lastImage']:.0f}；過程中畫面換了 {b['shown']} 次，解碼 {b['decoded']} 張")
print("主執行緒單次被佔住的最長時間")
for name, value in r["longestStall"].items(): print(f"  {name}：{value:.0f}")
print("    其中：" + "，".join(f"{s['name']} {s['times'][0]:.0f}" for s in r["fullResolution"]))
print(f"P3 出現空白的次數：{r['blankCount']}")
PY
  exit 0
fi

ARGS=()
# 複製 $1 第一層的檔案（不含子資料夾），最多 $2 個；其餘的參數是額外的 find 條件。
# 各自放在有編號的資料夾裡，不同來源的同名資料夾才不會混在一起。
add_folder() {
  local source="$1" limit="$2" count=0 file target
  target="$WORK/images/${#ARGS[@]}/$(basename "$1")"
  shift 2
  mkdir -p "$target"
  while [ "$count" -lt "$limit" ] && IFS= read -r -d '' file; do
    cp "$file" "$target/"
    count=$((count + 1))
  done < <(find "$source" -maxdepth 1 -type f ! -name '.*' "$@" -print0 | sort -z)
  ARGS+=(--bench-decode "$target")
}
if [ ${#FOLDERS[@]} -gt 0 ]; then
  for FOLDER in "${FOLDERS[@]}"; do add_folder "$FOLDER" 100000; done
else
  Scripts/make-test-samples.sh >/dev/null
  add_folder build/test-samples/large 100000
  add_folder build/test-samples/basic 100000
  PICTURES="/System/Library/Desktop Pictures"
  if [ -d "$PICTURES" ]; then
    # 只取圖檔：同一層還有 .madesktop 等設定檔，會用掉名額。
    add_folder "$PICTURES" 12 \( -name '*.heic' -o -name '*.jpg' -o -name '*.png' \)
  fi
fi

open -g -n -W --stderr "$WORK/output.txt" -a "$APP" \
  --args --isolated "$WORK/isolated" "${ARGS[@]}" --bench-out "$WORK/decode.json"
[ -s "$WORK/decode.json" ] || { echo "量測沒有跑完：" >&2; cat "$WORK/output.txt" >&2; exit 1; }
mkdir -p build/bench
cp "$WORK/decode.json" build/bench/decode.json
python3 - build/bench/decode.json <<'PY'
import json, sys, unicodedata
report = json.load(open(sys.argv[1]))
wide = lambda s: sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in s)
def line(name, *cells):
    print(name + " " * max(1, 44 - wide(name)) + "".join(" " * max(1, 10 - wide(c)) + c for c in cells))
print(f"解碼時間（毫秒，3 次的中位數）。螢幕等級的長邊上限 {report['screenPixelSize']} 像素。")
line("檔名", "百萬像素", "縮圖", "螢幕", "完整", "舊做法")
for row in report["rows"]:
    line(f"{row['folder']}/{row['name']}",
         *(f"{row[k]:.1f}" for k in ("megapixels", "thumbnail", "screen", "full", "legacy")))
for failure in report["failures"]:
    print("解不出來：" + failure)
print(f"記憶體尖峰：{report['peakMemory']:.0f} MB；加上舊做法之後 {report['peakMemoryWithLegacy']:.0f} MB")
PY
