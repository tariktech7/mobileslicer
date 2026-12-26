#!/usr/bin/env python3
"""Kopiert mobile/core/src/*.{cpp,hpp} in einen Staging-Ordner und wendet
engine/patches/ms-core-*.patch sauber darauf an, ohne Upstream zu veraendern.
Nur geaenderte Dateien werden ueberschrieben, damit Ninja inkrementell baut."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


def main() -> None:
    if len(sys.argv) != 4:
        print("Usage: apply_core_patches.py <upstream_mobile_core_src> <patches_dir> <out_staged_dir>")
        sys.exit(2)

    upstream = Path(sys.argv[1])
    patches_dir = Path(sys.argv[2])
    out_dir = Path(sys.argv[3])

    if not upstream.is_dir():
        print(f"FEHLER: Upstream-Ordner fehlt: {upstream}", file=sys.stderr)
        sys.exit(1)

    patches = sorted(patches_dir.glob("ms-core-*.patch")) if patches_dir.is_dir() else []
    out_dir.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="ms-core-patch-") as tmp:
        work = Path(tmp)
        for src in sorted(upstream.iterdir()):
            # Host.hpp kommt von CMake. Hier kopiert, bekaeme es bei jedem Lauf ein neues Datum und
            # rund 50 Dateien wuerden unnoetig neu gebaut.
            if src.name != "Host.hpp" and src.suffix in (".cpp", ".hpp") and src.is_file():
                # Normiere CRLF -> LF, damit Unified-Diffs sauber greifen
                data = src.read_bytes().replace(b"\r\n", b"\n")
                (work / src.name).write_bytes(data)

        for p in patches:
            print(f"Applying core patch: {p.name}")
            res = subprocess.run(
                ["patch", "-p1", "--batch", "--forward", "-i", str(p)],
                cwd=work,
                capture_output=True,
                text=True,
            )
            if res.returncode != 0:
                print(res.stdout, file=sys.stderr)
                print(res.stderr, file=sys.stderr)
                print(f"FEHLER: Patch fehlgeschlagen: {p}", file=sys.stderr)
                sys.exit(res.returncode)

        # Nur geaenderte Dateien nach out_dir kopieren (Timestamps unberuehrter Dateien erhalten)
        kept = set()
        updated = 0
        for staged in sorted(work.iterdir()):
            if not staged.is_file():
                continue
            kept.add(staged.name)
            dest = out_dir / staged.name
            new_bytes = staged.read_bytes()
            if not dest.exists() or dest.read_bytes() != new_bytes:
                dest.write_bytes(new_bytes)
                updated += 1

        # Entfernte Dateien bereinigen (Host.hpp wird von CMakeLists bereitgestellt, hier behalten)
        for existing in list(out_dir.iterdir()):
            if existing.is_file() and existing.name not in kept and existing.name != "Host.hpp":
                existing.unlink()

        print(f"Staged mobile/core/src -> {out_dir} ({len(kept)} Dateien, {len(patches)} Patches, {updated} aktualisiert)")


if __name__ == "__main__":
    main()
