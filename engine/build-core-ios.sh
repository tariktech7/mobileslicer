#!/usr/bin/env bash
# Baut liborcacore.a + core_smoke_test fuer arm64-apple-ios17.0 (OpenGL ES 3 ueber iOS-Framework).
set -euo pipefail

ROOT="${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}"
ORCA_SRC="$ROOT/src/orcaslicer-src"
ANDROID_REF="$ROOT/src/orcaslicer-android"
B="${MS_CORE_BUILD_DIR:-$ROOT/build-core-ios}"
STAGE="${MS_CORE_STAGE_DIR:-$ROOT/stage-core}"
LOGS="${MS_CORE_LOGS_DIR:-$ROOT/logs}"
TOOLCHAIN="$ROOT/stage/ios-arm64.cmake"
JOBS="${JOBS:-4}"

export PATH="$ROOT/bin:${MS_SWIFT_TOOLCHAIN:-$HOME/.local/share/swiftly/toolchains/6.4.0/usr/bin}:$PATH"

# 1. libcurl statisch fuer iOS bauen (falls noch nicht vorhanden)
bash engine/build-curl-ios.sh

# 2. Quellen stagen (Header unveraendert aus app/Engine/include/orca_core.h)
mkdir -p "$STAGE/public_include" "$STAGE/core" "$STAGE/patches" "$B" "$LOGS"
cp "app/Engine/include/orca_core.h" "$STAGE/public_include/orca_core.h"
cp -r engine/core/* "$STAGE/core/"
rm -f "$STAGE/patches/"ms-core-*.patch
cp engine/patches/ms-core-*.patch "$STAGE/patches/" 2>/dev/null || true
cp -p engine/patches/ms-vgcode-ios.patch "$STAGE/patches/"
mkdir -p "$STAGE/core/tests"
cp engine/tests/core_smoke_test.c "$STAGE/core/tests/"
cp engine/ios-arm64.cmake "$ROOT/stage/ios-arm64.cmake"

# 2b. mobile/core/src stagen und Patches aus engine/patches/ms-core-*.patch anwenden
python3 "$STAGE/core/apply_core_patches.py" \
  "$ANDROID_REF/mobile/core/src" \
  "$STAGE/patches" \
  "$B/mobile_core_src"

# 3. mobile_core_gen.cmake aus unveraenderter Upstream-CMakeLists.txt erzeugen
python3 "$STAGE/core/generate_cmake.py" \
  "$ANDROID_REF/mobile/core/CMakeLists.txt" \
  "$B/mobile_core_gen.cmake"

# BBLNetworkPlugin-Stub in den generierten Utils-Ordner legen
mkdir -p "$B/upstream/slic3r/Utils"
cp "$STAGE/core/compat_no_python/BBLNetworkPlugin.hpp" "$B/upstream/slic3r/Utils/BBLNetworkPlugin.hpp"

# 4. Konfigurieren & Bauen
echo ">>> Configuring liborcacore (arm64-apple-ios17.0) ..."
cmake -S "$STAGE/core" -B "$B" -G Ninja \
  -DCMAKE_MAKE_PROGRAM="$ROOT/bin/ninja" \
  -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" \
  -DCMAKE_BUILD_TYPE=Release \
  -DORCA_SRC="$ORCA_SRC" \
  -DANDROID_REF="$ANDROID_REF" \
  -DMS_MOBILE_CORE_SRC="$B/mobile_core_src" \
  -DMS_PUBLIC_INCLUDE="$STAGE/public_include" \
  -DDEPS_PREFIX="$ROOT/deps-ios" \
  -DLIBSLIC3R_BUILD_DIR="$ROOT/build-libslic3r-ios" \
  -DMS_ENABLE_STEP="${MS_ENABLE_STEP:-1}" \
  -DMS_BUILD_TESTS=ON \
  2>&1 | tee "$LOGS/core-ios-configure.log"

echo ">>> Building liborcacore + core_smoke_test (iOS, JOBS=$JOBS) ..."
cmake --build "$B" -j "$JOBS" -- -k 0 2>&1 | tee "$LOGS/core-ios-build.log"

echo "=== VERIFY iOS CORE ARTIFACTS ==="
ls -lh "$B/liborcacore.a" "$B/liblibvgcode.a" "$B/deps_src/imgui/libimgui.a" "$B/deps_src/imguizmo/libimguizmo.a" "$B/deps_src/md4c/src/libmd4c-html.a" "$B/core_smoke_test"
file "$B/core_smoke_test"
llvm-objdump --macho --dylibs-used "$B/core_smoke_test"
