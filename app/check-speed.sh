#!/usr/bin/env bash
# Misst, wie lange die 3D-Ansicht für ein Modell mit 500.000 Dreiecken braucht, einmal davon ausgewählt.
# Zeiten gelten für den Software-Renderer unter Linux, nur ihr Verhältnis zählt.
# Aufruf: bash app/check-speed.sh
set -euo pipefail
MS_DATA_DIR="$(mktemp -d)"
trap 'rm -rf "$MS_DATA_DIR"' EXIT
export EGL_PLATFORM=surfaceless MESA_GLES_VERSION_OVERRIDE=3.0 MS_SHOTS="${MS_SHOTS:-/tmp}"
export MS_DATA_DIR MS_BODY=speed-core-body.swift MS_START="        // 2. H2D + PLA"
bash "$(dirname "${BASH_SOURCE[0]}")/check-editor.sh"
