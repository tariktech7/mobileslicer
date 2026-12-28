#!/usr/bin/env bash
# Baut eine unsignierte arm64-iOS-IPA mit dem echten Orca-Kern (dist/).
# Aufruf im Worktree: bash app/build-ipa.sh
set -euo pipefail

[ "$(id -u)" -ne 0 ] || { echo "Bitte als normaler Nutzer starten, nicht als root"; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT="${MS_OUT:-$HOME/.cache/mobileslicer-kern}"
DIST="${MS_DIST:-${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}/dist}"
CORE_BUILD="${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}/build-core-ios"
STAGE_CORE="${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}/stage-core/core"
SWIFT_BIN="${MS_SWIFT_TOOLCHAIN:-$HOME/.local/share/swiftly/toolchains/6.4.0/usr/bin}"
export PATH="$SWIFT_BIN:$PATH"

[ -f "$DIST/lib/liborcacore.a" ] || { echo "FEHLER: $DIST/lib/liborcacore.a fehlt"; exit 1; }
[ -f "$DIST/resources/info/nozzle_info.json" ] || { echo "FEHLER: $DIST/resources fehlt"; exit 1; }

# 1. EAGL-Offscreen-Thumbnail-Bruecke + Hintergrund-Sperre in liborcacore.a aktualisieren
if ! cmp -s "$REPO_ROOT/engine/core/ios_egl_bridge.mm" "$STAGE_CORE/ios_egl_bridge.mm" \
   || ! cmp -s "$REPO_ROOT/engine/core/compat_ios/EGL/egl.h" "$STAGE_CORE/compat_ios/EGL/egl.h"; then
  echo ">>> Aktualisiere iOS-EAGL-Bruecke + Hintergrund-Sperre in liborcacore.a ..."
  cp "$REPO_ROOT/engine/core/ios_egl_bridge.mm" "$STAGE_CORE/ios_egl_bridge.mm"
  cp "$REPO_ROOT/engine/core/compat_ios/EGL/egl.h" "$STAGE_CORE/compat_ios/EGL/egl.h"
  export PATH="${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}/bin:$PATH"
  cmake --build "$CORE_BUILD" -j 4
  cp "$CORE_BUILD/liborcacore.a" "$DIST/lib/liborcacore.a"
fi

# 2. Eigenes SwiftPM-Executable-Paket im Cache erzeugen (laesst app/Package.swift unberuehrt!)
PKG="$OUT/ipa-pkg"
rm -rf "$PKG"
mkdir -p "$PKG/Sources/COrcaCore" "$PKG/Sources"

cp "$SCRIPT_DIR/Engine/include/orca_core.h" "$PKG/Sources/COrcaCore/"
cp "$SCRIPT_DIR/Engine/include/module.modulemap" "$PKG/Sources/COrcaCore/"
ln -s "$SCRIPT_DIR/Sources/EngineClient" "$PKG/Sources/EngineClient"
ln -s "$SCRIPT_DIR/Sources/MobileSlicerApp" "$PKG/Sources/MobileSlicer"
ln -s "$REPO_ROOT/PrinterKit" "$PKG/PrinterKit"

cat > "$PKG/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MobileSlicerIPA",
    platforms: [.iOS(.v17)],
    products: [.executable(name: "MobileSlicer", targets: ["MobileSlicer"])],
    dependencies: [.package(path: "PrinterKit")],
    targets: [
        .systemLibrary(name: "COrcaCore", path: "Sources/COrcaCore"),
        .target(name: "EngineClient", resources: [.process("Resources")]),
        .executableTarget(
            name: "MobileSlicer",
            dependencies: [
                "EngineClient",
                "COrcaCore",
                .product(name: "PrinterKit", package: "PrinterKit")
            ],
            swiftSettings: [
                .define("MS_WITH_ORCA_CORE")
            ],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("iconv"),
                .linkedFramework("OpenGLES"),
                .linkedFramework("Foundation"),
                .linkedFramework("CoreFoundation"),
                .linkedFramework("ModelIO"),
                .linkedFramework("Security"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("UIKit")
            ]
        )
    ]
)
SWIFT

