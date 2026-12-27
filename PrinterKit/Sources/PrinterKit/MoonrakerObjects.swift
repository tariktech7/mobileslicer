import Foundation

/// One Klipper configuration. Re-discover it on every new connection.
struct MoonrakerObjects: Sendable {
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

    private let objects: [String]
    private let chamber: String?
    private var lamp: Lamp?
    private var needsSettings: Bool
    private var nozzleMaximum: Double?
    private var bedMaximum: Double?

    init(_ list: [String]) throws {
        let names = Set(list)
        var selected = ["print_stats", "virtual_sdcard", "extruder", "heater_bed", "fan", "gcode_move"]
            .filter { names.contains($0) }
        chamber = list.first {
            ($0.hasPrefix("temperature_sensor ") || $0.hasPrefix("heater_generic ")) &&
                $0.lowercased().contains("chamber")
        }
        let lights = list.compactMap(Lamp.init)
        lamp = lights.first(where: { $0.preferred }) ?? lights.first
        if let chamber { selected.append(chamber) }
        if let lamp { selected.append(lamp.object) }
        guard !selected.isEmpty else { throw PrinterConnectionError.invalidResponse }
        objects = selected
        needsSettings = names.contains("configfile")
    }

    var query: [URLQueryItem] {
        var items = objects.map { URLQueryItem(name: $0, value: nil) }
        if needsSettings { items.append(URLQueryItem(name: "configfile", value: "settings")) }
        return items
    }

    mutating func read(_ status: [String: Any], into snapshot: inout PrinterSnapshot) {
        if needsSettings, let config = status["configfile"] as? [String: Any],
           let settings = config["settings"] as? [String: Any] {
            func positive(_ section: String, _ key: String) -> Double? {
                let raw = (settings[section] as? [String: Any])?[key]
                guard let value = raw as? Double ?? (raw as? String).flatMap(Double.init),
                      value.isFinite, value > 0 else { return nil }
                return value
            }
            nozzleMaximum = positive("extruder", "max_temp")
            bedMaximum = positive("heater_bed", "max_temp")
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
        if objects.contains("extruder"), status["extruder"] is [String: Any] {
            snapshot.nozzleMaximum = nozzleMaximum
            snapshot.controls.insert(.nozzle)
        }
        if objects.contains("heater_bed"), status["heater_bed"] is [String: Any] {
            snapshot.bedMaximum = bedMaximum
            snapshot.controls.insert(.bed)
        }
        if let chamber, let sensor = status[chamber] as? [String: Any] {
            snapshot.chamber = .init(current: sensor["temperature"] as? Double, target: sensor["target"] as? Double)
        }
        if objects.contains("fan"), let fan = status["fan"] as? [String: Any] {
            if let speed = fan["speed"] as? Double, (0...1).contains(speed) {
                snapshot.fans = [PrinterFan(percent: Int((speed * 100).rounded()))]
                snapshot.controls.insert(.fan)
            }
        }
        if objects.contains("gcode_move"), let move = status["gcode_move"] as? [String: Any] {
            snapshot.controls.insert(.speed)
            if let factor = move["speed_factor"] as? Double, factor >= 0 {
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
        case .nozzle(let value, id: 0): return "SET_HEATER_TEMPERATURE HEATER=extruder TARGET=\(value)"
        case .bed(let value): return "SET_HEATER_TEMPERATURE HEATER=heater_bed TARGET=\(value)"
        case .speed(let value): return "M220 S\(value)"
        case .fan(let value, id: 0): return value == 0 ? "M107" : "M106 S\((value * 255 + 50) / 100)"
        case .nozzle, .fan, .chamber: throw PrinterConnectionError.commandRejected
        case .light(let on):
            guard let lamp else { throw PrinterConnectionError.commandRejected }
            return lamp.script(on)
        }
    }
}
