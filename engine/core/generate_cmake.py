#!/usr/bin/env python3
"""Erzeugt aus der unveraenderten Upstream-mobile/core/CMakeLists.txt eine saubere
CMake-Einbindung ohne Python/pybind11, ohne BBLNetworkPlugin, ohne JNI/Host und ohne Android-Flags."""
from pathlib import Path
import sys

def main():
    if len(sys.argv) != 3:
        print("Usage: generate_cmake.py <upstream_mobile_core_CMakeLists.txt> <out_cmake>")
        sys.exit(1)

    src = Path(sys.argv[1]).read_text(encoding="utf-8")
    out_path = Path(sys.argv[2])

    # 1. Upstream-GUI-Listen bereinigen: PluginDialog, PluginsConfigDialog, TerminalDialog weglassen
    for remove_tok in [
        "PluginsDialog.cpp", "PluginsDialog.hpp",
        "PluginsConfigDialog.cpp", "PluginsConfigDialog.hpp",
        "TerminalDialog.cpp", "TerminalDialog.hpp",
    ]:
        src = src.replace(remove_tok, "")

    # 2. Bambu-Netzwerk-Plugin weglassen (Auftrag 10, Punkt 3)
    src = src.replace(" BBLNetworkPlugin", "")
    src = src.replace("BBLNetworkPlugin ", "")

    # 3. orcacore_extracted ohne _plugapp_inc, aber mit allen uebrigen Extrakten behalten
    src = src.replace(' "${_plugapp_inc}"', "")

    # 4. Eigene glad/libvgcode Subdirs ueberspringen (steuert engine/core/CMakeLists.txt)
    lines = src.splitlines()
    out = []
    skip_until_marker = False
    for i, line in enumerate(lines):
        # Den Original-add_library-Block ab `file(GLOB _core_sources` komplett durch unseren ersetzen
        if line.strip().startswith("file(GLOB _core_sources"):
            break
        # ORCA_SRC wird von unserem CMakeLists.txt gesetzt
        if line.strip() == 'set(ORCA_SRC "${CMAKE_SOURCE_DIR}")':
            continue
        # glad-gles / libvgcode bindet unser CMakeLists.txt plattformspezifisch ein
        if 'add_subdirectory("${ORCA_SRC}/src/glad-gles"' in line:
            out.append("# glad-gles wird von engine/core/CMakeLists.txt gesteuert")
            continue
        if 'add_subdirectory("${ORCA_SRC}/src/libvgcode"' in line:
            out.append("# libvgcode wird von engine/core/CMakeLists.txt gesteuert")
            continue
        # ORCA_SRC/src/slic3r/GUI/... relative Pfade gegen MOBILE_CORE_DIR statt CMAKE_CURRENT_SOURCE_DIR
        line = line.replace("${CMAKE_CURRENT_SOURCE_DIR}", "${MOBILE_CORE_DIR}")
        # Entferne _plugapp_inc custom_command-Definition (nicht benoetigt)
        if 'set(_plugapp_inc' in line:
            skip_until_marker = True
            continue
        if skip_until_marker:
            if line.strip().startswith("# "):
                skip_until_marker = False
            else:
                continue
        out.append(line)

    # 5. Eigenen Header-/Source-Abschluss anhaengen (statische Bibliothek, kein Python, kein JNI)
    out.append("""
# --- MobileSlicer: statische liborcacore ohne Python/JNI/BBLNetworkPlugin ---
# Alle mobile/core/src/*.{cpp,hpp} in einen eigenen Build-Ordner spiegeln (oder bereits gepatchten
# MS_MOBILE_CORE_SRC direkt verwenden), damit unser Host.hpp bei `#include "Host.hpp"` (relative
# Suche) das originale JNI-Host.hpp sauber ersetzt und engine/patches/ms-core-*.patch greifen.
set(_ms_staged_src "${CMAKE_CURRENT_BINARY_DIR}/mobile_core_src")
file(MAKE_DIRECTORY "${_ms_staged_src}")
if (DEFINED MS_MOBILE_CORE_SRC AND NOT MS_MOBILE_CORE_SRC STREQUAL "")
    set(_ms_src_origin "${MS_MOBILE_CORE_SRC}")
else()
    set(_ms_src_origin "${MOBILE_CORE_DIR}/src")
endif()
file(GLOB _ms_core_all CONFIGURE_DEPENDS "${_ms_src_origin}/*.cpp" "${_ms_src_origin}/*.hpp")
set(_ms_core_sources "")
foreach (_f ${_ms_core_all})
    get_filename_component(_bn "${_f}" NAME)
    if (_bn STREQUAL "Jni.cpp" OR _bn STREQUAL "Host.cpp" OR _bn STREQUAL "Host.hpp"
        OR _bn STREQUAL "Plugins.cpp" OR _bn STREQUAL "PluginsUi.cpp")
        continue()
    endif()
    if (NOT "${_ms_src_origin}" STREQUAL "${_ms_staged_src}")
        configure_file("${_f}" "${_ms_staged_src}/${_bn}" COPYONLY)
    endif()
    if (_bn MATCHES "\\.cpp$")
        list(APPEND _ms_core_sources "${_ms_staged_src}/${_bn}")
    endif()
endforeach()
configure_file("${MS_CORE_DIR}/Host.hpp" "${_ms_staged_src}/Host.hpp" COPYONLY)

set(MS_ORCACORE_SOURCES
    ${_ms_core_sources}
    ${_upstream_sources}
    "${MS_CORE_DIR}/Host.cpp"
    "${MS_CORE_DIR}/orca_core.cpp"
    "${MS_CORE_DIR}/PluginsDisabled.cpp"
)
if (APPLE)
    list(APPEND MS_ORCACORE_SOURCES "${MS_CORE_DIR}/ios_egl_bridge.mm")
endif()

set(MS_ORCACORE_GENERATED_DIR "${CMAKE_CURRENT_BINARY_DIR}/upstream")
set(MS_ORCACORE_UTILS_DIR "${_utils}")
set(MS_ORCACORE_STAGED_SRC_DIR "${_ms_staged_src}")
""")

    # 6. GeneratedConfig.hpp ohne Python / uv
    out.append("""
set(_bundled_python_root "")
set(ORCA_BUNDLED_UV_EXECUTABLE_CONFIG "")
set(ORCA_UPDATER_SIG_KEY_B64 "")
set(ORCA_UPDATER_SIG_KEY_AVAILABLE 0)
configure_file("${ORCA_SRC}/src/slic3r/GeneratedConfig.hpp.in" "${CMAKE_CURRENT_BINARY_DIR}/upstream/GeneratedConfig.hpp" @ONLY)
""")

    out_path.parent.mkdir(parents=True, exist_ok=True)
    out_path.write_text("\n".join(out) + "\n", encoding="utf-8")
    print(f"Wrote {out_path} ({len(out)} lines)")

if __name__ == "__main__":
    main()
