#!/usr/bin/env bash
# Baut die benoetigten statischen Abhaengigkeiten fuer Linux x86_64 aus dl-cache/
# Keine System-Installation noetig; nutzt die bereits geladenen Archive.
set -euo pipefail

ROOT="${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}"
ORCA_SRC="$ROOT/src/orcaslicer-src"
DL="$ROOT/dl-cache"
B="$ROOT/build-deps-linux"
PREFIX="$ROOT/deps-linux"
NINJA="$ROOT/bin/ninja"
REPORT="$ROOT/deps-linux-report.txt"
JOBS="${JOBS:-6}"

export PATH="$ROOT/bin:$PATH"
mkdir -p "$DL" "$B" "$PREFIX" "$ROOT/logs"
touch "$REPORT"

log_result() {
  local name="$1" status="$2" secs="$3" note="${4:-}"
  printf "%-14s | %-6s | %4ss | %s\n" "$name" "$status" "$secs" "$note" | tee -a "$REPORT"
}

unpack() {
  local file="$1" dir="$2"
  rm -rf "$B/$dir"
  mkdir -p "$B/$dir"
  case "$file" in
    *.tar.gz|*.tgz) tar -xzf "$DL/$file" -C "$B/$dir" --strip-components=1 ;;
    *.tar.bz2)      tar -xjf "$DL/$file" -C "$B/$dir" --strip-components=1 ;;
    *.zip)
      local tmp="$B/.tmp-$dir"
      rm -rf "$tmp"; mkdir -p "$tmp"
      unzip -q "$DL/$file" -d "$tmp"
      local inner
      inner="$(find "$tmp" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
      mv "$inner"/* "$inner"/.[!.]* "$B/$dir/" 2>/dev/null || true
      rm -rf "$tmp"
      ;;
  esac
}

cmake_dep() {
  local name="$1" src="$2" marker="$3"
  shift 3
  if [ -e "$PREFIX/$marker" ]; then
    log_result "$name" "SKIP" "0" "$marker"
    return 0
  fi
  local t0; t0=$(date +%s)
  local bdir="$B/${name}-build"
  rm -rf "$bdir"
  if {
    cmake -S "$src" -B "$bdir" -G Ninja \
      -DCMAKE_MAKE_PROGRAM="$NINJA" \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX="$PREFIX" \
      -DCMAKE_PREFIX_PATH="$PREFIX" \
      -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
      -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
      -DBUILD_SHARED_LIBS=OFF \
      -DBUILD_TESTING=OFF \
      "$@" &&
    cmake --build "$bdir" -j "$JOBS" &&
    cmake --install "$bdir"
  } > "$ROOT/logs/linux-dep-${name}.log" 2>&1; then
    log_result "$name" "OK" "$(( $(date +%s) - t0 ))" "$marker"
  else
    log_result "$name" "FAIL" "$(( $(date +%s) - t0 ))" "siehe logs/linux-dep-${name}.log"
    return 1
  fi
}

# ZLIB
if [ ! -e "$PREFIX/lib/libz.a" ]; then
  unpack "zlib-1.2.13.zip" "zlib"
  cmake -S "$B/zlib" -B "$B/zlib-build" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DBUILD_SHARED_LIBS=OFF \
    -DCMAKE_C_FLAGS="-fPIC -Wno-deprecated-non-prototype" > "$ROOT/logs/linux-dep-ZLIB.log" 2>&1
  cmake --build "$B/zlib-build" --target zlibstatic -j "$JOBS" >> "$ROOT/logs/linux-dep-ZLIB.log" 2>&1
  mkdir -p "$PREFIX/lib" "$PREFIX/include"
  cp "$B/zlib-build/libz.a" "$PREFIX/lib/"
  cp "$B/zlib/zlib.h" "$B/zlib-build/zconf.h" "$PREFIX/include/"
  log_result "ZLIB" "OK" "0" "lib/libz.a"
fi

# EXPAT
cmake_dep "EXPAT" "$ORCA_SRC/deps/EXPAT/expat" "lib/libexpat.a" \
  -DEXPAT_BUILD_TOOLS=OFF -DEXPAT_BUILD_EXAMPLES=OFF -DEXPAT_BUILD_TESTS=OFF -DEXPAT_SHARED_LIBS=OFF

# Eigen3
if [ ! -e "$PREFIX/include/eigen3/Eigen/Core" ]; then
  unpack "eigen-5.0.1.zip" "eigen"
  cmake_dep "Eigen3" "$B/eigen" "include/eigen3/Eigen/Core" -DEIGEN_BUILD_TESTING=OFF -DEIGEN_BUILD_DOC=OFF -DEIGEN_BUILD_BLAS=OFF -DEIGEN_BUILD_LAPACK=OFF
fi

# cereal
if [ ! -e "$PREFIX/include/cereal/cereal.hpp" ]; then
  unpack "cereal-1.3.0.zip" "cereal"
  cmake_dep "cereal" "$B/cereal" "include/cereal/cereal.hpp" -DJUST_INSTALL_CEREAL=ON -DSKIP_PORTABILITY_TEST=ON -DWITH_WERROR=OFF
fi

# NanoSVG
if [ ! -e "$PREFIX/include/nanosvg.h" ]; then
  unpack "nanosvg.zip" "nanosvg"
  cp "$B/nanosvg/src/"*.h "$PREFIX/include/"
  log_result "NanoSVG" "OK" "0" "header-only"
fi

# libnoise
if [ ! -e "$PREFIX/lib/liblibnoise_static.a" ] && [ ! -e "$PREFIX/lib/libnoise.a" ]; then
  unpack "libnoise-1.0.zip" "libnoise"
  cmake_dep "libnoise" "$B/libnoise" "lib/liblibnoise_static.a" -DNOISE_BUILD_UTILS=OFF
fi

# NLopt
if [ ! -e "$PREFIX/lib/libnlopt.a" ]; then
  unpack "nlopt-2.5.0.tar.gz" "nlopt"
  cmake_dep "NLopt" "$B/nlopt" "lib/libnlopt.a" -DNLOPT_PYTHON=OFF -DNLOPT_OCTAVE=OFF -DNLOPT_MATLAB=OFF -DNLOPT_GUILE=OFF -DNLOPT_SWIG=OFF -DNLOPT_TESTS=OFF
fi

# Qhull
if [ ! -e "$PREFIX/lib/libqhullstatic_r.a" ]; then
  unpack "qhull-8.0.2.zip" "qhull"
  cmake_dep "Qhull" "$B/qhull" "lib/libqhullstatic_r.a" -DBUILD_STATIC_LIBS=ON -DBUILD_SHARED_LIBS=OFF
fi

# PNG
if [ ! -e "$PREFIX/lib/libpng16.a" ]; then
  unpack "libpng-1.6.35.zip" "libpng"
  cmake_dep "PNG" "$B/libpng" "lib/libpng16.a" -DPNG_SHARED=OFF -DPNG_STATIC=ON -DPNG_TESTS=OFF \
    -DZLIB_LIBRARY="$PREFIX/lib/libz.a" -DZLIB_INCLUDE_DIR="$PREFIX/include"
fi

# JPEG
if [ ! -e "$PREFIX/lib/libjpeg.a" ]; then
  unpack "libjpeg-turbo-3.2.0.zip" "libjpeg-turbo"
  cmake_dep "JPEG" "$B/libjpeg-turbo" "lib/libjpeg.a" -DENABLE_SHARED=OFF -DENABLE_STATIC=ON -DWITH_SIMD=OFF -DWITH_TOOLS=OFF -DWITH_TURBOJPEG=OFF
fi

# FreeType
if [ ! -e "$PREFIX/lib/libfreetype.a" ]; then
  unpack "freetype-2.12.1.tar.gz" "freetype"
  cmake_dep "FreeType" "$B/freetype" "lib/libfreetype.a" -DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_BZIP2=ON -DFT_DISABLE_BROTLI=ON -DFT_DISABLE_PNG=ON -DFT_REQUIRE_ZLIB=TRUE \
    -DZLIB_LIBRARY="$PREFIX/lib/libz.a" -DZLIB_INCLUDE_DIR="$PREFIX/include"
fi

# Draco
if [ ! -e "$PREFIX/lib/libdraco.a" ]; then
  unpack "draco-1.5.7.zip" "draco"
  cmake -S "$B/draco" -B "$B/draco-build" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DDRACO_TESTS=OFF -DDRACO_TRANSCODER_SUPPORTED=OFF -DBUILD_SHARED_LIBS=OFF \
    -DDRACO_BUILD_TOOLS=OFF > "$ROOT/logs/linux-dep-Draco.log" 2>&1
  cmake --build "$B/draco-build" --target draco_static -j "$JOBS" >> "$ROOT/logs/linux-dep-Draco.log" 2>&1
  mkdir -p "$PREFIX/lib" "$PREFIX/include/draco"
  cp "$B/draco-build/libdraco.a" "$PREFIX/lib/"
  cp -r "$B/draco/src/draco/"* "$PREFIX/include/draco/"
  cp "$B/draco-build/draco/draco_features.h" "$PREFIX/include/draco/" 2>/dev/null || true
  log_result "Draco" "OK" "0" "lib/libdraco.a"
fi

# Blosc
if [ ! -e "$PREFIX/lib/libblosc.a" ]; then
  unpack "blosc-1.17.0_tm.zip" "blosc"
  cmake_dep "Blosc" "$B/blosc" "lib/libblosc.a" -DBUILD_TESTS=OFF -DBUILD_BENCHMARKS=OFF -DBUILD_SHARED=OFF -DBUILD_STATIC=ON -DPREFER_EXTERNAL_ZLIB=ON \
    -DZLIB_LIBRARY="$PREFIX/lib/libz.a" -DZLIB_INCLUDE_DIR="$PREFIX/include"
fi

# GMP
if [ ! -e "$PREFIX/lib/libgmp.a" ]; then
  t0=$(date +%s)
  unpack "gmp-6.2.1.tar.bz2" "gmp"
  patch -d "$B/gmp" -p1 < "$ORCA_SRC/deps/GMP/0001-GMP_GCC15.patch" >/dev/null 2>&1 || true
  (cd "$B/gmp" && ./configure --prefix="$PREFIX" --disable-shared --enable-static --enable-cxx --with-pic --disable-assembly && make -j "$JOBS" && make install) > "$ROOT/logs/linux-dep-GMP.log" 2>&1
  log_result "GMP" "OK" "$(( $(date +%s) - t0 ))" "lib/libgmp.a"
fi

# MPFR
if [ ! -e "$PREFIX/lib/libmpfr.a" ]; then
  t0=$(date +%s)
  unpack "mpfr-4.2.2.tar.bz2" "mpfr"
  (cd "$B/mpfr" && ./configure --prefix="$PREFIX" --disable-shared --enable-static --with-pic --with-gmp="$PREFIX" && make -j "$JOBS" && make install) > "$ROOT/logs/linux-dep-MPFR.log" 2>&1
  log_result "MPFR" "OK" "$(( $(date +%s) - t0 ))" "lib/libmpfr.a"
fi

# CGAL (header-only)
if [ ! -e "$PREFIX/include/CGAL/version.h" ]; then
  unpack "CGAL-6.2.1.zip" "cgal"
  cmake_dep "CGAL" "$B/cgal" "include/CGAL/version.h" -DCGAL_HEADER_ONLY=ON
fi

# TBB
if [ ! -e "$PREFIX/lib/libtbb.a" ]; then
  unpack "oneTBB-2021.5.0.zip" "tbb"
  # oneTBB GNU.cmake erzwingt -flto in Release-Builds -> inkompatibel mit Clang-Linker
  sed -i 's/-flto//g' "$B/tbb/cmake/compilers/GNU.cmake"
  cmake_dep "TBB" "$B/tbb" "lib/libtbb.a" -DTBB_BUILD_SHARED=OFF -DTBB_TEST=OFF -DTBB_STRICT=OFF \
    -DTBB_DISABLE_HWLOC_AUTOMATIC_SEARCH=ON -DTBB_ENABLE_IPO=OFF -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF \
    -DCMAKE_CXX_FLAGS="-w -fno-lto" -DCMAKE_C_FLAGS="-w -fno-lto"
fi

# OpenSSL (libcrypto)
if [ ! -e "$PREFIX/lib/libcrypto.a" ]; then
  t0=$(date +%s)
  unpack "openssl-1.1.1w.tar.gz" "openssl"
  (cd "$B/openssl" && ./config no-shared no-asm no-tests no-ui-console -fPIC --prefix="$PREFIX" --openssldir="$PREFIX/ssl" && make -j "$JOBS" build_libs && make install_dev) > "$ROOT/logs/linux-dep-OpenSSL.log" 2>&1
  log_result "OpenSSL" "OK" "$(( $(date +%s) - t0 ))" "lib/libcrypto.a"
fi

# Assimp
if [ ! -e "$PREFIX/lib/libassimp.a" ]; then
  unpack "assimp-5.4.3.tar.gz" "assimp"
  cmake_dep "Assimp" "$B/assimp" "lib/libassimp.a" -DASSIMP_BUILD_TESTS=OFF -DASSIMP_BUILD_SAMPLES=OFF \
    -DASSIMP_BUILD_ASSIMP_TOOLS=OFF -DASSIMP_INSTALL_PDB=OFF -DASSIMP_NO_EXPORT=ON -DASSIMP_BUILD_ZLIB=OFF \
    -DASSIMP_BUILD_ALL_IMPORTERS_BY_DEFAULT=OFF -DASSIMP_BUILD_GLTF_IMPORTER=ON -DASSIMP_BUILD_OBJ_IMPORTER=ON -DASSIMP_BUILD_FBX_IMPORTER=ON \
    -DASSIMP_WARNINGS_AS_ERRORS=OFF -DZLIB_LIBRARY="$PREFIX/lib/libz.a" -DZLIB_INCLUDE_DIR="$PREFIX/include"
fi

# Boost 1.84.0
if [ ! -e "$PREFIX/lib/libboost_locale.a" ]; then
  t0=$(date +%s)
  unpack "boost-1.84.0.tar.gz" "boost"
  (cd "$B/boost" && ./bootstrap.sh --with-toolset=gcc && \
    ./b2 -j "$JOBS" --prefix="$PREFIX" \
      --with-system --with-filesystem --with-thread --with-log --with-locale \
      --with-regex --with-chrono --with-atomic --with-date_time \
      --with-iostreams --with-program_options --with-nowide \
      link=static threading=multi variant=release cxxflags="-fPIC" \
      boost.locale.icu=off -sNO_BZIP2=1 -sNO_LZMA=1 -sNO_ZSTD=1 \
      -sZLIB_INCLUDE="$PREFIX/include" -sZLIB_LIBPATH="$PREFIX/lib" install) > "$ROOT/logs/linux-dep-Boost.log" 2>&1
  log_result "Boost" "OK" "$(( $(date +%s) - t0 ))" "1.84.0 static"
fi

# OpenCV 4.6.0
if [ ! -e "$PREFIX/lib/libopencv_core.a" ]; then
  unpack "opencv-4.6.0.tar.gz" "opencv"
  patch -d "$B/opencv" -p1 < "$ORCA_SRC/deps/OpenCV/0002-clang19-macos.patch" >/dev/null 2>&1 || true
  cmake_dep "OpenCV" "$B/opencv" "lib/libopencv_core.a" \
    -DBUILD_LIST=core,imgproc,imgcodecs -DBUILD_SHARED_LIBS=OFF \
    -DBUILD_TESTS=OFF -DBUILD_PERF_TESTS=OFF -DBUILD_EXAMPLES=OFF -DBUILD_DOCS=OFF \
    -DBUILD_opencv_apps=OFF -DBUILD_opencv_java=OFF -DBUILD_opencv_python2=OFF -DBUILD_opencv_python3=OFF \
    -DWITH_OPENEXR=OFF -DWITH_TIFF=OFF -DWITH_WEBP=OFF -DWITH_OPENJPEG=OFF -DWITH_JASPER=OFF \
    -DWITH_FFMPEG=OFF -DWITH_GSTREAMER=OFF -DWITH_V4L=OFF -DWITH_GTK=OFF -DWITH_QT=OFF \
    -DWITH_IPP=OFF -DWITH_ITT=OFF -DWITH_OPENCL=OFF -DWITH_LAPACK=OFF \
    -DWITH_PNG=ON -DWITH_JPEG=ON -DWITH_ZLIB=ON -DBUILD_PNG=OFF -DBUILD_JPEG=OFF -DBUILD_ZLIB=OFF \
    -DZLIB_LIBRARY="$PREFIX/lib/libz.a" -DZLIB_INCLUDE_DIR="$PREFIX/include" \
    -DPNG_LIBRARY="$PREFIX/lib/libpng16.a" -DPNG_PNG_INCLUDE_DIR="$PREFIX/include" \
    -DJPEG_LIBRARY="$PREFIX/lib/libjpeg.a" -DJPEG_INCLUDE_DIR="$PREFIX/include"
fi

# IlmBase + OpenVDB
if [ ! -e "$PREFIX/lib/libHalf-2_5.a" ]; then
  unpack "openexr-2.5.5.zip" "openexr"
  cmake_dep "IlmBase" "$B/openexr/IlmBase" "lib/libHalf-2_5.a" -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF -DPYILMBASE_ENABLE=OFF
fi
if [ ! -e "$PREFIX/lib/libopenvdb.a" ]; then
  unpack "openvdb.zip" "openvdb"
  patch -d "$B/openvdb" -p1 < "$ORCA_SRC/deps/OpenVDB/0001-clang19.patch" >/dev/null 2>&1 || true
  cmake_dep "OpenVDB" "$B/openvdb" "lib/libopenvdb.a" \
    -DOPENVDB_BUILD_CORE=ON -DOPENVDB_CORE_SHARED=OFF -DOPENVDB_CORE_STATIC=ON \
    -DOPENVDB_BUILD_BINARIES=OFF -DOPENVDB_BUILD_PYTHON_MODULE=OFF -DOPENVDB_BUILD_UNITTESTS=OFF \
    -DOPENVDB_BUILD_DOCS=OFF -DUSE_BLOSC=ON -DUSE_ZLIB=ON -DUSE_EXR=OFF \
    -DTBB_ROOT="$PREFIX" -DBoost_ROOT="$PREFIX"
fi

# OCCT 8.0.1 (exakt die 23 Toolkits, die libslic3r fuer STEP/SVG/TextShape linkt)
if [ "${MS_ENABLE_STEP:-1}" = "1" ]; then
  if [ ! -f "$DL/OCCT-8.0.1.zip" ]; then
    echo ">>> Downloading OCCT-8.0.1.zip ..."
    curl -fsSL -L --retry 3 -o "$DL/OCCT-8.0.1.zip.tmp" "https://github.com/Open-Cascade-SAS/OCCT/archive/refs/tags/V8_0_1.zip"
    mv "$DL/OCCT-8.0.1.zip.tmp" "$DL/OCCT-8.0.1.zip"
  fi
  if [ ! -e "$PREFIX/lib/occt/libTKernel.a" ]; then
    unpack "OCCT-8.0.1.zip" "occt"
    if [ -f "$ORCA_SRC/deps/OCCT/0001-BRepMesh-seam-pcurve-at-edge-parameter.patch" ]; then
      patch -d "$B/occt" -p1 --batch --forward < "$ORCA_SRC/deps/OCCT/0001-BRepMesh-seam-pcurve-at-edge-parameter.patch"
    fi
    OCCT_TOOLKITS="TKDESTEP;TKDE;TKXCAF;TKXSBase;TKVCAF;TKCAF;TKLCAF;TKCDF;TKV3d;TKService;TKMesh;TKBO;TKPrim;TKHLR;TKShHealing;TKTopAlgo;TKGeomAlgo;TKBRep;TKGeomBase;TKG3d;TKG2d;TKMath;TKernel"
    old_jobs="$JOBS"; JOBS="${OCCT_JOBS:-4}"
    cmake_dep "OCCT" "$B/occt" "lib/occt/libTKernel.a" \
      -DCMAKE_C_COMPILER=clang \
      -DCMAKE_CXX_COMPILER=clang++ \
      -DCMAKE_CXX_STANDARD=17 \
      -DBUILD_LIBRARY_TYPE=Static \
      -DINSTALL_DIR_LAYOUT=Unix \
      -DINSTALL_DIR_BIN=bin/occt \
      -DINSTALL_DIR_LIB=lib/occt \
      -DINSTALL_DIR_INCLUDE=include/occt \
      -DINSTALL_DIR_CMAKE=lib/cmake/occt \
      -DBUILD_DOC_Overview=OFF \
      -DBUILD_MODULE_Draw=OFF \
      -DBUILD_MODULE_ApplicationFramework=OFF \
      -DBUILD_MODULE_FoundationClasses=OFF \
      -DBUILD_MODULE_ModelingAlgorithms=OFF \
      -DBUILD_MODULE_ModelingData=OFF \
      -DBUILD_MODULE_Visualization=OFF \
      -DBUILD_MODULE_DataExchange=OFF \
      -DBUILD_ADDITIONAL_TOOLKITS="$OCCT_TOOLKITS" \
      -DUSE_FREETYPE=ON \
      -D3RDPARTY_FREETYPE_DIR="$PREFIX" \
      -D3RDPARTY_FREETYPE_INCLUDE_DIR_ft2build="$PREFIX/include/freetype2" \
      -D3RDPARTY_FREETYPE_INCLUDE_DIR_freetype2="$PREFIX/include/freetype2" \
      -D3RDPARTY_FREETYPE_LIBRARY="$PREFIX/lib/libfreetype.a" \
      -D3RDPARTY_FREETYPE_LIBRARY_DIR="$PREFIX/lib" \
      -DUSE_TCL=OFF -DUSE_TK=OFF -DUSE_XLIB=OFF -DUSE_OPENGL=OFF -DUSE_GLES2=OFF \
      -DUSE_TBB=OFF -DUSE_RAPIDJSON=OFF -DUSE_DRACO=OFF -DUSE_FFMPEG=OFF -DUSE_FREEIMAGE=OFF \
      -DUSE_OPENVR=OFF -DUSE_VTK=OFF -DBUILD_ENABLE_FPE_SIGNAL_HANDLER=OFF
    JOBS="$old_jobs"
  else
    log_result "OCCT" "SKIP" "0" "lib/occt/libTKernel.a"
  fi
else
  log_result "OCCT" "SKIP" "0" "uebersprungen (MS_ENABLE_STEP!=1)"
fi

echo "=== LINUX DEPS REPORT ==="
cat "$REPORT"
