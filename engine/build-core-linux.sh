#!/usr/bin/env bash
# Baut liborcacore.a + core_smoke_test fuer Linux x86_64 und fuehrt den End-to-End-Test aus.
set -euo pipefail

ROOT="${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}"
ORCA_SRC="$ROOT/src/orcaslicer-src"
ANDROID_REF="$ROOT/src/orcaslicer-android"
B="${MS_CORE_BUILD_DIR:-$ROOT/build-core-linux}"
STAGE="${MS_CORE_STAGE_DIR:-$ROOT/stage-core}"
LOGS="${MS_CORE_LOGS_DIR:-$ROOT/logs}"
JOBS="${JOBS:-4}"

export PATH="$ROOT/bin:$PATH"
mkdir -p "$STAGE/public_include" "$STAGE/core" "$STAGE/patches" "$B" "$LOGS"

# Header unveraendert aus app/Engine/include/orca_core.h uebernehmen (mtime erhalten fuer inkrementelles Ninja)
cp -u "app/Engine/include/orca_core.h" "$STAGE/public_include/orca_core.h"
cp -ru engine/core/* "$STAGE/core/"
rm -f "$STAGE/patches/"ms-core-*.patch
cp engine/patches/ms-core-*.patch "$STAGE/patches/" 2>/dev/null || true
cp -p engine/patches/ms-vgcode-ios.patch "$STAGE/patches/"
mkdir -p "$STAGE/core/tests"
cp -u engine/tests/core_smoke_test.c "$STAGE/core/tests/"

# mobile/core/src stagen und Patches aus engine/patches/ms-core-*.patch anwenden (Upstream bleibt unberuehrt)
python3 "$STAGE/core/apply_core_patches.py" \
  "$ANDROID_REF/mobile/core/src" \
  "$STAGE/patches" \
  "$B/mobile_core_src"

# mobile_core_gen.cmake direkt aus unveraenderter Upstream-CMakeLists.txt erzeugen
python3 "$STAGE/core/generate_cmake.py" \
  "$ANDROID_REF/mobile/core/CMakeLists.txt" \
  "$B/mobile_core_gen.cmake"

# BBLNetworkPlugin-Stub in den generierten Utils-Ordner legen (ueberlagert Upstream)
mkdir -p "$B/upstream/slic3r/Utils"
cp "$STAGE/core/compat_no_python/BBLNetworkPlugin.hpp" "$B/upstream/slic3r/Utils/BBLNetworkPlugin.hpp"

echo ">>> Configuring liborcacore (Linux x86_64) ..."
cmake -S "$STAGE/core" -B "$B" -G Ninja \
  -DCMAKE_MAKE_PROGRAM="$ROOT/bin/ninja" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=clang \
  -DCMAKE_CXX_COMPILER=clang++ \
  -DORCA_SRC="$ORCA_SRC" \
  -DANDROID_REF="$ANDROID_REF" \
  -DMS_MOBILE_CORE_SRC="$B/mobile_core_src" \
  -DMS_PUBLIC_INCLUDE="$STAGE/public_include" \
  -DDEPS_PREFIX="$ROOT/deps-linux" \
  -DLIBSLIC3R_BUILD_DIR="$ROOT/build-libslic3r-linux" \
  -DMS_ENABLE_STEP="${MS_ENABLE_STEP:-1}" \
  -DMS_BUILD_TESTS=ON \
  2>&1 | tee "$LOGS/core-linux-configure.log"

echo ">>> Building liborcacore + core_smoke_test (JOBS=$JOBS) ..."
cmake --build "$B" -j "$JOBS" -- -k 0 2>&1 | tee "$LOGS/core-linux-build.log"
ls -lh "$B/liborcacore.a" "$B/core_smoke_test"
