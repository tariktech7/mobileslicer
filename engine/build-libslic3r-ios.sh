#!/usr/bin/env bash
set -euo pipefail

ROOT="${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}"
export ORCA_SRC="$ROOT/src/orcaslicer-src"
NINJA="$ROOT/bin/ninja"
TOOLCHAIN="$ROOT/stage/ios-arm64.cmake"
B="$ROOT/build-libslic3r-ios"
PREFIX="$ROOT/deps-ios"
JOBS="${JOBS:-4}"

# 1. Stage engine files (ohne Spaces im Pfad)
mkdir -p "$ROOT/stage/src" "$ROOT/stage/include" "$ROOT/stage/tests" "$ROOT/logs"
cp engine/ios-arm64.cmake "$ROOT/stage/"
cp engine/CMakeLists.txt "$ROOT/stage/"
cp engine/include/ms_engine.h "$ROOT/stage/include/"
cp engine/src/ms_engine.cpp "$ROOT/stage/src/"
cp engine/src/nanosvg_impl.c "$ROOT/stage/src/"
cp engine/src/occt_stubs.cpp "$ROOT/stage/src/"
cp engine/tests/engine_link_test.c "$ROOT/stage/tests/"

# 2. Cleanly guard OCCT in orcaslicer-src/src/libslic3r/Format/STEP.hpp & CMakeLists.txt
python3 - <<'PY'
import os
from pathlib import Path

orca = Path(os.environ["ORCA_SRC"])

# Guard Format/STEP.hpp
step_hpp = orca / "src/libslic3r/Format/STEP.hpp"
txt = step_hpp.read_text()
if "MS_DISABLE_OCCT" not in txt:
    stub = """#ifndef slic3r_Format_STEP_hpp_
#define slic3r_Format_STEP_hpp_
#ifdef MS_DISABLE_OCCT
#include <boost/filesystem/path.hpp>
#include <boost/filesystem.hpp>
#include <atomic>
#include <functional>
#include <string>
#include <vector>
namespace Slic3r {
class TriangleMesh; class Model; class ModelObject;
const int LOAD_STEP_STAGE_READ_FILE = 0;
const int LOAD_STEP_STAGE_GET_SOLID = 1;
const int LOAD_STEP_STAGE_GET_MESH  = 2;
const int LOAD_STEP_STAGE_NUM       = 3;
const int LOAD_STEP_STAGE_UNIT_NUM  = 5;
typedef std::function<void(int load_stage, int current, int total, bool& cancel)> ImportStepProgressFn;
typedef std::function<void(bool isUtf8)> StepIsUtf8Fn;
extern bool load_step(const char *path, Model *model, bool& is_cancel, double linear_deflection = 0.003, double angle_deflection = 0.5, bool isSplitCompound = false, ImportStepProgressFn proFn = nullptr, StepIsUtf8Fn isUtf8Fn = nullptr, long& mesh_face_num = *(new long(-1)));
class StepPreProcessor {
    enum class EncodedType : unsigned char { UTF8, GBK, OTHER };
public:
    bool preprocess(const char* path, std::string &output_path);
    static bool isUtf8File(const char* path);
    static bool isUtf8(const std::string str);
private:
    static bool isGBK(const std::string str);
    static int preNum(const unsigned char byte);
    EncodedType m_encode_type = EncodedType::UTF8;
};
class Step {
public:
    enum class Step_Status { LOAD_SUCCESS, LOAD_ERROR, CANCEL, MESH_SUCCESS, MESH_ERROR };
    Step(boost::filesystem::path path, ImportStepProgressFn stepFn = nullptr, StepIsUtf8Fn isUtf8Fn = nullptr);
    Step(std::string path, ImportStepProgressFn stepFn = nullptr, StepIsUtf8Fn isUtf8Fn = nullptr);
    ~Step();
    Step_Status load();
    unsigned int get_triangle_num(double linear_deflection, double angle_deflection);
    unsigned int get_triangle_num_tbb(double linear_deflection, double angle_deflection);
    void clean_mesh_data();
    Step_Status mesh(Model* model, bool& is_cancel, bool isSplitCompound, double linear_deflection = 0.003, double angle_deflection = 0.5);
    std::atomic<bool> m_stop_mesh{false};
    void update_process(int load_stage, int current, int total, bool& cancel);
private:
    std::string m_path;
    ImportStepProgressFn m_stepFn;
    StepIsUtf8Fn m_utf8Fn;
};
} // namespace Slic3r
#else
"""
    txt = txt.replace("#ifndef slic3r_Format_STEP_hpp_\n#define slic3r_Format_STEP_hpp_\n", stub, 1)
    txt = txt.replace("#endif /* slic3r_Format_STEP_hpp_ */", "#endif // MS_DISABLE_OCCT\n#endif /* slic3r_Format_STEP_hpp_ */", 1)
    step_hpp.write_text(txt)
    print("Patched Format/STEP.hpp")

