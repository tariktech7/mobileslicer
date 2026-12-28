import Foundation

/// One Klipper configuration. Re-discover it on every new connection.
struct MoonrakerObjects: Sendable {
    private static func isSafeIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 64 && value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95
        }
    }

    private static func isGenericToolName(_ name: String) -> Bool {
        guard name.count >= 2, name.first == "T" || name.first == "t" else { return false }
        return name.dropFirst().utf8.allSatisfy { (48...57).contains($0) }
    }

    private static func parseExtruderID(_ name: String) -> Int? {
        if name == "extruder" { return 0 }
        guard name.hasPrefix("extruder") else { return nil }
        let suffix = name.dropFirst(8)
        guard !suffix.isEmpty, suffix.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return Int(suffix)
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        let value = raw as? Double ?? (raw as? Int).map(Double.init) ?? (raw as? String).flatMap(Double.init)
        guard let value, value.isFinite else { return nil }
        return value
    }

    private static func intValue(_ raw: Any?) -> Int? {
        (raw as? Int) ?? (raw as? Double).flatMap { $0.isFinite ? Int(exactly: $0.rounded()) : nil } ?? (raw as? String).flatMap(Int.init)
    }

    private struct Lamp: Sendable {
        let object: String
        let name: String
        let preferred: Bool
        var pinScale = 1.0
        var white = false

        init?(_ object: String) {
            let parts = object.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, ["output_pin", "led", "neopixel", "dotstar"].contains(String(parts[0])) else {
                return nil
            }
            // This identifier will be interpolated into a single G-code argument.
            let name = String(parts[1])
            guard name.utf8.allSatisfy({
                (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) ||
                    $0 == 95 || $0 == 45 || $0 == 46
            }) else { return nil }
            let lower = name.lowercased()
            guard lower.contains("light") || lower.contains("led") || lower.contains("lamp") else { return nil }
            self.object = object
            self.name = name
            preferred = lower.contains("case") || lower.contains("chamber")
        }

        var isPin: Bool { object.hasPrefix("output_pin ") }

        func state(_ status: [String: Any]) -> Bool? {
            guard let value = status[object] as? [String: Any] else { return nil }
            if isPin { return (value["value"] as? Double).map { $0 > 0 } }
            guard let colors = value["color_data"] as? [[Double]], !colors.isEmpty else { return nil }
            return colors.contains { $0.contains { $0 > 0 } }
        }

        func script(_ on: Bool) -> String {
            if isPin {
                let value = on ? (pinScale == 1 ? "1" : String(pinScale)) : "0"
                return "SET_PIN PIN=\(name) VALUE=\(value)"
            }
            let value = on ? 1 : 0
            let channels = white ? "RED=0 GREEN=0 BLUE=0 WHITE=\(value)" : "RED=\(value) GREEN=\(value) BLUE=\(value)"
            return "SET_LED LED=\(name) \(channels) SYNC=0"
        }
    }

    private enum FanTarget: Sendable {
        case defaultFan
        case generic(name: String, object: String)
    }

    private struct ToolEntry: Sendable {
        let id: Int
        let customName: String?
        let heater: String
        let fan: FanTarget?
    }

    private let availableNames: Set<String>
    private let objects: [String]
    let hasQidi: Bool
    let hasSnapmaker: Bool
    var dictionary: HostFilaments.QidiDictionary?
    var lanes: [PrinterSlot] = []
    var nextFilamentRead = Date.distantPast
    private let chamber: String?
    private var lamp: Lamp?
    private var needsSettings: Bool
    private var nozzleMaximums: [String: Double] = [:]
    private var nozzleDiameters: [String: Double] = [:]
    private var bedMaximum: Double?
    private let discoveredExtruders: [String]
    private let toolObjects: [String]
    private let hasToolchanger: Bool
    private var toolsByID: [Int: ToolEntry] = [:]
    private var fansByID: [Int: FanTarget] = [:]
    private var dynamicObjects: Set<String> = []

    init(_ list: [String]) throws {
        let names = Set(list)
        availableNames = names
        hasQidi = names.contains("save_variables") && names.contains("box_stepper slot0")
        hasSnapmaker = names.contains("print_task_config")
        discoveredExtruders = list
            .compactMap { name -> (Int, String)? in
                guard let id = Self.parseExtruderID(name), Self.isSafeIdentifier(name) else { return nil }
                return (id, name)
            }
            .sorted { $0.0 < $1.0 }
            .map(\.1)
        hasToolchanger = names.contains("toolchanger")
        toolObjects = list.filter { object in
            guard object.hasPrefix("tool ") else { return false }
            let suffix = String(object.dropFirst(5))
            return Self.isSafeIdentifier(suffix)
        }.sorted()

        var selected = ["print_stats", "virtual_sdcard", "heater_bed", "fan", "gcode_move", "toolhead"]
            .filter { names.contains($0) }
        selected.append(contentsOf: discoveredExtruders)
        if hasToolchanger { selected.append("toolchanger") }
        selected.append(contentsOf: toolObjects)
        if hasToolchanger || !toolObjects.isEmpty {
            let genericFans = list.filter { object in
                guard object.hasPrefix("fan_generic ") else { return false }
                return Self.isSafeIdentifier(String(object.dropFirst(12)))
            }.sorted()
            selected.append(contentsOf: genericFans)
        }
        chamber = list.first {
            ($0.hasPrefix("temperature_sensor ") || $0.hasPrefix("heater_generic ")) &&
                $0.lowercased().contains("chamber")
        }
        let lights = list.compactMap(Lamp.init)
        lamp = lights.first(where: { $0.preferred }) ?? lights.first
        if let chamber { selected.append(chamber) }
        if let lamp { selected.append(lamp.object) }
        if names.contains("mmu") { selected.append("mmu") }
        if hasSnapmaker {
            selected.append("print_task_config")
            if names.contains("filament_detect") { selected.append("filament_detect") }
        }
        if hasQidi {
            selected.append("save_variables")
            for i in 0..<16 where names.contains("box_stepper slot\(i)") { selected.append("box_stepper slot\(i)") }
        }
        var seen = Set<String>()
        selected = selected.filter { seen.insert($0).inserted }
        guard !selected.isEmpty else { throw PrinterConnectionError.invalidResponse }
        objects = selected
        needsSettings = names.contains("configfile")
    }

    var query: [URLQueryItem] {
        var all = objects
        for extra in dynamicObjects.sorted() where !all.contains(extra) {
            all.append(extra)
        }
        var items = all.map { name in
            let field: String? = name == "save_variables" ? "variables" :
                (name.hasPrefix("box_stepper slot") ? "runout_button" : nil)
            return URLQueryItem(name: name, value: field)
        }
        if needsSettings { items.append(URLQueryItem(name: "configfile", value: "settings")) }
        return items
    }

    func nozzleMaximum(forTool id: Int) -> Double? {
        guard let tool = toolsByID[id] else {
            return id == 0 ? nozzleMaximums["extruder"] : nil
        }
        return nozzleMaximums[tool.heater]
    }

    private func parseFanTarget(_ raw: String?) -> FanTarget? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "fan", availableNames.contains("fan") {
            return .defaultFan
        }
        if trimmed.hasPrefix("fan_generic ") {
            let name = String(trimmed.dropFirst(12))
            if Self.isSafeIdentifier(name), availableNames.contains(trimmed) {
                return .generic(name: name, object: trimmed)
            }
            return nil
        }
        let prefixed = "fan_generic \(trimmed)"
        if Self.isSafeIdentifier(trimmed), availableNames.contains(prefixed) {
            return .generic(name: trimmed, object: prefixed)
        }
        return nil
    }

    mutating func read(_ status: [String: Any], into snapshot: inout PrinterSnapshot) {
        if let config = status["print_task_config"] as? HostJSON {
            snapshot.slots = HostFilaments.snapmaker(config)
        } else if hasQidi {
            snapshot.slots = HostFilaments.qidi(status, dictionary: dictionary)
        } else if !lanes.isEmpty {
            snapshot.slots = lanes
        } else if let mmu = status["mmu"] as? HostJSON {
            snapshot.slots = HostFilaments.happyHare(mmu)
        }

        if needsSettings, let config = status["configfile"] as? [String: Any],
           let settings = config["settings"] as? [String: Any] {
            func positive(_ section: String, _ key: String) -> Double? {
                guard let value = Self.doubleValue((settings[section] as? [String: Any])?[key]),
                      value > 0 else { return nil }
                return value
            }
            for (section, rawSection) in settings {
                guard let dict = rawSection as? [String: Any] else { continue }
                if let maxTemp = Self.doubleValue(dict["max_temp"]), maxTemp >= 0, maxTemp <= 600 {
                    nozzleMaximums[section] = maxTemp
                }
                if let diameter = Self.doubleValue(dict["nozzle_diameter"]), diameter > 0, diameter <= 5 {
                    nozzleDiameters[section] = diameter
                }
            }
            if let limit = Self.doubleValue((settings["heater_bed"] as? [String: Any])?["max_temp"]), limit >= 0 {
                bedMaximum = limit
            }
            if var light = lamp, let section = settings[light.object] as? [String: Any] {
                light.pinScale = positive(light.object, "scale") ?? 1
                let orders = (section["color_order"] as? [String]) ?? [section["color_order"] as? String ?? ""]
                light.white = (section["white_pin"] as? String)?.isEmpty == false ||
                    orders.contains { $0.uppercased().contains("W") }
                lamp = light
            }
            needsSettings = false
        }

        if objects.contains("print_stats"), let stats = status["print_stats"] as? [String: Any] {
            snapshot.controls.insert(.job)
            let info = stats["info"] as? [String: Any]
            snapshot.currentLayer = info?["current_layer"] as? Int
            snapshot.totalLayers = info?["total_layer"] as? Int
        }

        // Discover tools: prefer viesturz/klipper-toolchanger `tool <Name>` objects when present.
        let toolchangerStatus = status["toolchanger"] as? [String: Any]
        let toolchangerActiveNumber = Self.intValue(toolchangerStatus?["tool_number"])
        let activeExtruderName = (status["toolhead"] as? [String: Any])?["extruder"] as? String

        var resolvedTools: [Int: ToolEntry] = [:]
        var activeToolID: Int?

        if !toolObjects.isEmpty {
            let toolNumbers = (toolchangerStatus?["tool_numbers"] as? [Any])?.compactMap(Self.intValue) ?? []
            for (fallbackIndex, object) in toolObjects.enumerated() {
                guard let info = status[object] as? [String: Any] else { continue }
                let objectSuffix = String(object.dropFirst(5))
                let rawNumber = Self.intValue(info["tool_number"]) ?? (toolNumbers.indices.contains(fallbackIndex) ? toolNumbers[fallbackIndex] : fallbackIndex)
                guard rawNumber >= 0, rawNumber < 64 else { continue }

                // Prefer `extruder`, then `heater` (validated safe identifier).
                let candidateHeater = (info["extruder"] as? String) ?? (info["heater"] as? String)
                guard let heaterName = candidateHeater?.trimmingCharacters(in: .whitespacesAndNewlines),
                      Self.isSafeIdentifier(heaterName),
                      availableNames.contains(heaterName) else { continue }
                dynamicObjects.insert(heaterName)

                let rawName = (info["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let label = (rawName?.isEmpty == false ? rawName : objectSuffix) ?? objectSuffix
                let customName = Self.isGenericToolName(label) ? nil : label

                let fanTarget = parseFanTarget(info["fan"] as? String)
                if case .generic(_, let fanObject) = fanTarget {
                    dynamicObjects.insert(fanObject)
                }

                let isActive = (info["active"] as? Bool == true) || (toolchangerActiveNumber == rawNumber)
                if isActive { activeToolID = rawNumber }

                resolvedTools[rawNumber] = ToolEntry(id: rawNumber, customName: customName, heater: heaterName, fan: fanTarget)
            }
        }

        if resolvedTools.isEmpty {
            for heaterName in discoveredExtruders {
                guard let id = Self.parseExtruderID(heaterName) else { continue }
                let isActive = activeExtruderName == heaterName || (activeExtruderName == nil && id == 0)
                if isActive { activeToolID = id }
                resolvedTools[id] = ToolEntry(id: id, customName: nil, heater: heaterName, fan: nil)
            }
        }

        toolsByID = resolvedTools

        let sortedTools = resolvedTools.values.sorted { $0.id < $1.id }
        if !sortedTools.isEmpty {
            let effectiveActiveID = activeToolID ?? sortedTools.first?.id
            snapshot.nozzleMaximums = [:]
            var builtTools: [PrinterTool] = []
            for entry in sortedTools {
                snapshot.nozzleMaximums[entry.id] = nozzleMaximum(forTool: entry.id)
                let heaterStatus = status[entry.heater] as? [String: Any]
                let temp = PrinterSnapshot.Temperature(
                    current: Self.doubleValue(heaterStatus?["temperature"]),
                    target: Self.doubleValue(heaterStatus?["target"])
                )
                let isActive = entry.id == effectiveActiveID
                builtTools.append(PrinterTool(
                    id: entry.id,
                    name: entry.customName,
                    temperature: temp,
                    diameter: nozzleDiameters[entry.heater],
                    active: isActive
                ))
                if isActive {
                    snapshot.nozzle = temp
                    snapshot.nozzleMaximum = nozzleMaximums[entry.heater]
                }
            }
            snapshot.tools = builtTools
            snapshot.controls.insert(.nozzle)
        } else if let ext = status["extruder"] as? [String: Any] {
            let temp = PrinterSnapshot.Temperature(
                current: Self.doubleValue(ext["temperature"]),
                target: Self.doubleValue(ext["target"])
            )
            snapshot.nozzle = temp
            snapshot.tools = [PrinterTool(id: 0, name: nil, temperature: temp, diameter: nozzleDiameters["extruder"], active: true)]
            snapshot.nozzleMaximum = nozzleMaximums["extruder"]
            snapshot.controls.insert(.nozzle)
        }

        if objects.contains("heater_bed"), status["heater_bed"] is [String: Any] {
            snapshot.bedMaximum = bedMaximum
            snapshot.controls.insert(.bed)
        }
        if let chamber, let sensor = status[chamber] as? [String: Any] {
            snapshot.chamber = .init(current: Self.doubleValue(sensor["temperature"]), target: Self.doubleValue(sensor["target"]))
        }

        // Fans: toolchanger part fans use their tool's id with no duplicate IDs.
        var builtFans: [PrinterFan] = []
        var newFanTargets: [Int: FanTarget] = [:]
        var usedFanIDs: Set<Int> = []
        var usesDefaultFan = false

        for entry in sortedTools {
            guard let target = entry.fan else { continue }
            let statusObject: String
            switch target {
            case .defaultFan:
                statusObject = "fan"
                usesDefaultFan = true
            case .generic(_, let object):
                statusObject = object
            }
            guard let fanStatus = status[statusObject] as? [String: Any],
                  let speed = Self.doubleValue(fanStatus["speed"]),
                  (0...1).contains(speed) else { continue }
            let percent = min(100, max(0, Int((speed * 100).rounded())))
            builtFans.append(PrinterFan(id: entry.id, kind: .part, percent: percent))
            newFanTargets[entry.id] = target
            usedFanIDs.insert(entry.id)
        }

        if !usesDefaultFan, objects.contains("fan"), let fan = status["fan"] as? [String: Any],
           let speed = Self.doubleValue(fan["speed"]), (0...1).contains(speed) {
            let reserved = toolObjects.isEmpty ? usedFanIDs : usedFanIDs.union(resolvedTools.keys)
            let fallbackID = reserved.contains(0) ? ((reserved.max() ?? 0) + 1) : 0
            let percent = min(100, max(0, Int((speed * 100).rounded())))
            builtFans.append(PrinterFan(id: fallbackID, kind: .part, percent: percent))
            newFanTargets[fallbackID] = .defaultFan
            usedFanIDs.insert(fallbackID)
        }

        fansByID = newFanTargets
        if !builtFans.isEmpty {
            snapshot.fans = builtFans.sorted { $0.id < $1.id }
            snapshot.controls.insert(.fan)
        }

        if objects.contains("gcode_move"), let move = status["gcode_move"] as? [String: Any] {
            snapshot.controls.insert(.speed)
            if let factor = Self.doubleValue(move["speed_factor"]), factor >= 0 {
                snapshot.speedPercent = Int(exactly: (factor * 100).rounded())
            }
        }
        if let on = lamp?.state(status) {
            snapshot.light = on
            snapshot.controls.insert(.light)
        }
    }

    func script(_ setting: PrinterSetting) throws -> String {
        switch setting {
        case .nozzle(let value, let id):
            let heater: String
            if let entry = toolsByID[id] {
                heater = entry.heater
            } else if id == 0, toolsByID.isEmpty, objects.contains("extruder") {
                heater = "extruder"
            } else {
                throw PrinterConnectionError.commandRejected
            }
            guard Self.isSafeIdentifier(heater) else { throw PrinterConnectionError.commandRejected }
            let limit = nozzleMaximums[heater] ?? 300
            guard value >= 0, Double(value) <= limit else { throw PrinterConnectionError.commandRejected }
            return "SET_HEATER_TEMPERATURE HEATER=\(heater) TARGET=\(value)"
        case .bed(let value):
            let limit = bedMaximum ?? 120
            guard value >= 0, Double(value) <= limit else { throw PrinterConnectionError.commandRejected }
            return "SET_HEATER_TEMPERATURE HEATER=heater_bed TARGET=\(value)"
        case .speed(let value):
            guard (10...300).contains(value) else { throw PrinterConnectionError.commandRejected }
            return "M220 S\(value)"
        case .fan(let value, let id):
            guard (0...100).contains(value) else { throw PrinterConnectionError.commandRejected }
            guard let target = fansByID[id] else { throw PrinterConnectionError.commandRejected }
            switch target {
            case .defaultFan:
                return value == 0 ? "M107" : "M106 S\((value * 255 + 50) / 100)"
            case .generic(let name, _):
                guard Self.isSafeIdentifier(name) else { throw PrinterConnectionError.commandRejected }
                let formatted = String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), Double(value) / 100.0)
                return "SET_FAN_SPEED FAN=\(name) SPEED=\(formatted)"
            }
        case .chamber:
            throw PrinterConnectionError.commandRejected
        case .light(let on):
            guard let lamp else { throw PrinterConnectionError.commandRejected }
            return lamp.script(on)
        }
    }
}
