#!/bin/bash
# Tests unter Linux und Build für iOS. Aufruf unter Windows im Projektordner:
#   wsl -u dado-build bash PrinterKit/check.sh
# Nicht als root starten, sonst entstehen fremde Sperrdateien im gemeinsamen Swift-Cache.
set -o pipefail
[ "$(id -u)" -ne 0 ] || { echo "Bitte mit: wsl -u dado-build"; exit 1; }
export PATH="$HOME/.local/share/swiftly/toolchains/6.4.0/usr/bin:$PATH"
cd "$(dirname "$0")" || exit 1
OUT="$HOME/.cache/mobileslicer"; mkdir -p "$OUT"
swift test -j 3 --scratch-path "$OUT/pk-linux" > "$OUT/pk-linux.log" 2>&1 & T=$!
swift build -j 3 --swift-sdk darwin --build-system native --triple arm64-apple-ios \
  --scratch-path "$OUT/pk-ios" > "$OUT/pk-ios.log" 2>&1 & B=$!
wait $T; t=$?; wait $B; b=$?
grep -E "error:|error |failed|Executed" "$OUT/pk-linux.log" | tail -15
grep -E "error:|Build complete" "$OUT/pk-ios.log" | tail -15
echo "Tests: $t · iOS-Build: $b (0 = gut)"; [ $t -eq 0 ] && [ $b -eq 0 ]
