#!/usr/bin/env python3
"""Veröffentlicht eine Version über GitHub, damit AltStore und SideStore sie als Update anbieten.

  python tools/release.py IPA --notiz "Was ist neu"               nur lokal vorbereiten und prüfen
  python tools/release.py IPA --notiz-datei build/notiz.txt       Versionshinweise aus UTF-8-Datei
  python tools/release.py IPA --notiz "Was ist neu" --hochladen   danach wirklich veröffentlichen
  python tools/release.py [--hochladen]                           nur Startseite (tools/github) und Regeln

Öffentlich wird nur eine Kopie der Ordner in PUBLIC, nie dieses Projekt mit seinem Verlauf und den Notizen.
Hochladen nur nach Tariks Ja.
"""
import argparse, datetime, functools, io, json, plistlib, re, shutil, subprocess, sys, tarfile, zipfile
from pathlib import Path

import check_private

sys.stdout.reconfigure(encoding="utf-8")
ROOT = Path(__file__).resolve().parent.parent
MAIN = Path(subprocess.check_output(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"], cwd=ROOT, text=True).strip()).parent
OUT = MAIN / "build" / "github"
OWNER, REPO = "tariktech7", "mobileslicer"
RAW = f"https://raw.githubusercontent.com/{OWNER}/{REPO}/main"
PUBLIC = ["app", "PrinterKit", "engine", "LICENSE", "THIRD_PARTY.md", "CLAUDE.md", "CONTRIBUTING.md", "BUILDING.md",
          "tools/release.py", "tools/check_private.py", ".github"]
RULES = PUBLIC[-7:]  # erscheinen auch ohne neue App-Version
BUNDLE_ID = "com.dadoit.mobileslicer"
# Persönliche Angaben und Geheimnisse, die nie öffentlich werden dürfen.
# Rundrufadressen (.255) stehen fest in OrcaSlicer.
# Die vollständigen privaten Netzbereiche der Norm (RFC 1918) verraten nichts.
FORBIDDEN = re.compile(
    rb"\b(?:094|093|00M|03W|01P|01S|22E|039|030)[0-9A-Z]{12}\b|192\.168\.(?!0\.0/16\b)\d+\.(?!255\b)\d+|Users[\\/]+Tarik|WorkBuddy"
    rb"|gh[posu]_[A-Za-z0-9]{20,}|BEGIN [A-Z ]*PRIVATE KEY|[A-Za-z0-9._-]+@gmail\.com")


def run(*args, cwd=None):
    return subprocess.run(args, cwd=cwd, check=True, capture_output=True, text=True, encoding="utf-8").stdout.strip()


def stop(text):
    sys.exit(f"FEHLER: {text}")


def release_note(text, file):
    if file is not None:
        try:
            text = file.read_text(encoding="utf-8-sig")
        except (OSError, UnicodeError):
            stop("Notizdatei nicht lesbar. Bitte eine UTF-8-Textdatei angeben.")
    note = (text or "").strip()
    if not note:
        stop("Die Versionshinweise fehlen.")
    if "\n" not in note and re.search(r"^(?:[A-Za-z]:[\\/]|[\\/]|\.{1,2}[\\/])|\.(?:txt|md)$", note, re.I):
        stop("Die Versionshinweise sehen wie ein Pfad aus. Für Dateien --notiz-datei verwenden.")
    return note


def check_ipa(path):
    with zipfile.ZipFile(path) as z:
        if z.testzip():
            stop("IPA ist beschädigt")
        info = plistlib.loads(z.read("Payload/MobileSlicer.app/Info.plist"))
        for name in z.namelist():
            if "/OrcaResources/" in name:
                continue  # unveränderte Dateien von OrcaSlicer
            if hit := FORBIDDEN.search(z.read(name)):
                stop(f"{name} in der IPA enthält eine persönliche Angabe an Stelle {hit.start()}")
    if info["CFBundleIdentifier"] != BUNDLE_ID:
        stop("falsche App-Kennung")
    source = plistlib.loads((ROOT / "app/Info.plist").read_bytes())
    for key in ("CFBundleShortVersionString", "CFBundleVersion"):
        if info[key] != source[key]:
            stop(f"IPA hat {key} {info[key]}, das Projekt {source[key]}. Erst neu bauen.")
    return info


def export_sources(names=PUBLIC):
    if run("git", "status", "--porcelain", cwd=ROOT):
        stop("Es gibt nicht committete Änderungen")
    if not (OUT / ".git").exists():
        if OUT.exists():
            stop(f"{OUT} ist kein Git-Ordner")
        OUT.mkdir(parents=True)
        run("git", "init", "-b", "main", cwd=OUT)
        user = json.loads(run("gh", "api", "user"))
        run("git", "config", "user.name", user["login"], cwd=OUT)
        run("git", "config", "user.email", f"{user['id']}+{user['login']}@users.noreply.github.com", cwd=OUT)
        run("git", "config", "core.autocrlf", "false", cwd=OUT)
    for name in names:
        target = OUT / name
        shutil.rmtree(target) if target.is_dir() else target.unlink(missing_ok=True)
    data = subprocess.check_output(["git", "-c", "core.autocrlf=false", "archive", "HEAD", *names], cwd=ROOT)
    with tarfile.open(fileobj=io.BytesIO(data)) as tar:
        tar.extractall(OUT, filter="data")


def write_readme():
    """Startseite auf GitHub aus tools/github: README.md und die Bilder, die sie unter docs/ erwartet."""
    page = ROOT / "tools" / "github"
    (OUT / "README.md").write_text((page / "README.md").read_text(encoding="utf-8"), encoding="utf-8", newline="\n")
    docs = OUT / "docs"
    shutil.rmtree(docs, ignore_errors=True)
    docs.mkdir()
    for image in page.glob("*.png"):
        shutil.copyfile(image, docs / image.name)


def write_pages(info, ipa, note):
    version, build = info["CFBundleShortVersionString"], info["CFBundleVersion"]
    path = OUT / "apps.json"
    old = json.loads(path.read_text(encoding="utf-8"))["apps"][0]["versions"] if path.exists() else []
    entry = {
        "version": version, "buildVersion": build, "date": datetime.date.today().isoformat(),
        "localizedDescription": note, "size": ipa.stat().st_size, "minOSVersion": info["MinimumOSVersion"],
        "downloadURL": f"https://github.com/{OWNER}/{REPO}/releases/download/v{version}/MobileSlicer.ipa",
    }
    # AltStore vergleicht die installierte Version mit dem ersten Eintrag.
    versions = [entry] + [v for v in old if v["version"] != version]
    icon = f"{RAW}/app/Icon/AppIcon.png"
    source = {
        "name": "MobileSlicer", "subtitle": "3D printing slicer for iPhone and iPad", "iconURL": icon,
        "website": f"https://github.com/{OWNER}/{REPO}", "tintColor": "#2EAD6B",
        "apps": [{
            "name": "MobileSlicer", "bundleIdentifier": BUNDLE_ID, "developerName": OWNER,
            "subtitle": "Slicer based on OrcaSlicer",
            "localizedDescription": "Early beta. Open STL and 3MF files, edit, slice and share or send the print file. "
                                    "Based on OrcaSlicer, not a product of Bambu Lab.",
            "iconURL": icon, "tintColor": "#2EAD6B", "category": "utilities", "versions": versions,
            # AltStore verweigert die Installation, wenn diese Liste nicht zur IPA passt.
            "appPermissions": {"entitlements": [],
                               "privacy": {k: v for k, v in info.items() if k.endswith("UsageDescription")}},
        }],
    }
    path.write_text(json.dumps(source, ensure_ascii=False, indent=2) + "\n", encoding="utf-8", newline="\n")
    write_readme()
    (OUT / ".gitignore").write_text(".build/\n__pycache__/\n*.ipa\n", encoding="utf-8", newline="\n")
    (OUT / ".gitattributes").write_text("* -text\n", encoding="utf-8", newline="\n")


def check_public():
    run("git", "add", "-A", cwd=OUT)
    names = run("git", "-c", "core.quotepath=false", "ls-files", cwd=OUT).splitlines()
    for name in names:
        if name == "tools/release.py":
            continue  # enthält die Suchmuster selbst
        data = (OUT / name).read_bytes()
        if hit := FORBIDDEN.search(data):
            stop(f"{name} enthält eine persönliche Angabe an Stelle {hit.start()}")
        if any(number in re.sub(rb"\W", b"", data) for number in company_numbers()):
            stop(f"{name} enthält eine Firmennummer")
    if found := check_private.check(OUT)[1]:
        stop("Private Angaben: " + ", ".join(f"{name}:{line} {kind}" for name, line, kind in found))
    return len(names)


@functools.cache
def company_numbers():
    """Firmennummern, die nur auf dem Rechner des Betreuers liegen."""
    path = Path.home() / ".ki" / "firmendaten.json"
    text = path.read_text(encoding="utf-8") if path.exists() else ""
    numbers = {re.sub(r"\D", "", n) for n in re.findall(r"\d[\d ./-]{7,}\d", text)}
    return [n.encode() for n in numbers if len(n) >= 9]


def check_unseen():
    """Bricht ab, wenn auf GitHub etwas liegt, das hier fehlt. Sonst ginge ein fremder Beitrag verloren."""
    if not (OUT / ".git").exists() or "origin" not in run("git", "remote", cwd=OUT).split():
        return
    run("git", "fetch", "origin", "main", cwd=OUT)
    if new := run("git", "log", "--format=%h %an: %s", "HEAD..FETCH_HEAD", cwd=OUT):
        stop(f"Auf GitHub liegen Commits, die hier fehlen. Erst ins Projekt übernehmen:\n{new}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("ipa", type=Path, nargs="?")
    notes = parser.add_mutually_exclusive_group()
    notes.add_argument("--notiz")
    notes.add_argument("--notiz-datei", type=Path)
    parser.add_argument("--hochladen", action="store_true")
    args = parser.parse_args()
    if args.hochladen:
        check_unseen()
    if not args.ipa:  # nur Startseite und Regeln, App und Version bleiben wie veröffentlicht
        export_sources(RULES)
        write_readme()
        print(f"Startseite vorbereitet, {check_public()} Dateien, keine persönlichen Angaben gefunden.")
        if args.hochladen:
            if run("git", "status", "--porcelain", cwd=OUT):
                run("git", "commit", "-m", "Startseite und Regeln", cwd=OUT)
            run("git", "push", "origin", "main", cwd=OUT)
        return
    note = release_note(args.notiz, args.notiz_datei)
    info = check_ipa(args.ipa)
    tag = f"v{info['CFBundleShortVersionString']}"
    export_sources()
    write_pages(info, args.ipa, note)
    count = check_public()
    if run("git", "status", "--porcelain", cwd=OUT):
        run("git", "commit", "-m", f"MobileSlicer {tag[1:]}", cwd=OUT)
    print(f"Vorbereitet: {tag}, {count} Dateien, keine persönlichen Angaben gefunden. Ordner: {OUT}")
    if not args.hochladen:
        return
    asset = OUT.parent / "MobileSlicer.ipa"
    shutil.copyfile(args.ipa, asset)
    if subprocess.run(["gh", "repo", "view", f"{OWNER}/{REPO}"], capture_output=True).returncode:
        run("gh", "repo", "create", f"{OWNER}/{REPO}", "--public", "--description", "3D printing slicer for iPhone and iPad, based on OrcaSlicer")
        run("git", "remote", "add", "origin", f"https://github.com/{OWNER}/{REPO}.git", cwd=OUT)
    # Erst Code und Datei, dann apps.json sichtbar: Der Tag geht zuerst hoch, main zuletzt.
    run("git", "tag", "-f", tag, cwd=OUT)
    run("git", "push", "origin", tag, cwd=OUT)
    run("gh", "release", "create", tag, str(asset), "--repo", f"{OWNER}/{REPO}", "--title", f"MobileSlicer {tag[1:]}", "--notes", note)
    run("git", "push", "-u", "origin", "main", cwd=OUT)
    asset.unlink()
    print(f"Veröffentlicht: https://github.com/{OWNER}/{REPO}\nQuelle für AltStore: {RAW}/apps.json")


if __name__ == "__main__":
    main()
