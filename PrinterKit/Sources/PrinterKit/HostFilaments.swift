import Foundation

/// Only explicitly reported absence means an empty slot. Missing sensors stay unknown.
enum HostFilaments {
    private static func label(_ raw: Any?) -> String? {
        guard let value = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty, value.utf8.count <= 128,
              value.rangeOfCharacter(from: .controlCharacters) == nil,
              !["NONE", "UNKNOWN", "N/A"].contains(value.uppercased()) else { return nil }
        return value
    }

    private static func color(_ raw: Any?, cfs: Bool = false) -> FilamentColor? {
        guard var value = label(raw) else { return nil }
        if value.hasPrefix("#") {
            value.removeFirst()
            if cfs && value.count == 7 { value.removeFirst() }
        }
        if value.hasPrefix("0x") { value.removeFirst(2) }
        return FilamentColor(hex: value.count == 6 ? value + "FF" : value)
    }

    static func lanes(_ json: HostJSON) -> [PrinterSlot] {
        guard let result = json["result"] as? HostJSON, let values = result["value"] as? HostJSON else { return [] }
        var slots = [Int: PrinterSlot]()
        for key in values.keys.sorted() {
            guard let lane = values[key] as? HostJSON, let index = HostClient.number(lane["lane"]),
                  (0..<256).contains(index) else { continue }
            let material = label(lane["material"])
            let loaded: Bool? = material != nil ? true : (lane["material"] as? String == "" ? false : nil)
            slots[index] = PrinterSlot(index: index, material: material, color: color(lane["color"]), loaded: loaded)
        }
        return slots.values.sorted { $0.index < $1.index }
    }

    private static func element(_ raw: Any?, _ index: Int) -> Any? {
        guard let list = raw as? [Any], list.indices.contains(index) else { return nil }
        return list[index]
    }

    static func happyHare(_ mmu: HostJSON) -> [PrinterSlot] {
        guard let count = mmu["num_gates"] as? Int, (1...256).contains(count) else { return [] }
        return (0..<count).map { index in
            let status = HostClient.number(element(mmu["gate_status"], index))
            let loaded: Bool? = status.flatMap { $0 < 0 ? nil : $0 > 0 }
            let material = label(element(mmu["gate_material"], index))
            let shade = color(element(mmu["gate_color"], index))
            return PrinterSlot(index: index, material: loaded == false ? nil : material,
                               color: loaded == false ? nil : shade, loaded: loaded,
                               active: mmu["gate"] as? Int == index)
        }
    }

    static func snapmaker(_ config: HostJSON) -> [PrinterSlot] {
        guard let exist = config["filament_exist"] as? [Any] else { return [] }
        return exist.indices.prefix(64).map { index in
            let loaded = exist[index] as? Bool
            var material = label(element(config["filament_type"], index))?.uppercased()
            let sub = label(element(config["filament_sub_type"], index))?.uppercased()
            switch sub {
            case "CF", "GF": material?.append("-" + (sub ?? ""))
            case "HS", "SNAPSPEED": material?.append(" HIGH SPEED")
            case "SILK", "WOOD", "MATTE", "MARBLE": material?.append(" " + (sub ?? ""))
            default: break
            }
            let shade = color(element(config["filament_color_rgba"], index))
            return PrinterSlot(index: index, material: loaded == false ? nil : material,
                               color: loaded == false ? nil : shade, loaded: loaded)
        }
    }

    struct QidiDictionary: Sendable {
        var colors: [Int: String] = [:]
        var materials: [Int: String] = [:]

        init(_ text: String) {
            var section = ""
            for row in text.split(whereSeparator: \.isNewline) {
                let line = row.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") {
                    section = String(line.dropFirst().dropLast())
                    continue
                }
                let pair = line.split(separator: "=", maxSplits: 1)
                guard pair.count == 2 else { continue }
                let key = pair[0].trimmingCharacters(in: .whitespaces)
                let value = pair[1].trimmingCharacters(in: .whitespaces)
                if section == "colordict", let id = Int(key) { colors[id] = value }
                if section.hasPrefix("fila"), key == "filament", let id = Int(section.dropFirst(4)) {
                    materials[id] = value
                }
            }
        }
    }

    static func qidi(_ status: HostJSON, dictionary: QidiDictionary?) -> [PrinterSlot] {
        guard let variables = (status["save_variables"] as? HostJSON)?["variables"] as? HostJSON else { return [] }
        let count = HostClient.number(variables["box_count"]) ?? 1
        guard (1...4).contains(count) else { return [] }
        return (0..<(count * 4)).map { i in
            let stepper = status["box_stepper slot\(i)"] as? HostJSON
            let button = HostClient.number(stepper?["runout_button"])
            let loaded: Bool? = button == 0 ? true : (button == 1 ? false : nil)
            let type = HostClient.number(variables["filament_slot\(i)"]).flatMap { dictionary?.materials[$0] }
            let shade = HostClient.number(variables["color_slot\(i)"]).flatMap { dictionary?.colors[$0] }
            var material = label(type)?.uppercased()
            if let raw = material {
                let types = ["PLA", "ABS", "PETG", "TPU", "ASA", "PA", "NYLON", "PC", "PVA"]
                if let match = types.first(where: { raw.contains($0) }) { material = match == "NYLON" ? "PA" : match }
            }
            return PrinterSlot(unit: i / 4, index: i % 4, material: loaded == false ? nil : material,
                               color: loaded == false ? nil : color(shade), loaded: loaded)
        }
    }

    static func creality(_ message: HostJSON) -> [PrinterSlot] {
        guard let info = message["boxsInfo"] as? HostJSON, let boxes = info["materialBoxs"] as? [HostJSON] else { return [] }
        var result: [PrinterSlot] = []
        let active = boxes.filter { $0["state"] as? Int == 1 && ($0["type"] as? Int ?? 0) == 0 }
        for (unit, box) in active.prefix(16).enumerated() {
            let entries = box["materials"] as? [HostJSON] ?? []
            for index in 0..<4 {
                let entry = entries.first { $0["id"] as? Int == index }
                let state = entry?["state"] as? Int
                let type = label(entry?["type"])
                let identified = type != nil || label(entry?["vendor"]) != nil
                let loaded: Bool? = state == 0 ? false : (identified && (state ?? 0) > 0 ? true : nil)
                result.append(PrinterSlot(unit: unit, index: index, material: loaded == false ? nil : type,
                                          color: loaded == false ? nil : color(entry?["color"], cfs: true),
                                          loaded: loaded))
            }
        }
        return result
    }
}
