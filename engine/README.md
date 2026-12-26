# MobileSlicer Engine (`libslic3r` für iOS arm64 + Linux Host)

Nachweis aus Auftrag 03: **OrcaSlicer `libslic3r` und alle 23 benötigten statischen Abhängigkeiten (ohne OCCT/STEP) kompilieren und linken unter WSL Ubuntu 24.04 sauber für `arm64-apple-ios17.0` (`NOUNDEFS`, keine fehlenden Symbole) und slicen unter Linux x86_64 einen realen 20-mm-Würfel in 0,196 s zu gültigem G-Code.**

## Basis-Versionen & Toolchain

| Komponente | Version / Commit |
| --- | --- |
| `LucasCoraca/orcaslicer-android` | `16b00a0` (mit `patches/orcaslicer-android.patch`) |
| `SoftFever/OrcaSlicer` | `1ee0b730a1e6484e55a631dd567b41c986fc1d6a` |
| Host-Umgebung | WSL Ubuntu 24.04 (x86_64, 12 vCPUs, 7,1 GiB RAM, 2,0 GiB Swap) |
| iOS-Compiler & Tools | Swift 6.4 Toolchain (`clang` 21.0.0, `clang++`, `ld64.lld`, `llvm-ar`, `llvm-ranlib`) |
| Apple SDK | `darwin.artifactbundle` (`iPhoneOS27.3.sdk`, Deployment Target `iOS 17.0`) |
| Linux-Host-Compiler | System `clang`/`clang++` 18.1.3 (Engine), GCC 13.3.0 (einzelne Linux-Deps) |
| Build-System | CMake 3.28.3 + lokales `ninja` v1.12.1 unter `/home/dado-build/mobileslicer/engine-build/bin/` |

Alle Upstream-Quellen, Downloads und Build-Ausgaben liegen außerhalb von Git in WSL unter `/home/dado-build/mobileslicer/engine-build/`.

## Reproduzierbarer Aufruf

```bash
# Alles (iOS + Linux + 20-mm-Würfel-Test)
bash engine/build.sh all

# Nur iOS (arm64-apple-ios17.0)
bash engine/build.sh ios

# Nur Linux-Host + 20-mm-Würfel
bash engine/build.sh linux

# Build-Ausgaben löschen (dl-cache bleibt erhalten)
bash engine/build.sh clean
```

Hinweise:
- `JOBS` standardmäßig `4` (iOS) bzw. `6` (Linux). WSL hat rund 7 GiB RAM.
- OCCT 8.0.1 ist standardmäßig übersprungen (`MS_ENABLE_STEP=OFF`). Für einen späteren STEP-Test: `MS_ENABLE_STEP=1 bash engine/build-deps-ios.sh wave4`.
- `build.sh` wurde aus Einzel-Skripten zusammengesetzt; der **komplette Clean-Rebuild ab leerem Verzeichnis** wurde nach den letzten Script-Anpassungen (`ms-ios-utils.patch`, `nanosvg_impl.c`, `draco_static`, `TBB -fno-lto`) nicht noch einmal vollständig neu gestartet, sondern gezielt inkrementell geprüft.

## C-Schnittstelle & Struktur

- [include/ms_engine.h](include/ms_engine.h) — Schmale C-API:
  - `ms_engine_version`
  - `ms_engine_default_options`
  - `ms_engine_create` / `ms_engine_destroy`
  - `ms_engine_load_model`
  - `ms_engine_slice` (mit Fortschritts-Callback `0..100` und Abbruch-Rückgabewert `!= 0`)
  - `ms_engine_write_gcode`
  - `ms_engine_last_error`
