#!/usr/bin/env python3
"""Sucht private Angaben und Schlüssel, bevor sie öffentlich werden. / Finds private data and keys before they get public.

  python tools/check_private.py [ORDNER]    alle Dateien, die Git kennt oder aufnehmen würde

Nennt nur Datei, Zeile und Art, nie den gefundenen Wert. Findet typische Muster, ersetzt nicht das Lesen des Diffs.
"""
import re, subprocess, sys
from pathlib import Path

PATTERNS = {
    "Schlüssel oder Token": rb"gh[posur]_\w{20,}|github_pat_\w{20,}|\bsk-[\w-]{20,}|\bAKIA[0-9A-Z]{16}\b|\bAIza[\w-]{35}|\bxox[abprs]-[\w-]{10,}"
                            rb"|\beyJ[\w-]{15,}\.[\w-]{10,}|BEGIN [A-Z ]*PRIVATE KEY",
    "Zugangsdaten": rb"(?i)(?:access_?code|password|passwd|api_?key|secret|token)[\"']?\s*(?::\s*String\s*)?[:=]\s*[\"'](?P<wert>[^\"'\s\\]{6,})[\"']",
    "Seriennummer eines Druckers": rb"\b(?:094|093|00M|03W|01P|01S|22E|039|030)[0-9A-Z]{12}\b",
    # Rundrufadressen (.255) stehen fest in OrcaSlicer.
    # Die vollständigen privaten Netzbereiche der Norm (RFC 1918) verraten nichts.
    "Adresse im Heimnetz": rb"\b(?!192\.168\.0\.0/16\b|10\.0\.0\.0/8\b|172\.16\.0\.0/12\b)(?:192\.168\.\d{1,3}|10\.\d{1,3}\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3})\.(?!255\b)\d{1,3}\b",
    "E-Mail-Adresse": rb"[\w.%+-]+@(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}\b",
    "Pfad mit Benutzername": rb"(?i)\b[A-Z]:[\\/]+Users[\\/]+\w+|/mnt/c/Users/\w+|(?<![\w.])/Users/\w+",
}
PATTERNS = {name: re.compile(pattern) for name, pattern in PATTERNS.items()}
# Klar erfundene Werte und Adressen, die niemandem gehören.
HARMLESS = re.compile(rb"(?i)invented|fictional|example|erfunden|beispiel|noreply|git@github\.com")
# Eigene Druckdateien, Signaturen und Bauergebnisse.
FILES = re.compile(r"(?i)(?:^|/)\.env(?:\.|$)|\.(?:3mf|stl|step|stp|obj|gcode|bgcode|p12|pfx|pem|key|cer|mobileprovision|keystore|jks|ipa|log)$")
IMAGES = re.compile(r"(?i)\.(?:png|jpe?g|heic|webp)$")
PHOTO_DATA = re.compile(rb"Exif\x00\x00|eXIf")


def findings(name, data):
    """(Zeile, Art) je Fund. Zeile 0: die Datei selbst."""
    if FILES.search(name):
        yield 0, "Dateityp gehört nicht ins Repository"
    if IMAGES.search(name):
        if PHOTO_DATA.search(data):
            yield 0, "Bild mit Aufnahmedaten (Ort, Gerät)"
        return
    for kind, pattern in PATTERNS.items():
        for hit in pattern.finditer(data):
            if not HARMLESS.search(hit[0]):
                yield data.count(b"\n", 0, hit.start()) + 1, kind


def check(root):
    listed = subprocess.run(["git", "ls-files", "-z", "--cached", "--others", "--exclude-standard"], cwd=root, check=True, capture_output=True)
    names = sorted({n for n in listed.stdout.decode("utf-8").split("\0") if n and (Path(root) / n).is_file()})
    return len(names), [(n, line, kind) for n in names for line, kind in findings(n, (Path(root) / n).read_bytes())]


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    count, found = check(sys.argv[1] if len(sys.argv) > 1 else ".")
    for name, line, kind in found:
        print(f"{name}:{line}: {kind}")
    if found:
        sys.exit(f"{len(found)} Funde. Nichts davon hochladen. / Do not publish.")
    print(f"{count} Dateien geprüft, nichts gefunden. / Nothing found.")