# Guard src/libslic3r/CMakeLists.txt
cm = orca / "src/libslic3r/CMakeLists.txt"
ct = cm.read_text()
if "MS_ENABLE_STEP" not in ct:
    # Wrap OCCT find_package + OCCT_LIBS
    old_occt = 'set(OpenCASCADE_DIR "${_orca_deps_prefix}/lib/cmake/occt")\nfind_package(OpenCASCADE REQUIRED)\ntarget_include_directories(libslic3r SYSTEM PUBLIC ${OpenCASCADE_INCLUDE_DIR})'
    new_occt = 'if (NOT DEFINED MS_ENABLE_STEP OR MS_ENABLE_STEP)\nset(OpenCASCADE_DIR "${_orca_deps_prefix}/lib/cmake/occt")\nfind_package(OpenCASCADE REQUIRED)\ntarget_include_directories(libslic3r SYSTEM PUBLIC ${OpenCASCADE_INCLUDE_DIR})\nendif()'
    assert old_occt in ct, "OCCT block not found"
    ct = ct.replace(old_occt, new_occt, 1)

    old_libs = 'set(OCCT_LIBS\n    TKDESTEP'
    new_libs = 'if (NOT DEFINED MS_ENABLE_STEP OR MS_ENABLE_STEP)\nset(OCCT_LIBS\n    TKDESTEP'
    assert old_libs in ct, "OCCT_LIBS block not found"
    ct = ct.replace(old_libs, new_libs, 1)

    old_end = '    TKMath\n    TKernel\n)'
    new_end = '    TKMath\n    TKernel\n)\nelse()\nset(OCCT_LIBS "")\nendif()'
    assert old_end in ct, "OCCT_LIBS end not found"
    ct = ct.replace(old_end, new_end, 1)

    # Remove OCCT source files when MS_ENABLE_STEP=OFF
    for srcfile in ["    Format/STEP.cpp\n", "    Format/svg.cpp\n", "    Shape/TextShape.cpp\n"]:
        assert srcfile in ct, f"Missing {srcfile}"
        ct = ct.replace(srcfile, "", 1)
    ct = ct.replace(
        "add_library(libslic3r STATIC ${lisbslic3r_sources}",
        "if (NOT DEFINED MS_ENABLE_STEP OR MS_ENABLE_STEP)\n    list(APPEND lisbslic3r_sources Format/STEP.cpp Format/svg.cpp Shape/TextShape.cpp)\nendif()\nadd_library(libslic3r STATIC ${lisbslic3r_sources}",
        1
    )
    # Remove opencv_world hard requirement inside find_package
    ct = ct.replace("find_package(OpenCV REQUIRED core)", "if (NOT TARGET opencv_core)\n    find_package(OpenCV REQUIRED COMPONENTS core imgproc imgcodecs)\nendif()", 1)
    ct = ct.replace("find_package(Draco REQUIRED)", "if (NOT TARGET draco::draco)\n    find_package(Draco REQUIRED)\nendif()", 1)
    cm.write_text(ct)
    print("Patched src/libslic3r/CMakeLists.txt")