- [src/ms_engine.cpp](src/ms_engine.cpp) — Anbindung an `Slic3r::Model`, `Slic3r::DynamicPrintConfig`, `Slic3r::Print`.
- [src/occt_stubs.cpp](src/occt_stubs.cpp) — Schlanke Stubs für `Format/STEP`, `Format/svg` und `Shape/TextShape` bei `MS_ENABLE_STEP=OFF`.
- [src/nanosvg_impl.c](src/nanosvg_impl.c) — Kompiliert `NANOSVG_IMPLEMENTATION` in `libslic3r` (vermeidet fehlende `nsvg*`-Symbole und erfüllt GNU-`ld`-Archivreihenfolge).
- [ios-arm64.cmake](ios-arm64.cmake) — CMake-Toolchain für `arm64-apple-ios17.0` (C/C++/ObjC/ObjC++/ASM).
- [CMakeLists.txt](CMakeLists.txt) — Baut `libslic3r`, `ms_engine` und `ms_engine_test` mit denselben Dateien für iOS und Linux.
- [tests/engine_link_test.c](tests/engine_link_test.c) — Reiner C-Link- und Slice-Test; [tests/generate_cube.py](tests/generate_cube.py) erzeugt den 20×20×20-mm-ASCII-STL-Würfel.
- [tests/toolchain_smoke.cpp](tests/toolchain_smoke.cpp) & [tests/CMakeLists.txt](tests/CMakeLists.txt) — Minimaler Toolchain-Nachweis für `arm64-apple-ios17.0`.

## Artefakt-Größen

| Artefakt | iOS (`arm64-apple-ios17.0`) | Linux (`x86_64`) |
| --- | ---: | ---: |
| `liblibslic3r.a` | 63 MB | 91 MB |
| `libms_engine.a` | 886 KB | 1,4 MB |
| `ms_engine_test` | 33 MB | 36 MB |
| `deps-*/lib/*.a` (gesamt) | 55 MB | — |
| `deps-*` (inkl. Header/CMake) | 331 MB | 357 MB |
| `build-libslic3r-*` (Build-Baum) | 182 MB | 257 MB |

`ms_engine_test` (iOS) laut `file` und `llvm-objdump`:
- `Mach-O 64-bit arm64 executable, flags:<NOUNDEFS|DYLDLINK|TWOLEVEL|WEAK_DEFINES|BINDS_TO_WEAK|PIE|HAS_TLV_DESCRIPTORS>`
- `LC_BUILD_VERSION`: `platform ios`, `minos 17.0`, `sdk 27.3`, `tool lld`
- Dynamische System-Abhängigkeiten (`--dylibs-used`): `libSystem.B.dylib`, `Foundation`, `CoreFoundation`, `libobjc.A.dylib`, `ModelIO`, `libiconv.2.dylib`, `libc++.1.dylib`
- Alle 8 C-Funktionen in `libms_engine.a` per `llvm-nm -gU` bestätigt (`_ms_engine_*`).

## Statische Abhängigkeiten (iOS `arm64-apple-ios17.0`, ohne GUI/Python/FFMPEG/WebView)

