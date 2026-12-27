#!/usr/bin/env bash
# Stellt den fertigen iOS-Ausgabeordner (Bibliotheken, Header, Ressourcen, Linker-Flags) zusammen.
# Aufruf: bash engine/package-ios-dist.sh
set -euo pipefail

ROOT="${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}"
DIST="$ROOT/dist"
CORE_IOS="$ROOT/build-core-ios"
SLIC3R_IOS="$ROOT/build-libslic3r-ios"
DEPS_IOS="$ROOT/deps-ios"
LLVM_BIN="${MS_SWIFT_TOOLCHAIN:-$HOME/.local/share/swiftly/toolchains/6.4.0/usr/bin}"

echo ">>> Erzeuge Ausgabeordner: $DIST"
mkdir -p "$DIST/include" "$DIST/lib"

# 1. Oeffentlicher C-Header (unveraendert aus app/Engine/include/orca_core.h)
cp "app/Engine/include/orca_core.h" "$DIST/include/orca_core.h"

# 2. Alle statischen iOS-Bibliotheken (arm64-apple-ios17.0)
rm -f "$DIST/lib/"*.a
cp "$CORE_IOS/liborcacore.a" "$DIST/lib/"
cp "$CORE_IOS/liblibvgcode.a" "$DIST/lib/"
cp "$CORE_IOS/deps_src/imgui/libimgui.a" "$DIST/lib/"
cp "$CORE_IOS/deps_src/imguizmo/libimguizmo.a" "$DIST/lib/"
cp "$CORE_IOS/deps_src/md4c/src/libmd4c-html.a" "$DIST/lib/"
cp "$CORE_IOS/deps_src/md4c/src/libmd4c.a" "$DIST/lib/"
cp "$SLIC3R_IOS/libslic3r/liblibslic3r.a" "$DIST/lib/"
cp "$SLIC3R_IOS/libslic3r/liblibslic3r_cgal.a" "$DIST/lib/"
cp "$SLIC3R_IOS/deps_src/libnest2d/liblibnest2d.a" "$DIST/lib/"
cp "$SLIC3R_IOS/deps_src/clipper2/libClipper2.a" "$DIST/lib/"
cp "$SLIC3R_IOS/deps_src/admesh/libadmesh.a" "$DIST/lib/"
cp "$SLIC3R_IOS/deps_src/glu-libtess/libglu-libtess.a" "$DIST/lib/"
cp "$SLIC3R_IOS/deps_src/mcut/libmcut.a" "$DIST/lib/"
cp "$SLIC3R_IOS/deps_src/miniz/libminiz_static.a" "$DIST/lib/"
cp "$SLIC3R_IOS/deps_src/minilzo/libminilzo_static.a" "$DIST/lib/"
cp "$SLIC3R_IOS/deps_src/qoi/libqoi.a" "$DIST/lib/"
cp "$SLIC3R_IOS/lib/libsemver.a" "$DIST/lib/"
cp -L "$DEPS_IOS/lib/"*.a "$DIST/lib/"
# Statische OCCT-Bibliotheken (STEP/SVG/TextShape) aus deps-ios/lib/occt uebernehmen
if [ -d "$DEPS_IOS/lib/occt" ]; then
  cp -L "$DEPS_IOS/lib/occt/"*.a "$DIST/lib/"
fi
# libpng.a ist ein Symlink auf libpng16.a -> Duplikat vermeiden
rm -f "$DIST/lib/libpng.a"

# 3. Ressourcen sicherstellen
if [ ! -f "$DIST/resources/info/nozzle_info.json" ]; then
  bash engine/pack-resources.sh "$DIST/resources"
fi

# 4. Linker-Flags-Datei schreiben
cat > "$DIST/linker-flags.txt" <<'EOF'
# Linker-Flags fuer MobileSlicer iOS-App (arm64-apple-ios17.0)
# Einbindung gegen dist/include/orca_core.h und dist/lib/*.a

# Suchpfad
-L<PFAD_ZU_DIST>/lib

# Eigene Bibliotheken (Kern + Slicer + UI-Helfer)
-lorcacore
-llibslic3r
-llibslic3r_cgal
-lTKDESTEP
-lTKDE
-lTKXCAF
-lTKXSBase
-lTKVCAF
-lTKCAF
-lTKLCAF
-lTKCDF
-lTKV3d
-lTKService
-lTKMesh
-lTKBO
-lTKPrim
-lTKHLR
-lTKShHealing
-lTKTopAlgo
-lTKGeomAlgo
-lTKBRep
-lTKGeomBase
-lTKG3d
-lTKG2d
-lTKMath
-lTKernel
-llibvgcode
-limguizmo
-limgui
-lmd4c-html
-lmd4c
-llibnest2d
-lClipper2
-ladmesh
-lglu-libtess
-lmcut
-lminiz_static
-lminilzo_static
-lqoi
-lsemver

# Statische Abhaengigkeiten (deps-ios)
-lcurl
-lopencv_core
-lopencv_imgproc
-lopencv_imgcodecs
-lassimp
-ldraco
-lexpat
-lfreetype
-ljpeg
-llibnoise_static
-lnlopt
-lpng16
-lqhullcpp
-lqhullstatic_r

-lssl
-lcrypto
-lopenvdb
-lblosc
-lHalf-2_5
-lIex-2_5
-lImath-2_5
-lIlmThread-2_5
-lIexMath-2_5
-lgmp
-lgmpxx
-lmpfr
-ltbb
-ltbbmalloc
-lz
-lboost_system
-lboost_filesystem
-lboost_thread
-lboost_log
-lboost_log_setup
-lboost_locale
-lboost_regex
-lboost_chrono
-lboost_atomic
-lboost_date_time
-lboost_iostreams
-lboost_program_options
-lboost_nowide

# System-Bibliotheken & Apple-Frameworks (iOS 17.0+)
-lc++
-liconv
-framework OpenGLES
-framework Foundation
-framework CoreFoundation
-framework ModelIO
-framework Security
-framework SystemConfiguration
-framework UIKit
EOF

echo "=== DIST UEBERSICHT ==="
du -sh "$DIST" "$DIST/include" "$DIST/lib" "$DIST/resources"
echo "Anzahl .a Dateien: $(ls -1 "$DIST/lib/"*.a | wc -l)"

echo "=== VERIFY iOS SYMBOLE (liborcacore.a) ==="
"$LLVM_BIN/llvm-nm" -gU "$DIST/lib/liborcacore.a" | grep -E ' _orca_(init|call|pure|tr|string_free|gl_|vp_|preview_set)' | sort -u

echo "=== VERIFY iOS BINARY (core_smoke_test) ==="
"$LLVM_BIN/llvm-objdump" --macho --private-headers "$CORE_IOS/core_smoke_test" | grep -E "cputype|LC_BUILD_VERSION|platform|minos|sdk" -A 1 | head -n 16
"$LLVM_BIN/llvm-objdump" --macho --dylibs-used "$CORE_IOS/core_smoke_test"
