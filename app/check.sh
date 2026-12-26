#!/bin/bash
# Im Projektordner: wsl -u dado-build bash app/check.sh
set -euo pipefail
[ "$(id -u)" -ne 0 ] || { echo "Bitte mit wsl -u dado-build starten"; exit 1; }
export PATH="$HOME/.local/share/swiftly/toolchains/6.4.0/usr/bin:$PATH"
cd "$(dirname "$0")"
OUT="${MS_OUT:-$HOME/.cache/mobileslicer}"
mkdir -p "$OUT"
clang -std=c11 -Wall -Werror -fsyntax-only -x c Engine/include/orca_core.h
clang++ -std=c++17 -Wall -Werror -fsyntax-only -x c++ Engine/include/orca_core.h
swift test -j 3 --scratch-path "$OUT/app-linux"
swift build -j 3 --swift-sdk darwin --build-system native --triple arm64-apple-ios \
  --target MobileSlicerApp --scratch-path "$OUT/app-ios"