# 3. Alle 60 statischen .a-Flags aus dist/lib zusammensetzen
# Die Kernbefehle melden sich beim Start selbst an, niemand ruft sie direkt auf. Ohne -force_load
# lässt der Linker solche Dateien still weg und die Befehle fehlen erst auf dem Gerät.
# ProcessRunner (Desktop, braucht wxTimer) benutzt der mobile Kern nicht.
CORE_ALL="$OUT/liborcacore-all.a"
cp "$DIST/lib/liborcacore.a" "$CORE_ALL"
"$SWIFT_BIN/llvm-ar" d "$CORE_ALL" ProcessRunner.cpp.o
LINK_FLAGS=(-Xlinker -L"$DIST/lib" -Xlinker -force_load -Xlinker "$CORE_ALL")
ORDERED_LIBS=(
  libslic3r libslic3r_cgal
  TKDESTEP TKDE TKXCAF TKXSBase TKVCAF TKCAF TKLCAF TKCDF TKV3d TKService TKMesh TKBO TKPrim TKHLR
  TKShHealing TKTopAlgo TKGeomAlgo TKBRep TKGeomBase TKG3d TKG2d TKMath TKernel
  libvgcode imguizmo imgui md4c-html md4c
  libnest2d Clipper2 admesh glu-libtess mcut miniz_static minilzo_static qoi semver
  curl opencv_core opencv_imgproc opencv_imgcodecs assimp draco expat freetype jpeg
  libnoise_static nlopt png16 qhullcpp qhullstatic_r ssl crypto openvdb
  blosc Half-2_5 Iex-2_5 Imath-2_5 IlmThread-2_5 IexMath-2_5 gmp gmpxx mpfr tbb tbbmalloc z
  boost_system boost_filesystem boost_thread boost_log boost_log_setup boost_locale
  boost_regex boost_chrono boost_atomic boost_date_time boost_iostreams boost_program_options boost_nowide
)
for lib in "${ORDERED_LIBS[@]}"; do
  if [ -f "$DIST/lib/lib${lib}.a" ]; then
    LINK_FLAGS+=(-Xlinker "-l${lib}")
  fi
done
LINK_FLAGS+=(-Xlinker -platform_version -Xlinker ios -Xlinker 17.0 -Xlinker 27.3)

# SwiftUICore gibt es erst ab iOS 18, auf iOS 17 startet ein Programm nicht, das es fest einbindet. Apples Linker bezieht
# solche Symbole über SwiftUI, lld trägt SwiftUICore selbst ein. Eine Kopie mit privatem Namen behandelt lld wie Apple.
SDK="$(find "$HOME/.swiftpm/swift-sdks" -type d -name 'iPhoneOS.sdk' | head -n 1)"
CORE_TBD="$SDK/System/Library/Frameworks/SwiftUICore.framework/SwiftUICore.tbd"
[ -f "$CORE_TBD" ] || { echo "FEHLER: SwiftUICore.tbd fehlt im SDK"; exit 1; }
mkdir -p "$OUT/link-frameworks/SwiftUICore.framework"
sed "s|^install-name: .*|install-name:    '/System/Library/PrivateFrameworks/SwiftUICore.framework/SwiftUICore'|" \
  "$CORE_TBD" > "$OUT/link-frameworks/SwiftUICore.framework/SwiftUICore.tbd"
# Swift trägt SwiftUICore außerdem in die Objektdateien ein, das würde es wieder direkt einbinden.
LINK_FLAGS=(-Xlinker -F"$OUT/link-frameworks" -Xlinker --ignore-auto-link-option=SwiftUICore "${LINK_FLAGS[@]}")

# SwiftPM bemerkt Aenderungen an den .a-Dateien nicht und wuerde das alte Programm behalten.
rm -f "$OUT/ipa-build/arm64-apple-ios/release/MobileSlicer"
echo ">>> Kompiliere & linke MobileSlicer (arm64-apple-ios, MS_WITH_ORCA_CORE) ..."
swift build -c release -j 4 \
  --package-path "$PKG" \
  --scratch-path "$OUT/ipa-build" \
  --swift-sdk darwin \
  --build-system native \
  --triple arm64-apple-ios \
  --product MobileSlicer \
  "${LINK_FLAGS[@]}"

BIN_DIR="$OUT/ipa-build/arm64-apple-ios/release"
BIN="$BIN_DIR/MobileSlicer"
if [ ! -f "$BIN" ]; then
  BIN="$(find "$OUT/ipa-build" -type f -name MobileSlicer | head -n 1)"
  BIN_DIR="$(dirname "$BIN")"
fi
[ -f "$BIN" ] || { echo "FEHLER: Binary MobileSlicer nicht gefunden"; exit 1; }

# 4. Mach-O-Pruefung (arm64, iOS 17.0, NOUNDEFS)
echo "=== PRUEFE EXECUTABLE ==="
ls -lh "$BIN"
file "$BIN"
"$SWIFT_BIN/llvm-objdump" --macho --private-headers "$BIN" | grep -E "cputype|LC_BUILD_VERSION|platform|minos|sdk" -A 1 | head -n 16
"$SWIFT_BIN/llvm-objdump" --macho --dylibs-used "$BIN"
if "$SWIFT_BIN/llvm-objdump" --macho --dylibs-used "$BIN" | grep -q SwiftUICore; then
  echo "FEHLER: SwiftUICore ist eingebunden, die App startet dann nicht auf iOS 17"; exit 1
fi

# Jede Kerndatei mit Startcode muss im Programm angekommen sein.
start_code() { "$SWIFT_BIN/llvm-nm" "$1" 2>/dev/null | grep -oE '_GLOBAL__sub_I_[A-Za-z0-9_]+\.(cpp|mm)' | sort -u; }
MISSING="$(comm -23 <(start_code "$CORE_ALL") <(start_code "$BIN"))"
[ -z "$MISSING" ] || { echo "FEHLER: Kernteile fehlen im Programm:"; echo "$MISSING"; exit 1; }
echo "OK: alle $(start_code "$CORE_ALL" | wc -l) Kernteile mit Startcode enthalten"