# Also guard if patched earlier without TARGET checks
cm = orca / "src/libslic3r/CMakeLists.txt"
ct = cm.read_text()
changed = False
if "if (NOT TARGET opencv_core)" not in ct and "find_package(OpenCV REQUIRED COMPONENTS core imgproc imgcodecs)" in ct:
    ct = ct.replace("find_package(OpenCV REQUIRED COMPONENTS core imgproc imgcodecs)", "if (NOT TARGET opencv_core)\n    find_package(OpenCV REQUIRED COMPONENTS core imgproc imgcodecs)\nendif()", 1)
    changed = True
if "if (NOT TARGET draco::draco)" not in ct and "find_package(Draco REQUIRED)" in ct:
    ct = ct.replace("find_package(Draco REQUIRED)", "if (NOT TARGET draco::draco)\n    find_package(Draco REQUIRED)\nendif()", 1)
    changed = True
if changed:
    cm.write_text(ct)
    print("Updated TARGET guards in src/libslic3r/CMakeLists.txt")
PY

# Save clean diff back into engine/patches/ only if absent
mkdir -p engine/patches
if [ ! -f engine/patches/ms-disable-occt.patch ]; then
  git -C "$ORCA_SRC" diff src/libslic3r/Format/STEP.hpp src/libslic3r/CMakeLists.txt > engine/patches/ms-disable-occt.patch
fi

# 2b. Apply iOS utils patch (guard libproc.h / proc_pidpath on TARGET_OS_IPHONE)
if ! grep -q "TARGET_OS_IPHONE" "$ORCA_SRC/src/libslic3r/utils.cpp"; then
  git -C "$ORCA_SRC" apply "$PWD/engine/patches/ms-ios-utils.patch"
  echo "Applied ms-ios-utils.patch"
fi

# OBJ: letzte Zeile ohne Zeilenumbruch mitlesen
if ! grep -q "MobileSlicer: a last line" "$ORCA_SRC/src/libslic3r/Format/objparser.cpp"; then
  git -C "$ORCA_SRC" apply "$PWD/engine/patches/ms-obj-last-line.patch"
fi
# Vorschau: Pressure Advance beginnt bei 0 statt bei einem zufälligen Wert
if ! grep -q "MobileSlicer: never set otherwise" "$ORCA_SRC/src/libslic3r/GCode/GCodeProcessor.cpp"; then
  git -C "$ORCA_SRC" apply "$PWD/engine/patches/ms-pressure-advance-start.patch"
fi

# 3. Configure & build libslic3r + ms_engine + ms_engine_test for arm64-apple-ios17.0
export PATH="$ROOT/bin:${MS_SWIFT_TOOLCHAIN:-$HOME/.local/share/swiftly/toolchains/6.4.0/usr/bin}:$PATH"
rm -rf "$B"
echo ">>> Configuring libslic3r for arm64-apple-ios17.0 ..."
cmake -S "$ROOT/stage" -B "$B" -G Ninja \
  -DCMAKE_MAKE_PROGRAM="$NINJA" \
  -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" \
  -DCMAKE_BUILD_TYPE=Release \
  -DORCA_SRC="$ORCA_SRC" \
  -DDEPS_PREFIX="$PREFIX" \
  -DMS_ENABLE_STEP="${MS_ENABLE_STEP:-1}" \
  -DMS_BUILD_TESTS=ON \
  2>&1 | tee "$ROOT/logs/libslic3r-ios-configure.log"

echo ">>> Building libslic3r + ms_engine + ms_engine_test (JOBS=$JOBS) ..."
cmake --build "$B" -j "$JOBS" 2>&1 | tee "$ROOT/logs/libslic3r-ios-build.log"

echo "=== VERIFY iOS ARTIFACTS ==="
ls -lh "$B/libslic3r/liblibslic3r.a" "$B/libms_engine.a" "$B/ms_engine_test"
file "$B/ms_engine_test"
llvm-objdump --macho --private-headers "$B/ms_engine_test" \
  | grep -E "cputype|LC_BUILD_VERSION|platform|minos|sdk" -A 2 | head -n 20
