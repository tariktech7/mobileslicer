#!/usr/bin/env bash
# Baut libslic3r + ms_engine + ms_engine_test unter Linux und slicet einen 20-mm-Wuerfel!
set -euo pipefail

ROOT="${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}"
ORCA_SRC="$ROOT/src/orcaslicer-src"
NINJA="$ROOT/bin/ninja"
B="$ROOT/build-libslic3r-linux"
PREFIX="$ROOT/deps-linux"
JOBS="${JOBS:-6}"

export PATH="$ROOT/bin:$PATH"
mkdir -p "$ROOT/stage/src" "$ROOT/stage/include" "$ROOT/stage/tests" "$ROOT/logs"
cp engine/CMakeLists.txt "$ROOT/stage/"
cp engine/include/ms_engine.h "$ROOT/stage/include/"
cp engine/src/ms_engine.cpp "$ROOT/stage/src/"
cp engine/src/nanosvg_impl.c "$ROOT/stage/src/"
cp engine/src/occt_stubs.cpp "$ROOT/stage/src/"
cp engine/tests/engine_link_test.c "$ROOT/stage/tests/"
cp engine/tests/generate_cube.py "$ROOT/stage/tests/"

# OBJ: letzte Zeile ohne Zeilenumbruch mitlesen
if ! grep -q "MobileSlicer: a last line" "$ORCA_SRC/src/libslic3r/Format/objparser.cpp"; then
  git -C "$ORCA_SRC" apply "$PWD/engine/patches/ms-obj-last-line.patch"
fi
# Vorschau: Pressure Advance beginnt bei 0 statt bei einem zufälligen Wert
if ! grep -q "MobileSlicer: never set otherwise" "$ORCA_SRC/src/libslic3r/GCode/GCodeProcessor.cpp"; then
  git -C "$ORCA_SRC" apply "$PWD/engine/patches/ms-pressure-advance-start.patch"
fi

# Linux nutzt System clang/clang++ (oder gcc/g++)
rm -rf "$B"
cmake -S "$ROOT/stage" -B "$B" -G Ninja \
  -DCMAKE_MAKE_PROGRAM="$NINJA" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=clang \
  -DCMAKE_CXX_COMPILER=clang++ \
  -DORCA_SRC="$ORCA_SRC" \
  -DDEPS_PREFIX="$PREFIX" \
  -DMS_ENABLE_STEP="${MS_ENABLE_STEP:-1}" \
  -DMS_BUILD_TESTS=ON \
  2>&1 | tee "$ROOT/logs/libslic3r-linux-configure.log"

cmake --build "$B" -j "$JOBS" 2>&1 | tee "$ROOT/logs/libslic3r-linux-build.log"

echo "=== 20-mm-Wuerfel generieren & slicen ==="
python3 "$ROOT/stage/tests/generate_cube.py" "$B/cube20.stl"
"$B/ms_engine_test" "$B/cube20.stl" "$B/cube20.gcode"
ls -lh "$B/cube20.gcode"
wc -l "$B/cube20.gcode"
head -n 30 "$B/cube20.gcode"
echo "--- G-CODE TAIL ---"
tail -n 20 "$B/cube20.gcode"
