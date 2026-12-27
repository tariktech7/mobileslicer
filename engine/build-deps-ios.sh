#!/usr/bin/env bash
# Baut die benoetigten statischen Abhaengigkeiten fuer arm64-apple-ios17.0
# Aufruf: bash engine/build-deps-ios.sh [wave1|wave2|wave3|wave4|all]
set -euo pipefail

WAVE="${1:-all}"
ROOT="${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}"
ORCA_SRC="$ROOT/src/orcaslicer-src"
DL="$ROOT/dl-cache"
B="$ROOT/build-deps-ios"
PREFIX="$ROOT/deps-ios"
NINJA="$ROOT/bin/ninja"
TOOLCHAIN="$ROOT/stage/ios-arm64.cmake"
REPORT="$ROOT/deps-ios-report.txt"

SWIFT_BIN="${MS_SWIFT_TOOLCHAIN:-$HOME/.local/share/swiftly/toolchains/6.4.0/usr/bin}"
SDK_BUNDLE="${MS_DARWIN_SDK_BUNDLE:-$HOME/.swiftpm/swift-sdks/darwin.artifactbundle}"
IOS_SYSROOT="$SDK_BUNDLE/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk"
IOS_MIN="17.0"
IOS_TRIPLE="arm64-apple-ios${IOS_MIN}"
CC_IOS="$SWIFT_BIN/clang"
CXX_IOS="$SWIFT_BIN/clang++"
AR_IOS="$SWIFT_BIN/llvm-ar"
RANLIB_IOS="$SWIFT_BIN/llvm-ranlib"
LD_IOS="$SDK_BUNDLE/toolset/bin/ld64.lld"
JOBS="${JOBS:-4}"

export PATH="$ROOT/bin:$SWIFT_BIN:$PATH"
mkdir -p "$DL" "$B" "$PREFIX" "$ROOT/logs"
touch "$REPORT"

log_result() {
  local name="$1" status="$2" secs="$3" note="${4:-}"
  printf "%-14s | %-6s | %4ss | %s\n" "$name" "$status" "$secs" "$note" | tee -a "$REPORT"
}

fetch() {
  local url="$1" file="$2"
  if [ ! -f "$DL/$file" ]; then
    echo ">>> Downloading $file ..."
    curl -fsSL -L --retry 3 -o "$DL/$file.tmp" "$url"
    mv "$DL/$file.tmp" "$DL/$file"
  fi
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
    log_result "$name" "SKIP" "0" "bereits installiert ($marker)"
    return 0
  fi
  local t0; t0=$(date +%s)
  local bdir="$B/${name}-build"
  rm -rf "$bdir"
  if {
    cmake -S "$src" -B "$bdir" -G Ninja \
      -DCMAKE_MAKE_PROGRAM="$NINJA" \
      -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" \
      -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX="$PREFIX" \
      -DCMAKE_PREFIX_PATH="$PREFIX" \
      -DCMAKE_FIND_ROOT_PATH="$PREFIX;$IOS_SYSROOT" \
      -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
      -DBUILD_SHARED_LIBS=OFF \
      -DBUILD_TESTING=OFF \
      "$@" &&
    cmake --build "$bdir" -j "$JOBS" &&
    cmake --install "$bdir"
  } > "$ROOT/logs/dep-${name}.log" 2>&1; then
    local dt=$(( $(date +%s) - t0 ))
    log_result "$name" "OK" "$dt" "$marker"
  else
    local dt=$(( $(date +%s) - t0 ))
    log_result "$name" "FAIL" "$dt" "siehe logs/dep-${name}.log"
    return 1
  fi
}

