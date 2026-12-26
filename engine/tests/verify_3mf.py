#!/usr/bin/env python3
"""Prueft exportierte .gcode.3mf und Projekt-3MF Dateien aus core_smoke_test."""
import json
import re
import sys
import zipfile


def check_zip(path: str, label: str, expect_gcode: bool):
    print(f"=== PRUEFE {label}: {path} ===")
    with zipfile.ZipFile(path, "r") as zf:
        names = zf.namelist()
        bad = zf.testzip()
        if bad is not None:
            print(f"FEHLER: defekter ZIP-Eintrag {bad}")
            return False
        print(f"  ZIP OK ({len(names)} Eintraege)")
        for n in names:
            if any(k in n for k in ("plate_1.gcode", "project_settings.config", "slice_info.config", "plate_1.json", "model_settings.config")):
                print(f"  - {n} ({zf.getinfo(n).file_size} B)")

        printer = ""
        bed_type = ""
        nozzle_temp = ""
        bed_temp = ""
        filament_mm = 0.0
        filament_g = 0.0
        gcode_lines = 0
        g1_moves = 0

        if "Metadata/project_settings.config" in names:
            raw = zf.read("Metadata/project_settings.config").decode("utf-8", errors="replace")
            try:
                cfg = json.loads(raw)
                printer = str(cfg.get("printer_settings_id", cfg.get("printer_model", "")))
                bed_type = str(cfg.get("curr_bed_type", cfg.get("bed_type", "")))
                nozzle_temp = str(cfg.get("nozzle_temperature", cfg.get("nozzle_temperature_initial_layer", "")))
                bed_temp = str(cfg.get("textured_plate_temp", cfg.get("hot_plate_temp", "")))
            except Exception as ex:
                print(f"  WARN: project_settings.config JSON-Parse: {ex}")

        if "Metadata/slice_info.config" in names:
            sinfo = zf.read("Metadata/slice_info.config").decode("utf-8", errors="replace")
            m_g = re.search(r'used_g="([0-9.]+)"', sinfo)
            m_m = re.search(r'used_m="([0-9.]+)"', sinfo)
            if m_g:
                filament_g = float(m_g.group(1))
            if m_m:
                filament_mm = float(m_m.group(1)) * 1000.0
            print(f"  slice_info.config: used_g={filament_g:.2f} used_m={filament_mm/1000.0:.3f}")

        if "Metadata/plate_1.gcode" in names:
            gc = zf.read("Metadata/plate_1.gcode").decode("utf-8", errors="replace")
            lines = gc.splitlines()
            gcode_lines = len(lines)
            g1_moves = sum(1 for ln in lines if ln.startswith("G1 "))
            for ln in lines:
                if "filament used [mm] =" in ln:
                    vals = [float(x.strip()) for x in ln.split("=")[-1].split(",") if x.strip()]
                    filament_mm = max(filament_mm, sum(vals))
                elif "total filament used [g] =" in ln:
                    vals = [float(x.strip()) for x in ln.split("=")[-1].split(",") if x.strip()]
                    filament_g = max(filament_g, sum(vals))
                elif ln.startswith("; printer_settings_id =") and not printer:
                    printer = ln.split("=", 1)[-1].strip()
                elif ln.startswith("; curr_bed_type =") and not bed_type:
                    bed_type = ln.split("=", 1)[-1].strip()
                elif ln.startswith("; nozzle_temperature =") and not nozzle_temp:
                    nozzle_temp = ln.split("=", 1)[-1].strip()
                elif ln.startswith("; textured_plate_temp =") and not bed_temp:
                    bed_temp = ln.split("=", 1)[-1].strip()

        print(f"  Druckermodell : {printer or '(leer)'}")
        print(f"  Plattentyp    : {bed_type or '(leer)'}")
        print(f"  Duesentemp    : {nozzle_temp or '(leer)'}")
        print(f"  Betttemp      : {bed_temp or '(leer)'}")
        if expect_gcode:
            print(f"  G-Code        : {gcode_lines} Zeilen, {g1_moves} G1-Moves")
            print(f"  Filamentmenge : {filament_mm:.2f} mm / {filament_g:.2f} g")
            ok = (gcode_lines > 100 and g1_moves > 50 and filament_mm > 0.0 and "H2D" in printer)
            print(f"  ERGEBNIS      : {'PASS' if ok else 'FAIL'}")
            return ok
        else:
            has_model = any(n.endswith(".model") for n in names)
            print(f"  3D-Modell drin: {has_model}")
            ok = has_model and ("H2D" in printer)
            print(f"  ERGEBNIS      : {'PASS' if ok else 'FAIL'}")
            return ok


def main():
    if len(sys.argv) != 3:
        print("Usage: verify_3mf.py <plate.gcode.3mf> <project.3mf>")
        sys.exit(2)
    ok1 = check_zip(sys.argv[1], "GESLICETE .gcode.3mf", expect_gcode=True)
    ok2 = check_zip(sys.argv[2], "PROJEKT-3MF", expect_gcode=False)
    sys.exit(0 if (ok1 and ok2) else 1)


if __name__ == "__main__":
    main()