| Bibliothek | Version | Bauzeit iOS | Bauzeit Linux | Statische `.a`-Größe (iOS) |
| --- | --- | ---: | ---: | ---: |
| ZLIB | 1.2.13 | 3 s | 0 s* | `libz.a` (112 KB) |
| EXPAT | 2.5.0 (Orca) | 16 s | 10 s | `libexpat.a` (146 KB) |
| Eigen3 | 5.0.1 | 9 s | 5 s | header-only |
| cereal | 1.3.0 | 6 s | 3 s | header-only |
| NanoSVG | `863f6aa9` | 1 s | 0 s* | header-only + `nanosvg_impl.c` |
| libnoise | 1.0 | 5 s | 4 s | `liblibnoise_static.a` (153 KB) |
| NLopt | 2.5.0 | 25 s | 16 s | `libnlopt.a` (464 KB) |
| Qhull | 8.0.2 | 31 s | 16 s | `libqhullstatic_r.a` (558 KB), `libqhullstatic.a` (582 KB), `libqhullcpp.a` (294 KB) |
| PNG | 1.6.35 | 8 s | 7 s | `libpng16.a` (297 KB) |
| libjpeg-turbo | 3.2.0 | 14 s | 12 s | `libjpeg.a` (677 KB) |
| FreeType | 2.12.1 | 13 s | 9 s | `libfreetype.a` (864 KB) |
| Draco | 1.5.7 | 107 s | 0 s* | `libdraco.a` (2,7 MB, ohne CLI-Tools) |
| Blosc | `v1.17.0_tm` | 17 s | 19 s | `libblosc.a` (650 KB) |
| GMP | 6.2.1 | 72 s | 60 s | `libgmp.a` (867 KB), `libgmpxx.a` (33 KB) |
| MPFR | 4.2.2 | 33 s | 33 s | `libmpfr.a` (810 KB) |
| CGAL | 6.2.1 | 9 s | 4 s | header-only |
| oneTBB | `v2021.5.0` | 24 s | 16 s | `libtbb.a` (471 KB), `libtbbmalloc.a` (110 KB) |
| OpenSSL | 1.1.1w | 49 s | 31 s | `libcrypto.a` (3,5 MB), `libssl.a` (771 KB) |
| Assimp | `v5.4.3` | 95 s | 56 s | `libassimp.a` (11 MB, nur glTF/OBJ/FBX) |
| Boost | 1.84.0 | 190 s (+ locale) | 170 s | 13 Archive, u. a. `log_setup` (2,2 MB), `log` (1,8 MB), `locale` (989 KB), `program_options` (667 KB), `regex` (488 KB), `filesystem` (213 KB), `thread` (126 KB) |
| OpenCV | 4.6.0 | 237 s | 270 s | `core` (3,7 MB), `imgproc` (4,2 MB), `imgcodecs` (416 KB) |
| IlmBase / OpenEXR | 2.5.5 | 17 s | 9 s | `Iex` (1,4 MB), `Half` (266 KB), `Imath` (84 KB), `IlmThread` (38 KB), `IexMath` (6 KB) |
| OpenVDB | `a68fd58d` | 176 s | 162 s | `libopenvdb.a` (13 MB) |

\* `0 s` im Linux-Report durch `log_result ... "0"` bei Kopier-/Nachlauf-Schritten in [build-deps-linux.sh](build-deps-linux.sh) (Build lief im selben Skriptschritt davor).

## Patches & Workarounds (mit Begründung)

1. **Upstream `orcaslicer-android.patch`** (aus `16b00a0`): Mobile-Anpassungen von OrcaSlicer (`deps-android.cmake`, CMake-Guards).
2. **[patches/ms-disable-occt.patch](patches/ms-disable-occt.patch)**: Macht `OCCT` (`Format/STEP.hpp`, `Format/STEP.cpp`, `Format/svg.cpp`, `Shape/TextShape.cpp`) über `MS_ENABLE_STEP=OFF` / `MS_DISABLE_OCCT=1` sauber abschaltbar. Ergänzt außerdem `if (NOT TARGET opencv_core)` und `if (NOT TARGET draco::draco)` in `src/libslic3r/CMakeLists.txt`, weil unsere direkt importierten statischen Targets `OpenCVModules.cmake` (mit ungenutztem `libprotobuf`) umgehen.
3. **[patches/ms-ios-utils.patch](patches/ms-ios-utils.patch)**: Guardet `#include <libproc.h>` und `proc_pidpath(...)` in `src/libslic3r/utils.cpp` mit `!TARGET_OS_IPHONE`, da `<libproc.h>` im iPhoneOS-SDK nicht existiert.
   - Die übrigen Apple-Dateien in `libslic3r` (`MacUtils.mm` mit `Foundation`, `Format/ModelIO.mm` mit `ModelIO`) benötigen **kein** AppKit und bauen unverändert für iOS.