run_wave1() {
  echo "=== WAVE 1: Header-only + schnelle statische Basis-Libs ==="

  # ZLIB 1.2.13 (Patch: klassischer fdopen-Makro-Konflikt in zutil.h mit Apple-SDK _stdio.h)
  fetch "https://github.com/madler/zlib/archive/refs/tags/v1.2.13.zip" "zlib-1.2.13.zip"
  if [ ! -e "$PREFIX/lib/libz.a" ]; then
    unpack "zlib-1.2.13.zip" "zlib"
    sed -i 's|#        define fdopen(fd,mode) NULL.*|/* patched for modern Apple SDK */|' "$B/zlib/zutil.h"
    sed -i 's|#    define fdopen(fd,mode) NULL.*|/* patched for modern Apple SDK */|' "$B/zlib/zutil.h"
    sed -i 's|#define fdopen(fd,mode) NULL.*|/* patched for modern Apple SDK */|' "$B/zlib/zutil.h"
    local t0; t0=$(date +%s)
    if {
      cmake -S "$B/zlib" -B "$B/zlib-static-build" -G Ninja \
        -DCMAKE_MAKE_PROGRAM="$NINJA" -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DBUILD_SHARED_LIBS=OFF \
        -DCMAKE_C_FLAGS="-Wno-deprecated-non-prototype -DHAVE_UNISTD_H" &&
      cmake --build "$B/zlib-static-build" --target zlibstatic -j "$JOBS" &&
      mkdir -p "$PREFIX/lib" "$PREFIX/include" &&
      cp "$B/zlib-static-build/libz.a" "$PREFIX/lib/libz.a" &&
      cp "$B/zlib/zlib.h" "$B/zlib-static-build/zconf.h" "$PREFIX/include/"
    } > "$ROOT/logs/dep-ZLIB.log" 2>&1; then
      log_result "ZLIB" "OK" "$(( $(date +%s) - t0 ))" "lib/libz.a (zutil.h patched)"
    else
      log_result "ZLIB" "FAIL" "$(( $(date +%s) - t0 ))" "siehe logs/dep-ZLIB.log"
    fi
  else
    log_result "ZLIB" "SKIP" "0" "lib/libz.a"
  fi

  # EXPAT (bundled in Orca deps/EXPAT/expat)
  if [ -d "$ORCA_SRC/deps/EXPAT/expat" ]; then
    cmake_dep "EXPAT" "$ORCA_SRC/deps/EXPAT/expat" "lib/libexpat.a" \
      -DEXPAT_BUILD_TOOLS=OFF -DEXPAT_BUILD_EXAMPLES=OFF -DEXPAT_BUILD_TESTS=OFF -DEXPAT_SHARED_LIBS=OFF || true
  fi

  # Eigen3 5.0.1 (header-only)
  fetch "https://gitlab.com/libeigen/eigen/-/archive/5.0.1/eigen-5.0.1.zip" "eigen-5.0.1.zip"
  if [ ! -e "$PREFIX/include/eigen3/Eigen/Core" ]; then
    unpack "eigen-5.0.1.zip" "eigen"
    cmake_dep "Eigen3" "$B/eigen" "include/eigen3/Eigen/Core" \
      -DEIGEN_BUILD_TESTING=OFF -DEIGEN_BUILD_DOC=OFF -DEIGEN_BUILD_BLAS=OFF -DEIGEN_BUILD_LAPACK=OFF || true
  else
    log_result "Eigen3" "SKIP" "0" "header-only"
  fi

  # cereal 1.3.0 (header-only)
  fetch "https://github.com/USCiLab/cereal/archive/refs/tags/v1.3.0.zip" "cereal-1.3.0.zip"
  if [ ! -e "$PREFIX/include/cereal/cereal.hpp" ]; then
    unpack "cereal-1.3.0.zip" "cereal"
    cmake_dep "cereal" "$B/cereal" "include/cereal/cereal.hpp" \
      -DJUST_INSTALL_CEREAL=ON -DSKIP_PORTABILITY_TEST=ON -DWITH_WERROR=OFF || true
  else
    log_result "cereal" "SKIP" "0" "header-only"
  fi

  # NanoSVG (header-only)
  fetch "https://github.com/SoftFever/nanosvg/archive/863f6aa97ef62028126fa2c19bd4350394c2e15e.zip" "nanosvg.zip"
  if [ ! -e "$PREFIX/include/nanosvg.h" ]; then
    local t0; t0=$(date +%s)
    unpack "nanosvg.zip" "nanosvg"
    mkdir -p "$PREFIX/include"
    cp "$B/nanosvg/src/"*.h "$PREFIX/include/"
    log_result "NanoSVG" "OK" "$(( $(date +%s) - t0 ))" "header-only"
  else
    log_result "NanoSVG" "SKIP" "0" "header-only"
  fi

  # libnoise 1.0
  fetch "https://github.com/SoftFever/Orca-deps-libnoise/archive/refs/tags/1.0.zip" "libnoise-1.0.zip"
  if [ ! -e "$PREFIX/lib/liblibnoise_static.a" ] && [ ! -e "$PREFIX/lib/libnoise.a" ]; then
    unpack "libnoise-1.0.zip" "libnoise"
    cmake_dep "libnoise" "$B/libnoise" "lib/liblibnoise_static.a" -DNOISE_BUILD_UTILS=OFF || true
  else
    log_result "libnoise" "SKIP" "0" "lib/liblibnoise_static.a"
  fi

  # NLopt 2.5.0
  fetch "https://github.com/stevengj/nlopt/archive/v2.5.0.tar.gz" "nlopt-2.5.0.tar.gz"
  if [ ! -e "$PREFIX/lib/libnlopt.a" ]; then
    unpack "nlopt-2.5.0.tar.gz" "nlopt"
    cmake_dep "NLopt" "$B/nlopt" "lib/libnlopt.a" \
      -DNLOPT_PYTHON=OFF -DNLOPT_OCTAVE=OFF -DNLOPT_MATLAB=OFF -DNLOPT_GUILE=OFF -DNLOPT_SWIG=OFF -DNLOPT_TESTS=OFF || true
  else
    log_result "NLopt" "SKIP" "0" "lib/libnlopt.a"
  fi

  # Qhull 8.0.2
  fetch "https://github.com/qhull/qhull/archive/v8.0.2.zip" "qhull-8.0.2.zip"
  if [ ! -e "$PREFIX/lib/libqhullstatic_r.a" ]; then
    unpack "qhull-8.0.2.zip" "qhull"
    cmake_dep "Qhull" "$B/qhull" "lib/libqhullstatic_r.a" \
      -DBUILD_STATIC_LIBS=ON -DBUILD_SHARED_LIBS=OFF || true
  else
    log_result "Qhull" "SKIP" "0" "lib/libqhullstatic_r.a"
  fi

  # PNG 1.6.35 (Patch: <fp.h> existiert in modernem iOS SDK nicht mehr -> <math.h>)
  fetch "https://github.com/glennrp/libpng/archive/refs/tags/v1.6.35.zip" "libpng-1.6.35.zip"
  if [ ! -e "$PREFIX/lib/libpng16.a" ] && [ ! -e "$PREFIX/lib/libpng.a" ]; then
    unpack "libpng-1.6.35.zip" "libpng"
    sed -i 's|#.*include <fp\.h>|#include <math.h>|g' "$B/libpng/pngpriv.h"
    cmake_dep "PNG" "$B/libpng" "lib/libpng16.a" \
      -DPNG_SHARED=OFF -DPNG_STATIC=ON -DPNG_TESTS=OFF -DPNG_ARM_NEON=off \
      -DZLIB_ROOT="$PREFIX" -DZLIB_LIBRARY="$PREFIX/lib/libz.a" -DZLIB_INCLUDE_DIR="$PREFIX/include" || true
  else
    log_result "PNG" "SKIP" "0" "libpng"
  fi

  # libjpeg-turbo 3.2.0 (ohne SIMD/nasm)
  fetch "https://github.com/libjpeg-turbo/libjpeg-turbo/archive/refs/tags/3.2.0.zip" "libjpeg-turbo-3.2.0.zip"
  if [ ! -e "$PREFIX/lib/libjpeg.a" ]; then
    unpack "libjpeg-turbo-3.2.0.zip" "libjpeg-turbo"
    cmake_dep "JPEG" "$B/libjpeg-turbo" "lib/libjpeg.a" \
      -DENABLE_SHARED=OFF -DENABLE_STATIC=ON -DWITH_SIMD=OFF -DWITH_TOOLS=OFF -DWITH_TURBOJPEG=OFF || true
  else
    log_result "JPEG" "SKIP" "0" "lib/libjpeg.a"
  fi

  # FreeType 2.12.1
  fetch "https://github.com/SoftFever/orca_deps/releases/download/freetype-2.12.1.tar.gz/freetype-2.12.1.tar.gz" "freetype-2.12.1.tar.gz"
  if [ ! -e "$PREFIX/lib/libfreetype.a" ]; then
    unpack "freetype-2.12.1.tar.gz" "freetype"
    cmake_dep "FreeType" "$B/freetype" "lib/libfreetype.a" \
      -DFT_DISABLE_HARFBUZZ=ON -DFT_DISABLE_BZIP2=ON -DFT_DISABLE_BROTLI=ON \
      -DFT_DISABLE_PNG=ON -DFT_REQUIRE_ZLIB=TRUE \
      -DZLIB_LIBRARY="$PREFIX/lib/libz.a" -DZLIB_INCLUDE_DIR="$PREFIX/include" || true
  else
    log_result "FreeType" "SKIP" "0" "lib/libfreetype.a"
  fi

  # Draco 1.5.7 (nur Bibliothek draco; CLI-Tools scheitern an ld64.lld --start-group)
  fetch "https://github.com/google/draco/archive/refs/tags/1.5.7.zip" "draco-1.5.7.zip"
  if [ ! -e "$PREFIX/lib/libdraco.a" ]; then
    if [ -e "$B/Draco-build/libdraco.a" ]; then
      local t0; t0=$(date +%s)
      cmake --install "$B/Draco-build" > "$ROOT/logs/dep-Draco-install.log" 2>&1 || true
      mkdir -p "$PREFIX/lib" "$PREFIX/include/draco"
      cp "$B/Draco-build/libdraco.a" "$PREFIX/lib/libdraco.a"
      cp -r "$B/draco/src/draco/"* "$PREFIX/include/draco/"
      cp "$B/Draco-build/draco/draco_features.h" "$PREFIX/include/draco/" 2>/dev/null || true
      log_result "Draco" "OK" "$(( $(date +%s) - t0 ))" "lib/libdraco.a (ohne CLI-Tools)"
    else
      unpack "draco-1.5.7.zip" "draco"
      local t0; t0=$(date +%s)
      if {
        cmake -S "$B/draco" -B "$B/draco-build" -G Ninja \
          -DCMAKE_MAKE_PROGRAM="$NINJA" -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" \
          -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$PREFIX" \
          -DDRACO_TESTS=OFF -DDRACO_TRANSCODER_SUPPORTED=OFF -DBUILD_SHARED_LIBS=OFF \
          -DDRACO_BUILD_TOOLS=OFF &&
        cmake --build "$B/draco-build" --target draco_static -j "$JOBS" &&
        mkdir -p "$PREFIX/lib" "$PREFIX/include/draco" &&
        cp "$B/draco-build/libdraco.a" "$PREFIX/lib/libdraco.a" &&
        cp -r "$B/draco/src/draco/"* "$PREFIX/include/draco/" &&
        (cp "$B/draco-build/draco/draco_features.h" "$PREFIX/include/draco/" 2>/dev/null || true)
      } > "$ROOT/logs/dep-Draco.log" 2>&1; then
        log_result "Draco" "OK" "$(( $(date +%s) - t0 ))" "lib/libdraco.a (ohne CLI-Tools)"
      else
        log_result "Draco" "FAIL" "$(( $(date +%s) - t0 ))" "siehe logs/dep-Draco.log"
      fi
    fi
  else
    log_result "Draco" "SKIP" "0" "lib/libdraco.a"
  fi

  # Blosc v1.17.0_tm
  fetch "https://github.com/tamasmeszaros/c-blosc/archive/refs/heads/v1.17.0_tm.zip" "blosc-1.17.0_tm.zip"
  if [ ! -e "$PREFIX/lib/libblosc.a" ]; then
    unpack "blosc-1.17.0_tm.zip" "blosc"
    cmake_dep "Blosc" "$B/blosc" "lib/libblosc.a" \
      -DBUILD_TESTS=OFF -DBUILD_BENCHMARKS=OFF -DBUILD_SHARED=OFF -DBUILD_STATIC=ON -DPREFER_EXTERNAL_ZLIB=ON \
      -DZLIB_LIBRARY="$PREFIX/lib/libz.a" -DZLIB_INCLUDE_DIR="$PREFIX/include" || true
  else
    log_result "Blosc" "SKIP" "0" "lib/libblosc.a"
  fi
}

