#!/usr/bin/env bash
# Stellt die App-Ressourcen (Profile, Texte DE/EN, Shader ES, info/nozzle_info.json) zusammen.
# Aufruf: bash engine/pack-resources.sh [ZIELORDNER] [--all-vendors]
# Standardmaessig werden alle System-Profile (BBL + OrcaFilamentLibrary + weitere Hersteller) bzw.
# bei Bedarf nur eine Auswahl gepackt. Hier: alle noetigen Laufzeitdaten ohne Desktop-WebView/HMS/Icon.icns.
set -euo pipefail

ORCA_SRC="${ORCA_SRC:-${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}/src/orcaslicer-src}"
OUT="${1:-${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}/dist/resources}"
MODE="${2:-}"

echo ">>> Erzeuge App-Ressourcen in: $OUT"
rm -rf "$OUT"
mkdir -p "$OUT/i18n/de" "$OUT/i18n/en" "$OUT/shaders" "$OUT/info"

# 1. info/ (inkl. nozzle_info.json, filament_info.json, nozzle_incompatibles.json, legacy_compatible_printers.json)
cp -r "$ORCA_SRC/resources/info/"* "$OUT/info/"

# 2. Shader (OpenGL ES 3 fuer iOS/Android)
cp -r "$ORCA_SRC/resources/shaders/ES" "$OUT/shaders/ES"

# 3. Uebersetzungen (Deutsch + Englisch)
cp "$ORCA_SRC/localization/i18n/de/OrcaSlicer_de.po" "$OUT/i18n/de/"
cp "$ORCA_SRC/localization/i18n/en/OrcaSlicer_en.po" "$OUT/i18n/en/"

# 4. Optionale aber wichtige Laufzeitdaten (Druckbetten, Filament-Mischtabellen, Flush, Fonts, Zertifikate)
for d in data filament_mixing flush printers cert profiles_template calib handy_models; do
  if [ -d "$ORCA_SRC/resources/$d" ]; then
    cp -r "$ORCA_SRC/resources/$d" "$OUT/$d"
  fi
done
# Ohne diese Modelle erstellt Orca Kalibrierungen ohne Fehlermeldung als leeres Projekt.
[ -f "$OUT/calib/temperature_tower/temperature_tower.drc" ] || { echo "FEHLER: Kalibriermodelle fehlen in $OUT/calib"; exit 1; }

# 5. Profile (Standard: alle Herstellerprofile ausser unnoetigen Vorschaubildern; mit --bbl-only nur BBL + OrcaFilamentLibrary)
mkdir -p "$OUT/profiles"
if [ "$MODE" = "--bbl-only" ]; then
  for v in BBL OrcaFilamentLibrary Custom; do
    if [ -d "$ORCA_SRC/resources/profiles/$v" ]; then
      cp -r "$ORCA_SRC/resources/profiles/$v" "$OUT/profiles/$v"
    fi
    if [ -f "$ORCA_SRC/resources/profiles/${v}.json" ]; then
      cp "$ORCA_SRC/resources/profiles/${v}.json" "$OUT/profiles/"
    fi
  done
else
  cp -r "$ORCA_SRC/resources/profiles/"* "$OUT/profiles/"
fi

# 6. Kompakte Basis-Schriftart (HarmonyOS / Noto falls vorhanden) fuer ImGui-Overlays
if [ -d "$ORCA_SRC/resources/fonts" ]; then
  mkdir -p "$OUT/fonts"
  find "$ORCA_SRC/resources/fonts" -maxdepth 1 -type f \( -name '*.ttf' -o -name '*.otf' \) -exec cp {} "$OUT/fonts/" \;
fi

# 7. Basis-Texturen (nur notwendige, keine riesigen Desktop-Web-Assets/HMS)
if [ -d "$ORCA_SRC/resources/images" ]; then
  mkdir -p "$OUT/images"
  find "$ORCA_SRC/resources/images" -maxdepth 1 -type f \( -name '*.png' -o -name '*.svg' \) -exec cp {} "$OUT/images/" \;
fi

echo "=== RESSOURCEN-GROESSE ==="
du -sh "$OUT"
du -sh "$OUT/"* | sort -h
test -f "$OUT/info/nozzle_info.json" && echo "OK: info/nozzle_info.json vorhanden"
test -f "$OUT/i18n/de/OrcaSlicer_de.po" && echo "OK: i18n/de/OrcaSlicer_de.po vorhanden"
test -f "$OUT/i18n/en/OrcaSlicer_en.po" && echo "OK: i18n/en/OrcaSlicer_en.po vorhanden"
test -f "$OUT/shaders/ES/phong.fs" && echo "OK: shaders/ES vorhanden"
test -f "$OUT/profiles/BBL/machine/Bambu Lab H2D 0.4 nozzle.json" && echo "OK: H2D 0.4 nozzle Profil vorhanden"
