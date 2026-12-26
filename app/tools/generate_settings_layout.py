#!/usr/bin/env python3
"""Generate the unique, ordered process settings from the pinned Orca Tab.cpp."""
import argparse
import collections
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile


APP = Path(__file__).resolve().parents[1]
OUT = APP / "Sources/EngineClient/Resources/ProcessLayout.json"
SOURCE_KEYS = APP / "Tests/EngineClientTests/Resources/ProcessSourceKeys.txt"
TAB_SHA = "9d67e7c0fba824e0232be59996780bc8101c170b"


def load_layout(orca, android):
    source = (orca / "src/slic3r/GUI/Tab.cpp").read_bytes().replace(b"\r\n", b"\n")
    oid = hashlib.sha1(f"blob {len(source)}\0".encode() + source).hexdigest()
    if oid != TAB_SHA:
        raise SystemExit(f"Tab.cpp has git blob {oid}, expected {TAB_SHA}")
    with tempfile.TemporaryDirectory() as temp:
        raw = Path(temp) / "settings.json"
        subprocess.run(
            [sys.executable, "-X", "utf8", str(android / "mobile/tools/gen_settings_layout.py"),
             str(orca), str(raw), str(android / "mobile/layout/layout_overrides.json")],
            check=True,
        )
        return json.loads(raw.read_text(encoding="utf-8"))["print"]


def source_keys(pages):
    for page in pages:
        for group in page["groups"]:
            for line in group["lines"]:
                if "expand" in line:
                    raise ValueError(f"Unresolved process layout list {line['expand']}")
                if "option" in line:
                    yield line["option"]
                for option in line.get("options", []):
                    yield option["key"]
                if "custom" in line:
                    yield line["custom"]


def normalize(pages, translations):
    keys = list(source_keys(pages))
    seen = set()
    normalized = []
    for page in pages:
        groups = []
        for group in page["groups"]:
            options = []
            for line in group["lines"]:
                entries = ([{"key": line["option"], **line}] if "option" in line else
                           line.get("options", []) + ([{"key": line["custom"], "custom": True}]
                                                      if "custom" in line else []))
                for entry in entries:
                    key = entry["key"]
                    if key in seen:
                        continue
                    seen.add(key)
                    options.append({"key": key, "custom": bool(entry.get("custom")),
                                    **({"index": entry["idx"]} if isinstance(entry.get("idx"), int) else {}),
                                    **({"readOnly": True} if entry.get("readonly") else {})})
            if options:
                title = group["title"]
                groups.append({"title": translations.get(title, title), "sourceTitle": title, "options": options})
        if groups:
            title = page["title"]
            normalized.append({"title": translations.get(title, title), "sourceTitle": title, "groups": groups})
    output_keys = [o["key"] for p in normalized for g in p["groups"] for o in g["options"]]
    if output_keys != list(dict.fromkeys(keys)):
        raise ValueError("The generated layout lost, duplicated or reordered a key")
    if len(keys) != len(output_keys):
        duplicates = [k for k, count in collections.Counter(keys).items() if count > 1]
        print(f"Used the first desktop position for duplicate keys: {', '.join(duplicates)}")
    return {"pages": normalized}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("orca", type=Path)
    parser.add_argument("--android", type=Path, default=APP.parent / ".ref/orcaslicer-android")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    pages = load_layout(args.orca.resolve(), args.android.resolve())
    translations = json.loads((APP / "tools/process_layout_de.json").read_text(encoding="utf-8"))
    data = json.dumps(normalize(pages, translations), ensure_ascii=False, indent=2) + "\n"
    keys = "\n".join(dict.fromkeys(source_keys(pages))) + "\n"
    for path, contents in ((OUT, data), (SOURCE_KEYS, keys)):
        if args.check:
            if contents != path.read_text(encoding="utf-8"):
                raise SystemExit(f"Generated file differs: {path.name}")
        else:
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(contents, encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