4. **ZLIB 1.2.13 (`zutil.h`)**: Klassischer Konflikt `#define fdopen(fd,mode) NULL` mit `_stdio.h` im modernen iOS-SDK → auskommentiert; `-Wno-deprecated-non-prototype -DHAVE_UNISTD_H`.
5. **PNG 1.6.35 (`pngpriv.h`)**: `<fp.h>` existiert im modernen iOS-SDK nicht mehr → durch `<math.h>` ersetzt.
6. **Draco 1.5.7**: Nur Bibliothek über `--target draco_static` gebaut; CLI-Tools scheiterten unter `ld64.lld` an `--start-group`.
7. **oneTBB `v2021.5.0`**:
   - iOS: `CMAKE_INSTALL_NAME_TOOL=/bin/true` in `ios-arm64.cmake`, damit CMake auf Linux nicht nach macOS `install_name_tool` sucht.
   - Linux: `sed` entfernt `-flto` aus `cmake/compilers/GNU.cmake`, weil GCC-LTO-Objekte vom Clang-Linker abgelehnt wurden (`plugin needed to handle lto object`).
8. **GMP 6.2.1 & MPFR 4.2.2 (iOS)**: `--disable-assembly` (portables arm64), `CC_FOR_BUILD=/usr/bin/clang`, explizites `--ld-path=$LD_IOS -Wl,-platform_version,ios,17.0,27.3` für Autotools-Probes.
9. **OpenSSL 1.1.1w (iOS)**: `no-apps` (OpenSSL-3-Flag) entfernt; `CROSS_TOP`/SDK-Flags und `AR`/`RANLIB` im generierten `Makefile` auf Swift-LLVM-Tools umgestellt; nur `build_libs` + `install_dev`.
10. **Boost 1.84.0 (`boost_locale`, iOS)**: `boost.locale.icu=off boost.locale.iconv=on boost.locale.std=on boost.locale.posix=on` mit `-Wl,-platform_version,ios,17.0,27.3 -liconv` (iOS-System-`libiconv.2.dylib`), da `clang-linux.link` sonst `-rpath-link` an `ld64.lld` weitergab.
11. **OpenCV 4.6.0 (iOS)**: `ld64.lld`-Warnung `-ios_version_min is not yet implemented` ließ OpenCVs Regex-Prüfung fälschlich fehlschlagen → Regex-/FATAL_ERROR-Check in den OpenCV-CMake-Skripten entschärft.
12. **`CMakeLists.txt` (`libslic3r`-Einbindung)**: Explizite `STATIC IMPORTED`-Targets für `opencv_core`/`imgproc`/`imgcodecs`, `noise::noise`, `draco::draco`, `OpenVDB::openvdb`, `INTERFACE`-Targets für `cereal::cereal` und `boost_headeronly`; `nanosvg_impl.c` direkt in `libslic3r` eingehängt (behebt fehlende `nsvg*`-Symbole und GNU-`ld`-Archivreihenfolge).
13. **Minimale G-Code-Defaults in `ms_engine.cpp`**: `layer_change_gcode = "G92 E0"` sowie einfache Start-/End-G-Codes (`M140`, `M104`, `G28`), weil Orcas `full_print_config()` standardmäßig relative Extruder-Distanzen (`M83`) aktiviert und ohne `G92 E0` im Layerwechsel die Validierung ablehnt.

## OCCT / STEP (Bewertung)

Ein voller Build von OCCT 8.0.1 (`FoundationClasses`, `ModelingData`, `ModelingAlgorithms`, `DataExchange`) umfasst **5.530 Quelldateien**. Der Testlauf bei `JOBS=2` erreichte nach 6 Minuten `289/5530` Dateien (~805 MiB RAM) und wurde bewusst abgebrochen, um Kern-Slicing, iOS-Link und den Linux-Würfeltest abzuschließen.
- **Empfehlung:** STEP für M1–M3 per `MS_ENABLE_STEP=OFF` aus lassen (STL/OBJ/3MF/AMF/glTF/FBX funktionieren ohne OCCT). Für M4 prüfen, ob ein stark reduzierter OCCT-Toolkit-Build (nur `TKDESTEP` + direkte Abhängigkeiten) oder eine serverseitige Konvertierung sinnvoller ist.

