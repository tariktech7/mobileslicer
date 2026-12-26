#!/usr/bin/env python3
"""Prueft Export-Matrix aus check-core.sh:
- G-Code filament_map, physical_extruder_map, Tool-Changes
- slice_info.config filament_maps, group_id, extruder_id, tray_info_idx (Bambu-ID)
- model_settings.config filament_map_mode, filament_maps, filament_volume_maps
- Metadata/plate_1.json (bbox_all, bbox_objects, filament_ids, filament_colors)
- project.3mf behaelt Orca-Filamentkennung (OFoiVqVM)
- Abgleich mit syncProject()-Ausgabe des CoreHarness
"""
import json
import sys
import xml.etree.ElementTree as ET
import zipfile


def parse_gcode_header(gc_text: str) -> dict:
    out = {}
    for line in gc_text.splitlines():
        if line.startswith("; ") and " = " in line:
            k, v = line[2:].split(" = ", 1)
            out[k.strip()] = v.strip()
    return out


def parse_slice_info(xml_bytes: bytes) -> dict:
    root = ET.fromstring(xml_bytes)
    plate = root.find("plate")
    meta = {m.attrib["key"]: m.attrib["value"] for m in plate.findall("metadata")}
    filaments = [f.attrib for f in plate.findall("filament")]
    nozzles = [n.attrib for n in plate.findall("nozzle")]
    return {"meta": meta, "filaments": filaments, "nozzles": nozzles}


def parse_model_plate_meta(xml_bytes: bytes) -> dict:
    root = ET.fromstring(xml_bytes)
    plate = root.find("plate")
    return {m.attrib["key"]: m.attrib["value"] for m in plate.findall("metadata")}


def fail(msg: str) -> None:
    print(f"FEHLER: {msg}", file=sys.stderr)
    sys.exit(1)