run_wave2() {
  echo "=== WAVE 2: GMP, MPFR, CGAL, TBB, OpenEXR, OpenSSL, Assimp ==="

  # GMP 6.2.1 (autotools cross-compile, ohne assembly fuer portables arm64-iOS)
  fetch "https://github.com/SoftFever/OrcaSlicer_deps/releases/download/gmp-6.2.1/gmp-6.2.1.tar.bz2" "gmp-6.2.1.tar.bz2"
  if [ ! -e "$PREFIX/lib/libgmp.a" ]; then
    local t0; t0=$(date +%s)
    unpack "gmp-6.2.1.tar.bz2" "gmp"
    if [ -f "$ORCA_SRC/deps/GMP/0001-GMP_GCC15.patch" ]; then
      patch -d "$B/gmp" -p1 < "$ORCA_SRC/deps/GMP/0001-GMP_GCC15.patch" >/dev/null 2>&1 || true
    fi
    local cflags="-arch arm64 -target $IOS_TRIPLE -isysroot $IOS_SYSROOT -mios-version-min=$IOS_MIN -O2 -fPIC"
    local ldflags="-arch arm64 -target $IOS_TRIPLE -isysroot $IOS_SYSROOT -mios-version-min=$IOS_MIN --ld-path=$LD_IOS -Wl,-platform_version,ios,$IOS_MIN,27.3"
    if (
      cd "$B/gmp" &&
      env CC="$CC_IOS" CXX="$CXX_IOS" AR="$AR_IOS" RANLIB="$RANLIB_IOS" CC_FOR_BUILD="/usr/bin/clang" \
        CFLAGS="$cflags --ld-path=$LD_IOS -Wl,-platform_version,ios,$IOS_MIN,27.3" \
        CXXFLAGS="$cflags -stdlib=libc++ --ld-path=$LD_IOS -Wl,-platform_version,ios,$IOS_MIN,27.3" \
        LDFLAGS="$ldflags" \
        ./configure --host=aarch64-apple-darwin --build=x86_64-pc-linux-gnu \
        --prefix="$PREFIX" --disable-shared --enable-static --enable-cxx --disable-assembly &&
      make -j "$JOBS" &&
      make install
    ) > "$ROOT/logs/dep-GMP.log" 2>&1; then
      log_result "GMP" "OK" "$(( $(date +%s) - t0 ))" "lib/libgmp.a + libgmpxx.a"
    else
      log_result "GMP" "FAIL" "$(( $(date +%s) - t0 ))" "siehe logs/dep-GMP.log"
    fi
  else
    log_result "GMP" "SKIP" "0" "lib/libgmp.a"
  fi

  # MPFR 4.2.2
  fetch "https://ftp.gnu.org/gnu/mpfr/mpfr-4.2.2.tar.bz2" "mpfr-4.2.2.tar.bz2"
  if [ ! -e "$PREFIX/lib/libmpfr.a" ] && [ -e "$PREFIX/lib/libgmp.a" ]; then
    local t0; t0=$(date +%s)
    unpack "mpfr-4.2.2.tar.bz2" "mpfr"
    local cflags="-arch arm64 -target $IOS_TRIPLE -isysroot $IOS_SYSROOT -mios-version-min=$IOS_MIN -O2 -fPIC"
    local ldflags="-arch arm64 -target $IOS_TRIPLE -isysroot $IOS_SYSROOT -mios-version-min=$IOS_MIN --ld-path=$LD_IOS -Wl,-platform_version,ios,$IOS_MIN,27.3"
    if (
      cd "$B/mpfr" &&
      env CC="$CC_IOS" CXX="$CXX_IOS" AR="$AR_IOS" RANLIB="$RANLIB_IOS" \
        CFLAGS="$cflags --ld-path=$LD_IOS -Wl,-platform_version,ios,$IOS_MIN,27.3" LDFLAGS="$ldflags" \
        ./configure --host=aarch64-apple-darwin --build=x86_64-pc-linux-gnu \
        --prefix="$PREFIX" --disable-shared --enable-static --with-gmp="$PREFIX" &&
      make -j "$JOBS" &&
      make install
    ) > "$ROOT/logs/dep-MPFR.log" 2>&1; then
      log_result "MPFR" "OK" "$(( $(date +%s) - t0 ))" "lib/libmpfr.a"
    else
      log_result "MPFR" "FAIL" "$(( $(date +%s) - t0 ))" "siehe logs/dep-MPFR.log"
    fi
  elif [ -e "$PREFIX/lib/libmpfr.a" ]; then
    log_result "MPFR" "SKIP" "0" "lib/libmpfr.a"
  fi

  # CGAL 6.2.1 (header-only)
  fetch "https://github.com/CGAL/cgal/releases/download/v6.2.1/CGAL-6.2.1.zip" "CGAL-6.2.1.zip"
  if [ ! -e "$PREFIX/include/CGAL/version.h" ]; then
    local t0; t0=$(date +%s)
    unpack "CGAL-6.2.1.zip" "cgal"
    mkdir -p "$PREFIX/include" "$PREFIX/lib/cmake/CGAL"
    cp -r "$B/cgal/include/CGAL" "$PREFIX/include/"
    cmake -S "$B/cgal" -B "$B/cgal-build" -G Ninja \
      -DCMAKE_MAKE_PROGRAM="$NINJA" -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" \
      -DCMAKE_INSTALL_PREFIX="$PREFIX" -DCMAKE_PREFIX_PATH="$PREFIX" \
      -DCGAL_HEADER_ONLY=ON > "$ROOT/logs/dep-CGAL.log" 2>&1 &&
      cmake --install "$B/cgal-build" >> "$ROOT/logs/dep-CGAL.log" 2>&1 || true
    log_result "CGAL" "OK" "$(( $(date +%s) - t0 ))" "header-only 6.2.1"
  else
    log_result "CGAL" "SKIP" "0" "header-only 6.2.1"
  fi

  # oneTBB v2021.5.0 (static)
  fetch "https://github.com/oneapi-src/oneTBB/archive/refs/tags/v2021.5.0.zip" "oneTBB-2021.5.0.zip"
  if [ ! -e "$PREFIX/lib/libtbb.a" ]; then
    unpack "oneTBB-2021.5.0.zip" "tbb"
    # Warnungen nicht als Fehler unter Clang 21
    cmake_dep "TBB" "$B/tbb" "lib/libtbb.a" \
      -DTBB_BUILD_SHARED=OFF -DTBB_TEST=OFF -DTBB_STRICT=OFF \
      -DTBB_DISABLE_HWLOC_AUTOMATIC_SEARCH=ON \
      -DTBB_ENABLE_IPO=OFF -DCMAKE_INTERPROCEDURAL_OPTIMIZATION=OFF \
      -DCMAKE_CXX_FLAGS="-Wno-everything" -DCMAKE_C_FLAGS="-Wno-everything" || true
  else
    log_result "TBB" "SKIP" "0" "lib/libtbb.a"
  fi

  # OpenSSL 1.1.1w (nur libcrypto fuer libslic3r; ohne no-apps Flag aus OpenSSL 3)
  fetch "https://github.com/openssl/openssl/archive/OpenSSL_1_1_1w.tar.gz" "openssl-1.1.1w.tar.gz"
  if [ ! -e "$PREFIX/lib/libcrypto.a" ]; then
    local t0; t0=$(date +%s)
    unpack "openssl-1.1.1w.tar.gz" "openssl"
    if (
      cd "$B/openssl" &&
      env CC="$CC_IOS -arch arm64 -target $IOS_TRIPLE -isysroot $IOS_SYSROOT -mios-version-min=$IOS_MIN --ld-path=$LD_IOS" \
        AR="$AR_IOS" RANLIB="$RANLIB_IOS" \
        perl Configure ios64-xcrun no-shared no-asm no-tests no-ui-console \
        --prefix="$PREFIX" --openssldir="$PREFIX/ssl" &&
      sed -i 's|-isysroot \$(CROSS_TOP)/SDKs/\$(CROSS_SDK)||g; s|-mios-version-min=[0-9.]*||g; s|-arch arm64||g; s|-fno-common|-fno-common -arch arm64 -mios-version-min=17.0|g' Makefile &&
      sed -i 's|AR=ar|AR='"$AR_IOS"'|g; s|RANLIB=/usr/bin/ranlib|RANLIB='"$RANLIB_IOS"'|g' Makefile &&
      make -j "$JOBS" build_libs &&
      make install_dev
    ) > "$ROOT/logs/dep-OpenSSL.log" 2>&1; then
      log_result "OpenSSL" "OK" "$(( $(date +%s) - t0 ))" "lib/libcrypto.a"
    else
      log_result "OpenSSL" "FAIL" "$(( $(date +%s) - t0 ))" "siehe logs/dep-OpenSSL.log"
    fi
  else
    log_result "OpenSSL" "SKIP" "0" "lib/libcrypto.a"
  fi

  # Assimp v5.4.3 (nur glTF, OBJ, FBX)
  fetch "https://github.com/assimp/assimp/archive/refs/tags/v5.4.3.tar.gz" "assimp-5.4.3.tar.gz"
  if [ ! -e "$PREFIX/lib/libassimp.a" ]; then
    unpack "assimp-5.4.3.tar.gz" "assimp"
    cmake_dep "Assimp" "$B/assimp" "lib/libassimp.a" \
      -DASSIMP_BUILD_TESTS=OFF -DASSIMP_BUILD_SAMPLES=OFF -DASSIMP_BUILD_ASSIMP_TOOLS=OFF \
      -DASSIMP_INSTALL_PDB=OFF -DASSIMP_NO_EXPORT=ON -DASSIMP_BUILD_ZLIB=OFF \
      -DASSIMP_BUILD_ALL_IMPORTERS_BY_DEFAULT=OFF \
      -DASSIMP_BUILD_GLTF_IMPORTER=ON -DASSIMP_BUILD_OBJ_IMPORTER=ON -DASSIMP_BUILD_FBX_IMPORTER=ON \
      -DASSIMP_WARNINGS_AS_ERRORS=OFF -DZLIB_LIBRARY="$PREFIX/lib/libz.a" -DZLIB_INCLUDE_DIR="$PREFIX/include" || true
  else
    log_result "Assimp" "SKIP" "0" "lib/libassimp.a"
  fi
}

