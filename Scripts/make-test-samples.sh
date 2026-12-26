#!/bin/bash
# 產生測試圖。內容由 Scripts/make-test-samples.swift 用系統內建的 ImageIO 與 CoreGraphics 畫出來，不下載任何東西。
# 已經存在的檔案會略過。各個檔案的用途見 docs/agents/development.md。
# 用法：Scripts/make-test-samples.sh [輸出資料夾] [--force]      預設輸出到 build/test-samples；--force 全部重做
set -euo pipefail
CALLER="$(pwd)"
cd "$(dirname "$0")/.."
OUT="build/test-samples"
FORCE=""
for ARG in "$@"; do
  case "$ARG" in
    --force) FORCE="--force" ;;
    -*) echo "不認得的參數：$ARG" >&2; exit 2 ;;
    /*) OUT="$ARG" ;;
    *) OUT="$CALLER/$ARG" ;;
  esac
done
# 編譯後再執行：大圖要逐點計算，直接用 swift 直譯會慢很多。
SOURCE=Scripts/make-test-samples.swift
TOOL=build/tools/make-test-samples
if [ ! -x "$TOOL" ] || [ "$SOURCE" -nt "$TOOL" ]; then
  mkdir -p build/tools
  xcrun swiftc -O -swift-version 6 -parse-as-library "$SOURCE" -o "$TOOL"
fi
"$TOOL" "$OUT" $FORCE