## Linux-Slice-Test (20×20×20 mm Würfel)

Ausgeführt mit `build-libslic3r-linux/ms_engine_test cube20.stl cube20.gcode` (Standardwerte aus `ms_engine_default_options`):
- **Laufzeit:** `0,196 s` wall-clock (`0,350 s` user, `0,610 s` sys)
- **Ausgabe:** `264 KB`, `11.634` Zeilen, `8.589` `G1`-Befehle
- **Header-Werte:** `100` Layer (`max_z_height: 20.00`), `filament_diameter: 1.75`, `1211.67 mm` Filament (`2.91 cm³`), geschätzte Druckzeit `27m 48s`
- **Fortschritts-Callback:** `5%` bis `100%` durchgelaufen (`Konfiguration wird angewendet` → `Slicing mesh` → `Generating walls` → `Generating infill` → `Generating G-code: layer 1..100` → `Fertig`).

### Bekannte Kleinigkeiten im aktuellen Prototyp-Stand (`ms_engine.cpp`)
- `get_hrc_by_nozzle_type` loggt einen JSON-Parse-Fehler für `info/nozzle_info.json`, da noch keine Orca-Ressourcendateien eingebettet sind (blockiert das Slicen nicht).
- `textured_plate_temp` ergab im G-Code `M140 S35` (`first_layer_bed_temperature = 35`), weil kein echtes Drucker-/Plattenprofil geladen wurde (`curr_bed_type`).
- `bed_width`/`bed_depth` werden aktuell zum Zentrieren genutzt, aber noch nicht in `printable_area` übersetzt (Config-Tail zeigt `0x0,200x0,200x200,0x200`).
- `filament_density: 0` → `total filament used [g] = 0.00`.
- `ms_engine.cpp` nutzt noch einen festen temporären Dateinamen (`temp_directory_path() / "ms_engine_out.gcode"`) — vor parallelen Slice-Instanzen eindeutige Temp-Pfade pro Aufruf verwenden.

## Was erst auf einem echten iPhone geprüft werden kann

- Signierung, IPA-/App-Bundle-Integration (XCFramework / Einbindung von `liblibslic3r.a`, `libms_engine.a` und den statischen Deps in Swift/ObjC) und Start auf iOS-Hardware.
- Tatsächliche Laufzeit, Fehlerfreiheit von `ModelIO`/`Foundation`/`libiconv` und `boost_locale` unter iOS-Sandbox-Bedingungen.
- Speicherbedarf (RAM-Spitzen / Jetsam-OOM-Limits) bei großen STL/3MF-Modellen, komplexen Supports und hochauflösendem Infill.
- Thermisches Throttling und Akkuverbrauch bei längeren Slice-Jobs auf iPhone/iPad.
- `libtbb`/Thread-Skalierung und Abbruchverhalten (`ms_progress_fn` → `CanceledException`) auf echten Apple-Performance-/Efficiency-Cores.
- 3D-Vorschau / Rendering-Anbindung (`mobile/core`, Metal bzw. OpenGL ES 3) und das Zusammenführen mit `PrinterKit`.

---

## Auftrag 10 — Zwischenstand Schritt 1 (Linux-Kern `mobile/core`, 26.12.2026)