run_wave3() {
  echo "=== WAVE 3: Boost 1.84.0, OpenCV 4.6.0 (core/imgproc/imgcodecs) ==="

  # Boost 1.84.0 (via CMake Fetch/Superbuild oder b2)
  fetch "https://github.com/boostorg/boost/releases/download/boost-1.84.0/boost-1.84.0.tar.gz" "boost-1.84.0.tar.gz"
  if [ ! -e "$PREFIX/lib/libboost_filesystem.a" ]; then
    local t0; t0=$(date +%s)
    unpack "boost-1.84.0.tar.gz" "boost"
    # boost-1.84.0 hat noch kein fertiges CMake-Top-Level, also b2 mit eigenem clang-darwin Toolset
    if (
      cd "$B/boost" &&
      if [ ! -x ./b2 ]; then ./bootstrap.sh --with-toolset=clang; fi &&
      cat > user-config.jam <<JAM
using clang : ios : $CXX_IOS :
  <archiver>$AR_IOS
  <ranlib>$RANLIB_IOS
  <compileflags>"-arch arm64 -target $IOS_TRIPLE -isysroot $IOS_SYSROOT -mios-version-min=$IOS_MIN -stdlib=libc++ -fPIC -DBOOST_ASIO_DISABLE_STD_ALIGNED_ALLOC -D_LIBCPP_ENABLE_CXX17_REMOVED_UNARY_BINARY_FUNCTION"
  <linkflags>"-arch arm64 -target $IOS_TRIPLE -isysroot $IOS_SYSROOT -mios-version-min=$IOS_MIN --ld-path=$LD_IOS -Wl,-platform_version,ios,$IOS_MIN,27.3 -liconv"
;
JAM
      ./b2 -j "$JOBS" \
        --user-config="$B/boost/user-config.jam" \
        --prefix="$PREFIX" \
        --with-system --with-filesystem --with-thread --with-log --with-locale \
        --with-regex --with-chrono --with-atomic --with-date_time \
        --with-iostreams --with-program_options --with-nowide \
        toolset=clang-ios target-os=iphone architecture=arm address-model=64 \
        link=static threading=multi variant=release boost.locale.icu=off boost.locale.iconv=on boost.locale.std=on boost.locale.posix=on \
        -sNO_ZLIB=0 -sZLIB_INCLUDE="$PREFIX/include" -sZLIB_LIBPATH="$PREFIX/lib" \
        -sNO_BZIP2=1 -sNO_LZMA=1 -sNO_ZSTD=1 \
        install
    ) > "$ROOT/logs/dep-Boost.log" 2>&1; then
      log_result "Boost" "OK" "$(( $(date +%s) - t0 ))" "1.84.0 static (12 libs)"
    else
      log_result "Boost" "FAIL" "$(( $(date +%s) - t0 ))" "siehe logs/dep-Boost.log"
    fi
  else
    log_result "Boost" "SKIP" "0" "1.84.0 static"
  fi

  # OpenCV 4.6.0 (core + imgproc + imgcodecs, minimal!)
  fetch "https://github.com/opencv/opencv/archive/refs/tags/4.6.0.tar.gz" "opencv-4.6.0.tar.gz"
  if [ ! -e "$PREFIX/lib/libopencv_world.a" ] && [ ! -e "$PREFIX/lib/libopencv_core.a" ]; then
    unpack "opencv-4.6.0.tar.gz" "opencv"
    if [ -f "$ORCA_SRC/deps/OpenCV/0002-clang19-macos.patch" ]; then
      patch -d "$B/opencv" -p1 < "$ORCA_SRC/deps/OpenCV/0002-clang19-macos.patch" >/dev/null 2>&1 || true
    fi
    # ld64.lld meldet 'not yet implemented' auf -ios_version_min -> OpenCV-Regex wertet Warnung faelschlich als Fail
    sed -i "s/message(FATAL_ERROR \"Compiler doesn't support baseline optimization flags:/message(STATUS \"Ignoring lld warning for baseline flags:/" "$B/opencv/cmake/OpenCVCompilerOptimizations.cmake"
    sed -i "s/FAIL_REGEX \"not yet implemented\"//g; s/\"warning: Option.*\"//g" "$B/opencv/cmake/OpenCVCompilerOptions.cmake" "$B/opencv/cmake/OpenCVCompilerOptimizations.cmake" 2>/dev/null || true
    sed -i "s/FAIL_REGEX \"not supported\"/FAIL_REGEX \"___never_match___\"/g" "$B/opencv/cmake/OpenCVCompilerOptimizations.cmake" "$B/opencv/cmake/OpenCVUtils.cmake" 2>/dev/null || true
    cmake_dep "OpenCV" "$B/opencv" "lib/libopencv_core.a" \
      -DBUILD_LIST=core,imgproc,imgcodecs \
      -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTS=OFF -DBUILD_PERF_TESTS=OFF -DBUILD_EXAMPLES=OFF -DBUILD_DOCS=OFF \
      -DBUILD_opencv_apps=OFF -DBUILD_opencv_java=OFF -DBUILD_opencv_python2=OFF -DBUILD_opencv_python3=OFF \
      -DWITH_OPENEXR=OFF -DWITH_TIFF=OFF -DWITH_WEBP=OFF -DWITH_OPENJPEG=OFF -DWITH_JASPER=OFF \
      -DWITH_FFMPEG=OFF -DWITH_GSTREAMER=OFF -DWITH_V4L=OFF -DWITH_GTK=OFF -DWITH_QT=OFF \
      -DWITH_IPP=OFF -DWITH_ITT=OFF -DWITH_CAROTENE=OFF -DWITH_OPENCL=OFF -DWITH_LAPACK=OFF \
      -DWITH_PNG=ON -DWITH_JPEG=ON -DWITH_ZLIB=ON \
      -DBUILD_PNG=OFF -DBUILD_JPEG=OFF -DBUILD_ZLIB=OFF \
      -DZLIB_LIBRARY="$PREFIX/lib/libz.a" -DZLIB_INCLUDE_DIR="$PREFIX/include" \
      -DPNG_LIBRARY="$PREFIX/lib/libpng16.a" -DPNG_PNG_INCLUDE_DIR="$PREFIX/include" \
      -DJPEG_LIBRARY="$PREFIX/lib/libjpeg.a" -DJPEG_INCLUDE_DIR="$PREFIX/include" \
      -DENABLE_NEON=OFF -DCPU_BASELINE="" -DCPU_DISPATCH="" || true
  else
    log_result "OpenCV" "SKIP" "0" "libopencv_core.a"
  fi
}

