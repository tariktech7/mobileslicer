#!/usr/bin/env bash
# Prüft den allerersten Start wie auf dem Gerät: leerer Datenordner, kein Drucker vorgegeben.
# Aufruf: wsl -u dado-build bash app/check-first-run.sh
set -euo pipefail
MS_DATA_DIR="$(mktemp -d)"
trap 'rm -rf "$MS_DATA_DIR"' EXIT
export MS_DATA_DIR MS_BODY=first-run-core-body.swift MS_START="        // 2. H2D + PLA"
bash "$(dirname "${BASH_SOURCE[0]}")/check-editor.sh"