- **Gebaut:** `liborcacore.a` (**64 MB**) und `core_smoke_test` (**56 MB**) für Linux x86_64 über den **unveränderten** Header `app/Engine/include/orca_core.h` (Adapter: `engine/core/orca_core.cpp`, `engine/core/Host.cpp`, `engine/core/PluginsDisabled.cpp`, `engine/core/generate_cmake.py`, `engine/core/CMakeLists.txt`).
- **Weggelassen (ohne Absturz, klarer Fehler):** Python-Plugins, `uv`, FFMPEG, WebView, Bambu-Netzwerk-Plugin (`BBLNetworkPlugin`), STEP/OCCT. `plugins.status` liefert `{"error":"Python-Plugins sind in diesem Build deaktiviert."}`.
- **Ressourcen (`engine/pack-resources.sh`):** **165 MB** unter `/home/dado-build/mobileslicer/engine-build/dist/resources` (inkl. `info/nozzle_info.json`, `shaders/ES` 248 KB, `i18n/de` + `i18n/en` 2,3 MB, `profiles/` 102 MB, `fonts/` 36 MB, `images/` 25 MB). Der frühere `nozzle_info.json`-Fehler ist behoben.
- **Linux-End-to-End-Test (`core_smoke_test` + `engine/tests/verify_3mf.py`):**
  - `orca_init` (Deutsch, `error: ""`, `version: 2.3.1`), `presets.select`: **„Bambu Lab H2D 0.4 nozzle“** (`bbl:true`, `extruders:2`), **`Bambu PLA Basic @BBL H2D`**, **`0.20mm Standard @BBL H2D`**.
  - `project.load` (`cube20.stl`, 20×20×20 mm), `object.transform` (`offset: [180,160,10]`), `config.set` (`sparse_infill_density: "20%"`).
  - `slice.start`: 113 Fortschritts-Events auf Deutsch (`0%` → `100%`), `1.302 m` Filament, `3.95 g`, `857.76 s`.
  - `slice.cancel`: `canceled=true`.
  - `project.export_sliced` (`plate.gcode.3mf`, 58 KB, 15 ZIP-Einträge, 12.930 Zeilen / 6.283 `G1`-Moves, `220 °C / 55 °C`, `High Temp Plate`, **`1302.33 mm / 3.95 g`**) → **`PASS`**.
  - `project.save` (`project.3mf`, 30 KB, 14 ZIP-Einträge, 3D-Modell enthalten, **`Bambu Lab H2D 0.4 nozzle`**, `High Temp Plate`, `220 °C / 55 °C`) → **`PASS`**.
  - Beide Dateien wieder per `project.load` geladen; `orca_tr("Cancel")` → `"Abbrechen"`.
- **Offene Auffälligkeit Schritt 1:** `core_smoke_test` gab `CORE_SMOKE_TEST_DONE` aus, hing aber beim Prozessende (`return 0;`) im Aufräumen eines Hintergrund-Threads bis zum `timeout 180`. Ursache für Schritt 2/Abschluss noch untersuchen.
- **Nächster Schritt:** Schritt 2 — `libcurl` + `liborcacore.a` + `core_smoke_test` für `arm64-apple-ios17.0` bauen (`engine/build-core-ios.sh`).

---

## Auftrag 10 — Schritt 2 (iOS-Kern `arm64-apple-ios17.0` + Ausgabeordner `dist/`, 26.12.2026)

- **Zusätzliche Abhängigkeit für iOS:** `libcurl 8.10.1` statisch gegen vorhandenes `OpenSSL 1.1.1w` + `ZLIB 1.2.13` (`engine/build-curl-ios.sh` → `deps-ios/lib/libcurl.a`, **933 KB**).
- **Gebaut (`engine/build-core-ios.sh`):**
  - `liborcacore.a`: **41 MB** (`arm64-apple-ios17.0`)
  - `core_smoke_test`: **50 MB** (`MH_MAGIC_64 ARM64 EXECUTE`, `NOUNDEFS`, `LC_BUILD_VERSION: platform ios, minos 17.0, sdk 27.3`)
  - Alle **29** Funktionen aus dem unveränderten Header `app/Engine/include/orca_core.h` sind in `liborcacore.a` per `llvm-nm -gU` bestätigt (`_orca_string_free`, `_orca_init`, `_orca_call`, `_orca_pure`, `_orca_tr`, `_orca_gl_*`, `_orca_vp_*`, `_orca_preview_set`).
  - Dynamische System-Abhängigkeiten (`llvm-objdump --dylibs-used`): `libiconv.2.dylib`, `OpenGLES.framework`, `Foundation.framework`, `CoreFoundation.framework`, `libobjc.A.dylib`, `ModelIO.framework`, `Security.framework`, `SystemConfiguration.framework`, `libc++.1.dylib`, `libSystem.B.dylib`.