run_wave4() {
  echo "=== WAVE 4: OpenVDB (optional), OCCT 8.0.1 (STEP, zuletzt) ==="
  # OpenVDB wird nur gebaut, wenn TBB + Boost + Blosc da sind
  if [ -e "$PREFIX/lib/libtbb.a" ] && [ -e "$PREFIX/lib/libboost_iostreams.a" ] && [ -e "$PREFIX/lib/libblosc.a" ]; then
    fetch "https://github.com/AcademySoftwareFoundation/openexr/archive/refs/tags/v2.5.5.zip" "openexr-2.5.5.zip"
    if [ ! -e "$PREFIX/lib/libHalf-2_5.a" ]; then
      unpack "openexr-2.5.5.zip" "openexr"
      cmake_dep "IlmBase" "$B/openexr/IlmBase" "lib/libHalf-2_5.a" \
        -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTING=OFF -DPYILMBASE_ENABLE=OFF || true
    fi
    fetch "https://github.com/tamasmeszaros/openvdb/archive/a68fd58d0e2b85f01adeb8b13d7555183ab10aa5.zip" "openvdb.zip"
    if [ ! -e "$PREFIX/lib/libopenvdb.a" ] && [ -e "$PREFIX/lib/libHalf-2_5.a" ]; then
      unpack "openvdb.zip" "openvdb"
      if [ -f "$ORCA_SRC/deps/OpenVDB/0001-clang19.patch" ]; then
        patch -d "$B/openvdb" -p1 < "$ORCA_SRC/deps/OpenVDB/0001-clang19.patch" >/dev/null 2>&1 || true
      fi
      local old_jobs="$JOBS"; JOBS=3
      cmake_dep "OpenVDB" "$B/openvdb" "lib/libopenvdb.a" \
        -DOPENVDB_BUILD_CORE=ON -DOPENVDB_CORE_SHARED=OFF -DOPENVDB_CORE_STATIC=ON \
        -DOPENVDB_BUILD_BINARIES=OFF -DOPENVDB_BUILD_PYTHON_MODULE=OFF -DOPENVDB_BUILD_UNITTESTS=OFF \
        -DOPENVDB_BUILD_DOCS=OFF -DUSE_BLOSC=ON -DUSE_ZLIB=ON -DUSE_EXR=OFF \
        -DTBB_ROOT="$PREFIX" -DBoost_ROOT="$PREFIX" || true
      JOBS="$old_jobs"
    fi
  else
    log_result "OpenVDB" "SKIP" "0" "Voraussetzungen fehlen (TBB/Boost/Blosc)"
  fi

  # OCCT 8.0.1 (exakt die 23 Toolkits, die libslic3r fuer STEP/SVG/TextShape linkt)
  if [ "${MS_ENABLE_STEP:-1}" != "1" ]; then
    log_result "OCCT" "SKIP" "0" "uebersprungen (MS_ENABLE_STEP!=1)"
    return 0
  fi
  if [ ! -e "$PREFIX/lib/libfreetype.a" ]; then
    log_result "OCCT" "FAIL" "0" "FreeType fehlt ($PREFIX/lib/libfreetype.a)"
    return 1
  fi
  fetch "https://github.com/Open-Cascade-SAS/OCCT/archive/refs/tags/V8_0_1.zip" "OCCT-8.0.1.zip"
  if [ ! -e "$PREFIX/lib/occt/libTKernel.a" ]; then
    unpack "OCCT-8.0.1.zip" "occt"
    if [ -f "$ORCA_SRC/deps/OCCT/0001-BRepMesh-seam-pcurve-at-edge-parameter.patch" ]; then
      patch -d "$B/occt" -p1 --batch --forward < "$ORCA_SRC/deps/OCCT/0001-BRepMesh-seam-pcurve-at-edge-parameter.patch"
    fi
    local occt_toolkits="TKDESTEP;TKDE;TKXCAF;TKXSBase;TKVCAF;TKCAF;TKLCAF;TKCDF;TKV3d;TKService;TKMesh;TKBO;TKPrim;TKHLR;TKShHealing;TKTopAlgo;TKGeomAlgo;TKBRep;TKGeomBase;TKG3d;TKG2d;TKMath;TKernel"
    local old_jobs="$JOBS"; JOBS="${OCCT_JOBS:-4}"
    cmake_dep "OCCT" "$B/occt" "lib/occt/libTKernel.a" \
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
      -DBUILD_ADDITIONAL_TOOLKITS="$occt_toolkits" \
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
}

case "$WAVE" in
  wave1) run_wave1 ;;
  wave2) run_wave2 ;;
  wave3) run_wave3 ;;
  wave4) run_wave4 ;;
  all)   run_wave1; run_wave2; run_wave3; run_wave4 ;;
  *) echo "Unbekannte Welle: $WAVE (wave1|wave2|wave3|wave4|all)"; exit 1 ;;
esac

echo "=== REPORT ==="
cat "$REPORT"