# Unsere Kern-Patches muessen im Programm stecken, sonst wurde ein alter Kern gelinkt.
grep -qaF "Bambu filament id map" "$BIN" || { echo "FEHLER: Programm enthaelt einen alten Kern ohne ms-core-Patches"; exit 1; }
if grep -qaF "uniform lowp sampler2D" "$BIN"; then echo "FEHLER: alter libvgcode-Shader, die Vorschau bliebe leer"; exit 1; fi
echo "OK: Kern-Patches enthalten"

# 5. Payload/MobileSlicer.app zusammenstellen (unsigniert)
STAGE="$OUT/ipa-stage"
rm -rf "$STAGE"
APP="$STAGE/Payload/MobileSlicer.app"
mkdir -p "$APP"
cp "$BIN" "$APP/MobileSlicer"
chmod +x "$APP/MobileSlicer"
printf 'APPL????' > "$APP/PkgInfo"

# Info.plist mit konkreten Werten statt Xcode-$(...) Platzhaltern
sed -e 's/$(EXECUTABLE_NAME)/MobileSlicer/g' \
    -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/com.dadoit.mobileslicer/g' \
    "$SCRIPT_DIR/Info.plist" > "$APP/Info.plist"

# SwiftPM-Ressourcenpakete (z. B. MobileSlicerIPA_EngineClient.bundle mit ProcessLayout.json)
# Bundle.module sucht sie direkt neben dem Executable im App-Hauptordner (Bundle.main.bundleURL).
for bundle in "$BIN_DIR"/*.bundle; do
  if [ -d "$bundle" ]; then
    echo ">>> Kopiere Ressourcenpaket: $(basename "$bundle")"
    cp -r "$bundle" "$APP/"
  fi
done
# Pruefen, dass ProcessLayout.json wirklich im Bundle liegt!
test -f "$APP/MobileSlicerIPA_EngineClient.bundle/ProcessLayout.json" || {
  echo "FEHLER: MobileSlicerIPA_EngineClient.bundle/ProcessLayout.json fehlt im App-Bundle!"
  ls -la "$BIN_DIR"
  exit 1
}
echo "OK: ProcessLayout.json in Payload/MobileSlicer.app/MobileSlicerIPA_EngineClient.bundle/"

# Orca-Ressourcen einpacken
# Nie "resources" nennen: Einen App-Ordner mit diesem Namen (auch klein geschrieben) haelt CFBundle fuer ein
# altes Bundle-Format und findet dann weder Info.plist noch Programm ("App's executable path not found").
cp -r "$DIST/resources" "$APP/OrcaResources"

cp "$SCRIPT_DIR"/Icon/AppIcon?*.png "$APP/"

# Angaben, die sonst Xcode ergaenzt. Ohne UIDeviceFamily laeuft die App auf dem iPad nur als iPhone-App.
python3 - "$APP/Info.plist" <<'PY'
import plistlib, sys
path = sys.argv[1]
with open(path, "rb") as f:
    info = plistlib.load(f)
info.update({"CFBundleInfoDictionaryVersion": "6.0", "CFBundleSupportedPlatforms": ["iPhoneOS"], "DTPlatformName": "iphoneos",
             "CFBundleIcons": {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["AppIcon60x60"]}},
             "CFBundleIcons~ipad": {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["AppIcon60x60", "AppIcon76x76", "AppIcon83.5x83.5"]}},
             "MinimumOSVersion": "17.0", "UIDeviceFamily": [1, 2], "LSRequiresIPhoneOS": True})
with open(path, "wb") as f:
    plistlib.dump(info, f)
PY

# Dieselbe Bundle-Erkennung wie auf iOS muss Programm und Kennung finden.
mkdir -p "$OUT/bundle-check"
cat > "$OUT/bundle-check/main.swift" <<'SWIFT'
import Foundation
let bundle = Bundle(path: CommandLine.arguments[1])
print("Programm: \(bundle?.executablePath ?? "fehlt"), Kennung: \(bundle?.bundleIdentifier ?? "fehlt")")
exit(bundle?.executablePath?.hasSuffix("/MobileSlicer") == true && bundle?.bundleIdentifier != nil ? 0 : 1)
SWIFT
swiftc "$OUT/bundle-check/main.swift" -o "$OUT/bundle-check/check"
"$OUT/bundle-check/check" "$APP" || { echo "FEHLER: iOS wuerde das Programm im App-Ordner nicht finden"; exit 1; }
echo "OK: Bundle wird erkannt"

# 6. Unsignierte IPA erzeugen
IPA="$OUT/MobileSlicer-unsigned.ipa"
rm -f "$IPA"
(cd "$STAGE" && zip -q -r -y "$IPA" Payload)

echo "=== IPA FERTIG ==="
ls -lh "$IPA"
du -sh "$APP/MobileSlicer" "$APP/MobileSlicerIPA_EngineClient.bundle" "$APP/OrcaResources"
echo "Pfad: $IPA"
