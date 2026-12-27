#!/usr/bin/env bash
# Baut libcurl statisch fuer arm64-apple-ios17.0 gegen unser vorhandenes OpenSSL 1.1.1w + ZLIB 1.2.13.
set -euo pipefail

ROOT="${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}"
DL="$ROOT/dl-cache"
B="$ROOT/build-deps-ios"
PREFIX="$ROOT/deps-ios"
NINJA="$ROOT/bin/ninja"
TOOLCHAIN="$ROOT/stage/ios-arm64.cmake"
JOBS="${JOBS:-4}"
CURL_VER="8.10.1"

if [ -e "$PREFIX/lib/libcurl.a" ]; then
  echo "SKIP: $PREFIX/lib/libcurl.a bereits vorhanden"
  exit 0
fi

mkdir -p "$DL" "$B" "$ROOT/logs"
if [ ! -f "$DL/curl-${CURL_VER}.tar.gz" ]; then
  echo ">>> Downloading curl-${CURL_VER}.tar.gz ..."
  curl -fsSL -L --retry 3 -o "$DL/curl-${CURL_VER}.tar.gz.tmp" \
    "https://github.com/curl/curl/releases/download/curl-8_10_1/curl-${CURL_VER}.tar.gz"
  mv "$DL/curl-${CURL_VER}.tar.gz.tmp" "$DL/curl-${CURL_VER}.tar.gz"
fi

rm -rf "$B/curl" "$B/curl-build"
mkdir -p "$B/curl"
tar -xzf "$DL/curl-${CURL_VER}.tar.gz" -C "$B/curl" --strip-components=1

t0=$(date +%s)
cmake -S "$B/curl" -B "$B/curl-build" -G Ninja \
  -DCMAKE_MAKE_PROGRAM="$NINJA" \
  -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DCMAKE_PREFIX_PATH="$PREFIX" \
  -DCMAKE_FIND_ROOT_PATH="$PREFIX" \
  -DBUILD_SHARED_LIBS=OFF \
  -DBUILD_CURL_EXE=OFF \
  -DBUILD_TESTING=OFF \
  -DBUILD_EXAMPLES=OFF \
  -DCURL_USE_OPENSSL=ON \
  -DOPENSSL_ROOT_DIR="$PREFIX" \
  -DOPENSSL_CRYPTO_LIBRARY="$PREFIX/lib/libcrypto.a" \
  -DOPENSSL_SSL_LIBRARY="$PREFIX/lib/libssl.a" \
  -DOPENSSL_INCLUDE_DIR="$PREFIX/include" \
  -DCURL_ZLIB=ON \
  -DZLIB_LIBRARY="$PREFIX/lib/libz.a" \
  -DZLIB_INCLUDE_DIR="$PREFIX/include" \
  -DUSE_LIBIDN2=OFF \
  -DUSE_NGHTTP2=OFF \
  -DCURL_USE_LIBPSL=OFF \
  -DCURL_USE_LIBSSH2=OFF \
  -DCURL_BROTLI=OFF \
  -DCURL_ZSTD=OFF \
  -DCURL_DISABLE_LDAP=ON \
  -DCURL_DISABLE_LDAPS=ON \
  -DCURL_DISABLE_DICT=ON \
  -DCURL_DISABLE_GOPHER=ON \
  -DCURL_DISABLE_IMAP=ON \
  -DCURL_DISABLE_MQTT=ON \
  -DCURL_DISABLE_POP3=ON \
  -DCURL_DISABLE_RTSP=ON \
  -DCURL_DISABLE_SMB=ON \
  -DCURL_DISABLE_SMTP=ON \
  -DCURL_DISABLE_TELNET=ON \
  -DCURL_DISABLE_TFTP=ON \
  -DCURL_ENABLE_SSL=ON \
  -DCURL_CA_BUNDLE=none \
  -DCURL_CA_PATH=none \
  -DENABLE_THREADED_RESOLVER=ON \
  2>&1 | tee "$ROOT/logs/dep-curl.log"

cmake --build "$B/curl-build" -j "$JOBS" 2>&1 | tee -a "$ROOT/logs/dep-curl.log"
cmake --install "$B/curl-build" 2>&1 | tee -a "$ROOT/logs/dep-curl.log"
echo "libcurl ${CURL_VER} | OK | $(( $(date +%s) - t0 ))s | $(du -h "$PREFIX/lib/libcurl.a" | cut -f1)"