- **iOS-OpenGL-ES-3-Umsetzung (ohne EGL/GLAD-Loader):**
  - [core/compat_ios/GLES3/gl3.h](core/compat_ios/GLES3/gl3.h) & [core/compat_ios/glad/gles2.h](core/compat_ios/glad/gles2.h) → `<OpenGLES/ES3/gl.h>` + `<OpenGLES/ES3/glext.h>`.
  - [core/compat_ios/EGL/egl.h](core/compat_ios/EGL/egl.h) & [core/compat_ios/EGL/eglext.h](core/compat_ios/EGL/eglext.h) + [core/ios_egl_bridge.mm](core/ios_egl_bridge.mm) → `eglGetCurrentContext()` liefert `[EAGLContext currentContext]` für `Shaders.cpp`; `eglSwapInterval` und Offscreen-EGL-Pbuffer (`Thumbnails.cpp`) sind unter iOS bewusst no-op (Offscreen-Vorschauen auf iOS benötigen einen eigenen `EAGLContext`).
- **Weiterer Patch (nur auf Build-Kopie, Upstream unberührt):**
  - [patches/ms-ios-cloud-uuid.patch](patches/ms-ios-cloud-uuid.patch) — guardet `gethostuuid()` in `OrcaCloudServiceAgent.cpp:325` mit `!TARGET_OS_IPHONE` (im iPhoneOS-SDK nicht verfügbar; fällt auf `wxGetHostName()` zurück).
- **Android-/Python-/Bambu-Stubs (Upstream unberührt):**
  - `engine/core/compat/android/log.h` — leitet Android-Logs an `stderr` weiter.
  - `engine/core/compat/sys/system_properties.h` — stubbt `__system_property_get` für `NetworkTest.cpp` / `Troubleshoot.cpp`.
  - `engine/core/compat_no_python/slic3r/plugin/*.hpp` & `engine/core/PluginsDisabled.cpp` — Python-freier Ersatz für `Plugins.cpp`/`PluginsUi.cpp`.
  - `engine/core/compat_no_python/BBLNetworkPlugin.hpp` — Disabled-Stub ohne Bambu-Binärdatei.

### Weggelassene Funktionen & Befehle

Alle folgenden Bereiche sind bewusst nicht enthalten; ihre Befehle stürzen nicht ab:
- **Python-Plugins & `uv`:** `plugins.status`, `plugins.pages`, `plugins.page_open`, `plugins.page_message`, `plugins.page_close`, `plugins.refresh`, `plugins.open_hub`, `plugins.install_local`, `plugins.pick`, `plugins.window_message`, `plugins.window_close`, `plugins.dock_message`, `plugins.dock_close`, `plugins.progress_cancel`, `plugins.notification_click` → liefern alle `{"error":"Python-Plugins sind in diesem Build deaktiviert."}`.
- **Bambu-Netzwerk-Plugin (`BBLNetworkPlugin`):** Keine Bambu-Binärdatei; `initialize()` liefert `-1` mit Fehlermeldung `"Bambu-Netzwerk-Plugin ist in diesem Build deaktiviert."`, `is_loaded()` ist `false`.
- **STEP / OCCT:** `MS_ENABLE_STEP=OFF` (`MS_DISABLE_OCCT=1`); `load_step`, `load_svg` und `load_text_shape` nutzen `occt_stubs.cpp` und liefern `false`/leer.
- **FFMPEG / WebView:** Nicht gebaut (keine System-Abhängigkeit, keine WebView-Engine im Kern).
- **Offscreen-EGL-Thumbnails (iOS):** `eglCreatePbufferSurface` / `eglCreateContext` liefern unter iOS `EGL_NO_*`; echte Thumbnails auf iOS später über `EAGLContext` oder Metal.

