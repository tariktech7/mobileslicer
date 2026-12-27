#!/usr/bin/env bash
# Reproduzierbarer Komplett-Build fuer MobileSlicer Engine (iOS arm64 + Linux 20-mm-Wuerfeltest)
# Aufruf: bash engine/build.sh [all|ios|linux|clean]
# Alle Quellen und Build-Ausgaben bleiben in WSL unter ~/mobileslicer/engine-build (änderbar mit MS_ENGINE_ROOT).
set -euo pipefail

MODE="${1:-all}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}"
ORCA_COMMIT=1ee0b730a1e6484e55a631dd567b41c986fc1d6a
ANDROID_COMMIT=16b00a0

export JOBS="${JOBS:-4}"

if [ "$MODE" = "clean" ]; then
  echo ">>> Entferne Build-Ausgaben unter $ROOT (dl-cache bleibt erhalten) ..."
  rm -rf "$ROOT/build-deps-ios" "$ROOT/deps-ios" "$ROOT/build-libslic3r-ios" \
         "$ROOT/build-deps-linux" "$ROOT/deps-linux" "$ROOT/build-libslic3r-linux" \
         "$ROOT/smoke-ios" "$ROOT/stage" "$ROOT/logs" \
         "$ROOT/deps-ios-report.txt" "$ROOT/deps-linux-report.txt"
  exit 0
fi

# 1. Lokales ninja ohne System-Installation bereitstellen
mkdir -p "$ROOT/bin" "$ROOT/src" "$ROOT/logs"
if [ ! -x "$ROOT/bin/ninja" ]; then
  echo ">>> Lade ninja v1.12.1 nach $ROOT/bin ..."
  curl -fsSL -o "$ROOT/bin/ninja.zip" https://github.com/ninja-build/ninja/releases/download/v1.12.1/ninja-linux.zip
  unzip -oq "$ROOT/bin/ninja.zip" -d "$ROOT/bin"
  rm -f "$ROOT/bin/ninja.zip"
  chmod +x "$ROOT/bin/ninja"
fi

# 2. Basis-Quellen (orcaslicer-android @ 16b00a0 + OrcaSlicer @ 1ee0b730)
if [ ! -d "$ROOT/src/orcaslicer-android/.git" ]; then
  git clone https://github.com/LucasCoraca/orcaslicer-android.git "$ROOT/src/orcaslicer-android"
fi
git -C "$ROOT/src/orcaslicer-android" checkout -q "$ANDROID_COMMIT"

if [ ! -d "$ROOT/src/orcaslicer-src/.git" ]; then
  git init -q "$ROOT/src/orcaslicer-src"
  git -C "$ROOT/src/orcaslicer-src" remote add origin https://github.com/SoftFever/OrcaSlicer.git
fi
if [ "$(git -C "$ROOT/src/orcaslicer-src" rev-parse HEAD 2>/dev/null || true)" != "$ORCA_COMMIT" ]; then
  git -C "$ROOT/src/orcaslicer-src" fetch --depth 1 origin "$ORCA_COMMIT"
  git -C "$ROOT/src/orcaslicer-src" checkout -q --force "$ORCA_COMMIT"
fi
if [ ! -f "$ROOT/src/orcaslicer-src/deps/deps-android.cmake" ]; then
  git -C "$ROOT/src/orcaslicer-src" apply --index "$ROOT/src/orcaslicer-android/patches/orcaslicer-android.patch"
fi

# 3. iOS Build
if [ "$MODE" = "all" ] || [ "$MODE" = "ios" ]; then
  echo "=== [iOS] Schritt 1: Toolchain-Smoke-Test ==="
  mkdir -p "$ROOT/stage/tests"
  cp "$SCRIPT_DIR/ios-arm64.cmake" "$ROOT/stage/"
  cp -r "$SCRIPT_DIR/tests/"* "$ROOT/stage/tests/"
  cmake -S "$ROOT/stage/tests" -B "$ROOT/smoke-ios" -G Ninja \
    -DCMAKE_MAKE_PROGRAM="$ROOT/bin/ninja" \
    -DCMAKE_TOOLCHAIN_FILE="$ROOT/stage/ios-arm64.cmake" \
    -DCMAKE_BUILD_TYPE=Release
  cmake --build "$ROOT/smoke-ios" -j "$JOBS"
  file "$ROOT/smoke-ios/toolchain_smoke"

  echo "=== [iOS] Schritt 2: Abhaengigkeiten statisch (Wave 1-4; OCCT nur bei MS_ENABLE_STEP=1) ==="
  bash "$SCRIPT_DIR/build-deps-ios.sh" wave1
  bash "$SCRIPT_DIR/build-deps-ios.sh" wave2
  bash "$SCRIPT_DIR/build-deps-ios.sh" wave3
  bash "$SCRIPT_DIR/build-deps-ios.sh" wave4
  # Hinweis: OCCT 8.0.1 hat ~5.530 Dateien; fuer iOS standardmaessig uebersprungen (MS_ENABLE_STEP=OFF).

  echo "=== [iOS] Schritt 3+4: libslic3r + ms_engine + ms_engine_test ==="
  bash "$SCRIPT_DIR/build-libslic3r-ios.sh"
fi

# 4. Linux Build + 20-mm-Wuerfel
if [ "$MODE" = "all" ] || [ "$MODE" = "linux" ]; then
  echo "=== [Linux] Schritt 5: Abhaengigkeiten + libslic3r + 20-mm-Wuerfel ==="
  JOBS=6 bash "$SCRIPT_DIR/build-deps-linux.sh"
  JOBS=6 bash "$SCRIPT_DIR/build-linux.sh"
fi

echo "=== BUILD FERTIG ($MODE) ==="
