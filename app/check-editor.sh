#!/usr/bin/env bash
# Prüft die Bearbeiten-Befehle gegen den echten Kern unter Linux. Nutzt das Gerüst aus check-core.sh
# und ersetzt darin die Prüfschritte durch Tests/editor-core-body.swift.
# Aufruf: bash app/check-editor.sh
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export MS_OUT="${MS_OUT:-$HOME/.cache/mobileslicer-kern}"
mkdir -p "$MS_OUT"
BODY="${MS_BODY:-editor-core-body.swift}"
START="${MS_START:-        // 3. Alle 374}"
GEN="$MS_OUT/check-editor.generated.sh"
python3 - "$DIR" "$GEN" "$BODY" "$START" <<'PY'
import re, sys
folder, out, body_name, start_mark = sys.argv[1:]
text = open(f"{folder}/check-core.sh", encoding="utf-8").read()
body = open(f"{folder}/Tests/{body_name}", encoding="utf-8").read()
body = re.sub(r"^ *// INCLUDE (\S+)$", lambda m: open(f"{folder}/Tests/{m[1]}", encoding="utf-8").read(), body, flags=re.M)
def once(marker):
    assert text.count(marker) == 1, f"Marke in check-core.sh nicht eindeutig: {marker}"
    return text.index(marker)
start, end = once(start_mark), once('        step("CHECK_CORE_ALL_PASSED")')
text = text[:start] + body + text[end:]
stop = once('echo ">>> Starte CoreHarness ..."')
text = text[:stop] + 'timeout 110 "$HARNESS" "$DIST_RES" "${MS_DATA_DIR:-$DATA_DIR}" "$WORK_DIR/cube20.stl" "$WORK_DIR/e.gcode.3mf" "$WORK_DIR/e.3mf"\n'
text = text.replace('SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"', f'SCRIPT_DIR="{folder}"')
# Befehle melden sich beim Start selbst an. Ohne whole-archive lässt der Linker Dateien wie Arrange weg.
# ProcessRunner (Desktop, braucht wxTimer) benutzt der mobile Kern nicht.
core = '-Xlinker "$CORE_BUILD/liborcacore.a"'
once(core)
text = text.replace(core, '-Xlinker --whole-archive -Xlinker "$OUT/liborcacore-all.a" -Xlinker --no-whole-archive')
flags = "LINK_FLAGS=("
once(flags)
text = text.replace(flags, 'cp "$CORE_BUILD/liborcacore.a" "$OUT/liborcacore-all.a"\nar d "$OUT/liborcacore-all.a" ProcessRunner.cpp.o\n' + flags)
open(out, "w", encoding="utf-8", newline="\n").write(text)
PY
bash "$GEN"