def check_case(case: dict) -> None:
    name = case["name"]
    path = case["path"]
    expect_fmap = case["expect_filament_map"]          # z.B. [2, 1]
    expect_sync_nozzles = case["expect_sync_nozzles"]  # z.B. [0, 1]
    expect_tray_id = case["expect_tray_id"]            # z.B. "GFA00"
    expect_used_slots = case["expect_used_slots"]      # z.B. [1, 2] (1-basiert in slice_info)
    actual_sync_nozzles = case["sync_nozzles"]
    actual_sync_diameters = case["sync_diameters"]
    expect_diameters = case["expect_diameters"]

    print(f"=== MATRIX-FALL: {name} ===")
    with zipfile.ZipFile(path, "r") as zf:
        bad = zf.testzip()
        if bad is not None:
            fail(f"{name}: defekter ZIP-Eintrag {bad}")
        names = set(zf.namelist())

        for req in ("Metadata/plate_1.gcode", "Metadata/slice_info.config",
                    "Metadata/model_settings.config", "Metadata/plate_1.json"):
            if req not in names:
                fail(f"{name}: {req} fehlt im Archiv")

        gc_hdr = parse_gcode_header(zf.read("Metadata/plate_1.gcode").decode("utf-8", errors="replace"))
        gc_fmap = [int(x.strip()) for x in gc_hdr["filament_map"].split(",") if x.strip()]
        gc_pem = [int(x.strip()) for x in gc_hdr.get("physical_extruder_map", "0").split(",") if x.strip()]
        gc_fnoz = gc_hdr.get("filament_nozzle_map", "")

        sinfo = parse_slice_info(zf.read("Metadata/slice_info.config"))
        si_fmap = [int(x) for x in sinfo["meta"].get("filament_maps", "").split() if x]

        ms_meta = parse_model_plate_meta(zf.read("Metadata/model_settings.config"))
        ms_fmap = [int(x) for x in ms_meta.get("filament_maps", "").split() if x]
        ms_mode = ms_meta.get("filament_map_mode", "")
        ms_vol = ms_meta.get("filament_volume_maps", "")

        pjson = json.loads(zf.read("Metadata/plate_1.json").decode("utf-8"))

        print(f"  G-Code filament_map     : {gc_fmap} | filament_nozzle_map={gc_fnoz} | physical_extruder_map={gc_pem}")
        print(f"  slice_info filament_maps: {si_fmap}")
        print(f"  model_settings          : mode={ms_mode!r} filament_maps={ms_fmap} filament_volume_maps={ms_vol!r}")
        print(f"  plate_1.json            : bbox_all={pjson.get('bbox_all')} objects={len(pjson.get('bbox_objects', []))} filament_ids={pjson.get('filament_ids')}")
        print(f"  syncProject nozzles     : {actual_sync_nozzles} | diameters={actual_sync_diameters}")

        # 1. G-Code, slice_info und model_settings muessen identisch sein
        if gc_fmap != si_fmap:
            fail(f"{name}: G-Code filament_map={gc_fmap} != slice_info filament_maps={si_fmap}")
        if expect_fmap is not None and gc_fmap != expect_fmap:
            fail(f"{name}: filament_map={gc_fmap} != erwartet {expect_fmap}")
        if ms_mode == "":
            fail(f"{name}: model_settings.config fehlt filament_map_mode")
        if ms_fmap != gc_fmap:
            fail(f"{name}: model_settings filament_maps={ms_fmap} != G-Code {gc_fmap}")
        if ms_mode in ("Auto For Flush", "Auto For Match") and ms_vol == "":
            fail(f"{name}: model_settings.config fehlt filament_volume_maps im Auto-Modus ({ms_mode})")

        # 2. Bambu filament_id (tray_info_idx), group_id und extruder_id pruefen
        used_ids = [int(f["id"]) for f in sinfo["filaments"]]
        for sid in expect_used_slots:
            if sid not in used_ids:
                fail(f"{name}: erwartetes Filament id={sid} fehlt in slice_info.config (vorhanden: {used_ids})")

        nozzle_by_group = {int(n["id"]): int(n["extruder_id"]) for n in sinfo["nozzles"]}
        for f in sinfo["filaments"]:
            fid = int(f["id"])
            tray = f.get("tray_info_idx", "")
            gid = int(f["group_id"])
            expected_orca_ext = gc_fmap[fid - 1]
            if tray != expect_tray_id:
                fail(f"{name}: Filament id={fid} hat tray_info_idx={tray!r}, erwartet {expect_tray_id!r}")
            if gid != expected_orca_ext - 1:
                fail(f"{name}: Filament id={fid} hat group_id={gid}, erwartet {expected_orca_ext - 1}")
            if gid not in nozzle_by_group or nozzle_by_group[gid] != expected_orca_ext:
                fail(f"{name}: <nozzle> fuer group_id={gid} fehlt oder extruder_id != {expected_orca_ext} ({nozzle_by_group})")
            print(f"  Filament id={fid}: tray={tray} group_id={gid} extruder_id={nozzle_by_group[gid]}")

        # 3. Sync-Uebereinstimmung
        if actual_sync_nozzles != expect_sync_nozzles:
            fail(f"{name}: syncProject nozzles={actual_sync_nozzles} != erwartet {expect_sync_nozzles}")
        for idx, orca_ext in enumerate(gc_fmap):
            expected_phys = gc_pem[orca_ext - 1] if (orca_ext - 1) < len(gc_pem) else (orca_ext - 1)
            if idx < len(actual_sync_nozzles) and actual_sync_nozzles[idx] != expected_phys:
                fail(f"{name}: Slot {idx} Sync={actual_sync_nozzles[idx]} != physical_extruder_map[{orca_ext - 1}]={expected_phys}")
        if actual_sync_diameters != expect_diameters:
            fail(f"{name}: syncProject diameters={actual_sync_diameters} != erwartet {expect_diameters}")

        # 4. plate_1.json Plausibilitaet
        if not pjson.get("bbox_objects") or len(pjson.get("bbox_all", [])) != 4:
            fail(f"{name}: plate_1.json unvollstaendig: {pjson}")

        print(f"  ERGEBNIS: PASS")


def main() -> None:
    if len(sys.argv) != 3:
        print("Usage: verify_print_matrix.py <manifest.json> <project.3mf>")
        sys.exit(2)

    cases = json.loads(open(sys.argv[1], encoding="utf-8").read())
    for c in cases:
        check_case(c)

    # Projekt-3MF muss Orca-Kennungen behalten
    proj_path = sys.argv[2]
    print(f"=== PROJEKT-3MF KENNNUNGEN: {proj_path} ===")
    with zipfile.ZipFile(proj_path, "r") as zf:
        cfg = json.loads(zf.read("Metadata/project_settings.config").decode("utf-8"))
        fids = cfg.get("filament_ids", [])
        print(f"  project.3mf filament_ids: {fids}")
        if not fids or not any(x == "OFoiVqVM" for x in fids):
            fail(f"project.3mf hat keine Orca-ID OFoiVqVM mehr: {fids}")
    print("  ERGEBNIS: PASS")
    print(f"VERIFY_PRINT_MATRIX_ALL_PASSED ({len(cases)} Faelle)")


if __name__ == "__main__":
    main()