### Fertiger Ausgabeordner für die App (`engine/package-ios-dist.sh`)

Pfad in WSL: `/home/dado-build/mobileslicer/engine-build/dist/` (**338 MB** gesamt):
- `include/orca_core.h` (**8 KB**, unverändert aus `app/Engine/include/orca_core.h`)
- `lib/*.a` (**174 MB**, **60** statische `arm64-apple-ios17.0`-Archive inkl. `liborcacore.a`, `liblibslic3r.a`, `liblibvgcode.a`, `libimgui.a`, `libimguizmo.a`, `libmd4c-html.a`, `libcurl.a`, OpenVDB, OpenCV, Assimp, Boost, OpenSSL, TBB, CGAL/GMP/MPFR)
- `resources/` (**165 MB**, Profile 102 MB, Fonts 36 MB, Images 25 MB, `i18n/de` + `i18n/en` 2,3 MB, `shaders/ES` 248 KB, `info/nozzle_info.json` u. a.)
- `linker-flags.txt` (**4 KB**, vollständige `-l`- und `-framework`-Liste für die iOS-App)

### Testaufruf für Claude (Abnahme)

```bash
# 1. Linux-End-to-End-Test + 3MF-Prüfung (als dado-build)
wsl -u dado-build -e bash -c "rm -rf /home/dado-build/mobileslicer/engine-build/test-verify && mkdir -p /home/dado-build/mobileslicer/engine-build/test-verify/data && python3 engine/tests/generate_cube.py /home/dado-build/mobileslicer/engine-build/test-verify/cube20.stl && timeout 180 /home/dado-build/mobileslicer/engine-build/build-core-linux/core_smoke_test /home/dado-build/mobileslicer/engine-build/dist/resources /home/dado-build/mobileslicer/engine-build/test-verify/data /home/dado-build/mobileslicer/engine-build/test-verify/cube20.stl /home/dado-build/mobileslicer/engine-build/test-verify/plate.gcode.3mf /home/dado-build/mobileslicer/engine-build/test-verify/project.3mf; python3 engine/tests/verify_3mf.py /home/dado-build/mobileslicer/engine-build/test-verify/plate.gcode.3mf /home/dado-build/mobileslicer/engine-build/test-verify/project.3mf"

# 2. Bereits erzeugte Exportdateien sofort prüfen
wsl -u dado-build -e python3 engine/tests/verify_3mf.py /home/dado-build/mobileslicer/engine-build/test-run-linux/plate.gcode.3mf /home/dado-build/mobileslicer/engine-build/test-run-linux/project.3mf

# 3. iOS-Artefakte & Symbole prüfen
wsl -u dado-build -e bash engine/package-ios-dist.sh
```

### Offen / Was erst auf echtem iPhone/iPad geprüft werden kann
- **Prozessende Linux-Testprogramm:** `core_smoke_test` gibt `CORE_SMOKE_TEST_DONE` aus, hängt aber bei `return 0;` im Destruktor/Hintergrund-Thread (vermutlich `Backup`-Thread oder `Slicer`-Thread) bis zum `timeout 180`. Ursache bei Integration sauber beheben (z. B. Shutdown-Funktion oder sauberes Thread-Ende).
- **Laufzeit auf iOS-Hardware:** App-Signierung/IPA, Einbindung der 60 `.a`-Archive in Swift/ObjC, tatsächlicher `EAGLContext`-Aufbau für 3D-Viewport & `libvgcode` (Hinweis: OpenGL ES ist ab iOS 12 deprecated, funktioniert aber weiterhin), Offscreen-Thumbnails, Speicherbedarf/OOM-Grenzen und Thermik beim Slicen großer Modelle.
- **Kompletter Clean-Rebuild von null:** `build-core-ios.sh` und `build-core-linux.sh` wurden nicht nach dem letzten Fix noch einmal ab leerem Build-Ordner neu gestartet; die letzten Schritte wurden inkrementell gebaut und gelinkt.
