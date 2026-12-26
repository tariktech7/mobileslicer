#!/usr/bin/env bash
# Zeichnet Bearbeiten und Vorschau mit OpenGL ES 3.0 wie auf dem Gerät und prüft, dass die Vorschau Druckwege zeigt.
# Bilder (.rgba, 900x900) landen in MS_SHOTS. MS_FILES: eigene 3MF, sonst Testmodell mit drei Platten.
# Aufruf: wsl -u dado-build bash app/check-preview.sh
set -euo pipefail
MS_DATA_DIR="$(mktemp -d)"
trap 'rm -rf "$MS_DATA_DIR"' EXIT
export EGL_PLATFORM=surfaceless MESA_GLES_VERSION_OVERRIDE=3.0 MS_SHOTS="${MS_SHOTS:-/tmp}"
export MS_DATA_DIR MS_BODY=preview-core-body.swift MS_START="        // 2. H2D + PLA"
bash "$(dirname "${BASH_SOURCE[0]}")/check-editor.sh"
