import Foundation

public struct FilamentColor: Equatable, Sendable {
    public let red: UInt8
    public let green: UInt8
    public let blue: UInt8
    public let alpha: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public init?(hex: String) {
        guard hex.utf8.count == 8,
              hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }),
              let rgba = UInt32(hex, radix: 16) else { return nil }
        red = UInt8(rgba >> 24)
        green = UInt8(truncatingIfNeeded: rgba >> 16)
        blue = UInt8(truncatingIfNeeded: rgba >> 8)
        alpha = UInt8(truncatingIfNeeded: rgba)
    }
}

public struct BambuState: Equatable, Sendable {
    public enum PrintStatus: Equatable, Sendable {
        case idle, preparing, slicing, running, paused, finished, failed
        case unknown(String)

        fileprivate init(_ value: String) {
            switch value {
            case "IDLE": self = .idle
            case "PREPARE": self = .preparing
            case "SLICING": self = .slicing
            case "RUNNING": self = .running
            case "PAUSE": self = .paused
            case "FINISH": self = .finished
            case "FAILED": self = .failed
            default: self = .unknown(value)
            }
        }
    }

    public enum ActiveTray: Equatable, Sendable {
        case ams(Int)
        case external
        case none
    }

    public struct Temperature: Equatable, Sendable {
        public fileprivate(set) var current: Double?
        public fileprivate(set) var target: Double?
    }

    public struct Tray: Equatable, Sendable {
        public let id: Int
        public fileprivate(set) var material: String?
        public fileprivate(set) var color: FilamentColor?
        fileprivate var reportedRemainingPercent: Int?
        public var remainingPercent: Int? {
            if isUnmeasured { return nil }
            return reportedRemainingPercent
        }
        fileprivate var reportedRemainingGrams: Int?
        public var remainingGrams: Int? {
            if isUnmeasured || (reportedRemainingGrams == 0 && (reportedRemainingPercent ?? 0) > 0) { return nil }
            return reportedRemainingGrams
        }
        /// The H2D reports 0 % and 0 g for every inserted spool without a measured amount.
        private var isUnmeasured: Bool {
            isEmpty == false && (reportedRemainingPercent ?? 0) == 0 && (reportedRemainingGrams ?? 0) == 0
        }
        /// Bambu's filament preset, e.g. GFA00 for Bambu PLA Basic.
        public fileprivate(set) var presetID: String?
        public fileprivate(set) var isEmpty: Bool?
    }

    public struct AMSUnit: Equatable, Sendable {
        public let id: Int
        public fileprivate(set) var trays: [Int: Tray] = [:]
        /// The nozzle fed by this unit. nil if unknown or not fixed to one nozzle.
        public fileprivate(set) var nozzleID: Int?
        public fileprivate(set) var humidityPercent: Int?
    }

    /// On two-nozzle printers 0 is the right (main) and 1 the left nozzle.
    public struct Nozzle: Equatable, Sendable {
        public enum Flow: Equatable, Sendable { case standard, high, other(String) }
        public enum Material: Equatable, Sendable { case stainlessSteel, hardenedSteel, tungstenCarbide, other(String) }

        public let id: Int
        public fileprivate(set) var diameter: Double?
        public fileprivate(set) var flow: Flow?
        public fileprivate(set) var material: Material?
        public fileprivate(set) var temperature = Temperature()
        public fileprivate(set) var activeTray: ActiveTray?
    }

    public enum ReportError: Error, Equatable, Sendable {
        case invalidJSON
    }

    public private(set) var printStatus: PrintStatus?
    public private(set) var progressPercent: Int?
    public private(set) var remainingMinutes: Int?
    public private(set) var currentLayer: Int?
    public private(set) var totalLayers: Int?
    public private(set) var nozzle = Temperature()
    public private(set) var bed = Temperature()
    public private(set) var chamber = Temperature()
    public private(set) var errorCode: UInt32?
    public private(set) var requiresSignedCommands: Bool?
    private(set) var controls = BambuControls()
    public private(set) var amsUnits: [Int: AMSUnit] = [:]
    public private(set) var activeTray: ActiveTray?
    public private(set) var externalSpool: Tray?
    /// Two-nozzle printers: spool holder of each nozzle by nozzle ID.
    public private(set) var externalSpools: [Int: Tray] = [:]
    public private(set) var nozzles: [Int: Nozzle] = [:]
    /// Nozzles sitting in the magazine (IDs >= 0x10 on H2C), keyed by slot index (0...5).
    public private(set) var rack: [Int: PrinterRackNozzle] = [:]
    public private(set) var activeNozzleID: Int?
    /// Raw plate code. nil while the printer has not recognised a plate.
    public private(set) var plateCode: String?

    private var receivedUpdate = false

    public init() {}

    mutating func beginSession() {
        // A reconnect can miss any number of deltas. Keep the authorization
        // restriction until the printer explicitly reports its features again.
        let signed = requiresSignedCommands == true
        self = BambuState()
        if signed { requiresSignedCommands = true }
    }

    /// The first push_status must carry a usable value. Later ones also count without one (an idle
    /// printer often reports only its Wi-Fi level): reports are deltas, so nothing else changed. Invalid JSON leaves the state intact.
    @discardableResult
    public mutating func apply(report data: Data) throws -> Bool {
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw ReportError.invalidJSON
        }
        guard let report = envelope.print, report.command == "push_status", report.hasUpdate || receivedUpdate else { return false }
        // A complete push replaces rather than extends the previous equipment list.
        if report.message == 0 { beginSession() }
        receivedUpdate = true
        controls.apply(report)

        if let status = report.status, !status.isEmpty {
            let next = PrintStatus(status)
            if let previous = printStatus, [PrintStatus.finished, .failed, .idle].contains(previous),
               [PrintStatus.preparing, .slicing, .running, .paused].contains(next) {
                progressPercent = nil
                remainingMinutes = nil
                currentLayer = nil
                totalLayers = nil
            }
            printStatus = next
        }
        if let progress = report.progress { progressPercent = (0...100).contains(progress) ? progress : nil }
        if let minutes = report.minutes { remainingMinutes = minutes >= 0 ? minutes : nil }
        currentLayer = report.layer ?? currentLayer
        totalLayers = report.totalLayers ?? totalLayers
        nozzle.current = report.nozzle ?? nozzle.current
        nozzle.target = report.nozzleTarget ?? nozzle.target
        bed.current = report.bed ?? bed.current
        bed.target = report.bedTarget ?? bed.target
        chamber.current = report.chamber ?? chamber.current
        errorCode = report.errorCode ?? errorCode
        if let features = report.features { requiresSignedCommands = features & (1 << 29) != 0 }

        if let ams = report.ams {
            // Two-nozzle printers report tray_now 0 even while printing from an external spool.
            if let id = ams.active, id >= 0, activeNozzleID == nil {
                switch id {
                case 255: activeTray = ActiveTray.none
                case 254: activeTray = .external
                default: activeTray = .ams(id)
                }
            }

            for patch in ams.units ?? [] {
                guard let id = patch.id, id >= 0 else { continue }
                var unit = amsUnits[id] ?? AMSUnit(id: id)
                for tray in patch.trays ?? [] {
                    guard let slot = tray.id, slot >= 0 else { continue }
                    Self.apply(tray, to: &unit.trays[slot, default: Tray(id: slot)])
                }
                if let info = patch.info {
                    let nozzle = Int(info >> 8 & 0xF)
                    unit.nozzleID = nozzle == 0xE ? nil : nozzle
                }
                if let humidity = patch.humidity { unit.humidityPercent = (0...100).contains(humidity) ? humidity : nil }
                amsUnits[id] = unit
            }

            if let mask = ams.unitMask {
                for bit in 0..<12 where mask & (1 << bit) != 0 {
                    let id = bit < 4 ? bit : 128 + (bit - 4)
                    if amsUnits[id] == nil { amsUnits[id] = AMSUnit(id: id) }
                }
            }
            for id in Array(amsUnits.keys) {
                let singleSlot = (128...135).contains(id)
                guard (0..<4).contains(id) || singleSlot else { continue }
                let unitBit = singleSlot ? 4 + id - 128 : id
                if let mask = ams.unitMask, mask & (1 << unitBit) == 0 {
                    amsUnits.removeValue(forKey: id)
                    continue
                }
                guard let mask = ams.trayMask, var unit = amsUnits[id] else { continue }
                for slot in 0..<(singleSlot ? 1 : 4) {
                    let trayBit = singleSlot ? 16 + id - 128 : id * 4 + slot
                    let isEmpty = mask & (1 << trayBit) == 0
                    if isEmpty {
                        unit.trays[slot] = Tray(id: slot, isEmpty: true)
                    } else {
                        unit.trays[slot, default: Tray(id: slot)].isEmpty = false
                    }
                }
                amsUnits[id] = unit
            }
        }

        if let patch = report.external, patch.hasUpdate {
            let id = patch.id ?? externalSpool?.id ?? 254
            var tray = externalSpool.flatMap { $0.id == id ? $0 : nil } ?? Tray(id: id)
            Self.apply(patch, to: &tray)
            externalSpool = tray
        }
        for patch in report.externals ?? [] {
            guard let id = patch.id, id == 254 || id == 255 else { continue }
            Self.apply(patch, to: &externalSpools[255 - id, default: Tray(id: id)])
        }

        if let device = report.device {
            // The list names every nozzle in the rack. `exist` only covers the tool head.
            if let info = device.nozzle?.info {
                let listed = Set(info.compactMap(\.id))
                rack = rack.filter { listed.contains($0.key + 0x10) }
            }
            for patch in device.nozzle?.info ?? [] {
                guard let id = patch.id else { continue }
                if id == 0 || id == 1 {
                    Self.apply(patch, to: &nozzles[id, default: Nozzle(id: id)])
                } else if (0x10..<0x20).contains(id) {
                    let slot = id - 0x10
                    let parsed = Self.parseNozzleType(patch.type)
                    var item = rack[slot] ?? PrinterRackNozzle(id: slot)
                    if let diameter = patch.diameter { item.diameter = diameter > 0 ? diameter : nil }
                    if patch.type != nil {
                        item.flow = parsed.flow
                        item.material = parsed.material
                    }
                    if let hex = patch.color, let color = FilamentColor(hex: hex) {
                        item.color = color
                    }
                    rack[slot] = item
                }
            }
            for patch in device.extruder?.info ?? [] {
                guard let id = patch.id, id == 0 || id == 1 else { continue }
                if let packed = patch.temp, packed >= 0 {
                    nozzles[id, default: Nozzle(id: id)].temperature = Self.temperature(packed)
                }
                if let slot = patch.snow, slot >= 0 {
                    nozzles[id, default: Nozzle(id: id)].activeTray = Self.tray(packed: slot)
                }
            }
            if let system = device.extruder?.state, system >= 0, system & 0xF > 1 {
                activeNozzleID = system >> 4 & 0xF
            }
            // The presence mask can arrive alone, or with a final temperature
            // for the removed tool. Apply it after both sets of updates.
            if let mask = device.nozzle?.exist {
                for id in 0...1 where mask & (1 << id) == 0 {
                    nozzles.removeValue(forKey: id)
                    if activeNozzleID == id {
                        activeNozzleID = nil
                        activeTray = nil
                    }
                }
            }
            if let id = activeNozzleID { activeTray = nozzles[id]?.activeTray }
            if let packed = device.chamber?.info?.temp, packed >= 0 { chamber = Self.temperature(packed) }
            if let code = device.plate?.code {
                plateCode = code.allSatisfy { $0 == "0" } ? nil : code
            }
        }
        return true
    }

    /// Low 16 bits: current, next 16 bits: target.
    private static func temperature(_ packed: Int) -> Temperature {
        Temperature(current: Double(packed & 0xFFFF), target: Double(packed >> 16 & 0xFFFF))
    }

    /// High byte: AMS or external holder, low byte: slot, 0xFF for no filament.
    private static func tray(packed: Int) -> ActiveTray {
        let unit = packed >> 8 & 0xFF, slot = packed & 0xFF
        if slot == 0xFF { return .none }
        if unit == 254 || unit == 255 { return .external }
        return .ams(unit >= 128 ? unit : unit * 4 + slot)
    }

    private static func parseNozzleType(_ type: String?) -> (flow: Nozzle.Flow?, material: Nozzle.Material?) {
        // "HS01": H, one letter for the flow, two digits for the material.
        guard let type, type.count >= 4, type.first == "H" else { return (nil, nil) }
        let code = Array(type)
        let flow: Nozzle.Flow = switch code[1] {
        case "S", "A", "X": .standard
        case "H", "E": .high
        default: .other(String(code[1]))
        }
        let material: Nozzle.Material = switch String(code[2...3]) {
        case "00": .stainlessSteel
        case "01": .hardenedSteel
        case "05": .tungstenCarbide
        default: .other(String(code[2...3]))
        }
        return (flow, material)
    }

    private static func apply(_ patch: NozzlePatch, to nozzle: inout Nozzle) {
        if let diameter = patch.diameter { nozzle.diameter = diameter > 0 ? diameter : nil }
        guard let type = patch.type else { return }
        let parsed = parseNozzleType(type)
        nozzle.flow = parsed.flow
        nozzle.material = parsed.material
    }

    private static func apply(_ patch: TrayPatch, to tray: inout Tray) {
        let material = patch.material?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let material, material.isEmpty || tray.material.map({ $0.caseInsensitiveCompare(material) != .orderedSame }) == true {
            // A material change invalidates measurements and metadata of the
            // previous spool. The occupancy mask is updated independently.
            tray = Tray(id: tray.id, isEmpty: tray.isEmpty)
        }
        if let preset = patch.preset { tray.presetID = preset.isEmpty ? nil : preset }
        if let material { tray.material = material.isEmpty ? nil : material }
        if let hex = patch.color {
            if hex.isEmpty {
                tray.color = nil
            } else if let color = FilamentColor(hex: hex) {
                tray.color = color
            }
        }
        if let percent = patch.remaining {
            tray.reportedRemainingPercent = (0...100).contains(percent) ? percent : nil
        }
        if let grams = patch.grams {
            tray.reportedRemainingGrams = grams >= 0 ? grams : nil
        }
    }
}

/// The printer sends a baseline followed by deltas. Keep the protocol and
/// limits with the telemetry, even while the firmware locks the controls.
struct BambuControls: Equatable, Sendable {
    static let speeds = [50, 100, 124, 166]
    private var ready = false
    private var chamberEditable = false
    private var nozzleMaximum: Double?
    private var bedMaximum: Double?
    private var bedLimit: Double?
    private var chamberMaximum: Double?
    private var speed: Int?
    private var fans: [Int: PrinterFan] = [:]
    private(set) var fanLimits: [Int: Int] = [:]
    private(set) var usesBedCommand = false
    private(set) var usesExtruders = false
    private(set) var usesAirduct = false

    fileprivate mutating func apply(_ report: PrintPatch) {
        // msg=1 is a delta. Older LAN firmware omits msg, so require a
        // feature report or an identifiable baseline, not a lone temperature.
        if report.message == 0 || (report.message == nil &&
            (report.features != nil || report.status?.isEmpty == false ||
             (report.bed != nil && report.nozzle != nil) || report.device?.extruder?.info?.isEmpty == false)) {
            ready = true
        }
        if let features = report.features { usesBedCommand = features & (1 << 39) != 0 }
        if report.device?.extruder != nil { usesExtruders = true }
        chamberEditable = report.chamberEditable ?? chamberEditable
        nozzleMaximum = report.nozzleMaximum ?? nozzleMaximum
        bedMaximum = report.bedMaximum ?? bedMaximum
        bedLimit = report.bedLimit ?? bedLimit
        chamberMaximum = report.chamberMaximum ?? chamberMaximum
        if let magnitude = report.speedMagnitude, (1...300).contains(magnitude) {
            speed = magnitude
        } else if let level = report.speedLevel, (1...4).contains(level) {
            speed = Self.speeds[level - 1]
        }
        if let duct = report.device?.airduct {
            if !usesAirduct {
                usesAirduct = true
                fans.removeAll()
            }
            for part in duct.parts ?? [] {
                guard let packed = part.id, packed >= 0 else { continue }
                let id = (packed >> 4) & 0xFF
                guard (1...3).contains(id) else { continue }
                if let range = part.range, range >= 0 {
                    fanLimits[id] = min(100, (range >> 16) & 0xFFFF)
                }
                if let state = part.state, state >= 0 { updateFan(id, percent: state & 0xFF) }
            }
        }
        guard !usesAirduct else { return }
        if let gear = report.fanGear, gear >= 0 {
            for index in 0..<3 {
                let byte = (gear >> (index * 8)) & 0xFF
                updateFan(index + 1, percent: (byte * 100 + 127) / 255)
            }
        } else {
            for (index, raw) in report.fanSteps.enumerated() {
                guard let step = raw, (0...15).contains(step) else { continue }
                updateFan(index + 1, percent: (step * 100 + 7) / 15)
            }
        }
    }

    private mutating func updateFan(_ id: Int, percent: Int) {
        guard (0...100).contains(percent) else { return }
        let kind: PrinterFan.Kind = switch id {
        case 1: .part
        case 2: .auxiliary
        default: .chamber
        }
        fans[id] = PrinterFan(id: id, kind: kind, percent: percent)
    }

    func fill(_ snapshot: inout PrinterSnapshot) {
        snapshot.fans = fans.values.sorted { $0.id < $1.id }
        snapshot.fanMaximums = fanLimits
        snapshot.speedPercent = speed
        snapshot.speedChoices = Self.speeds
        snapshot.nozzleMaximum = nozzleMaximum
        snapshot.bedMaximum = bedMaximum ?? bedLimit
        snapshot.chamberMaximum = chamberMaximum
        snapshot.controls = snapshot.light == nil ? [] : [.light]
        guard ready, !snapshot.isLocked else { return }
        snapshot.controls.insert(.job)
        if snapshot.nozzle.current != nil || snapshot.nozzle.target != nil || snapshot.bambu?.nozzles.isEmpty == false {
            snapshot.controls.insert(.nozzle)
        }
        if snapshot.bed.current != nil || snapshot.bed.target != nil { snapshot.controls.insert(.bed) }
        if chamberEditable { snapshot.controls.insert(.chamber) }
        if !fans.isEmpty { snapshot.controls.insert(.fan) }
        if speed != nil { snapshot.controls.insert(.speed) }
    }
}

private struct Envelope: Decodable {
    let print: PrintPatch?
}

private struct PrintPatch: Decodable {
    let command, status: String?
    let progress, minutes, layer, totalLayers: Int?
    let nozzle, nozzleTarget, bed, bedTarget, chamber: Double?
    let errorCode: UInt32?
    let features: UInt64?
    let message, speedMagnitude, speedLevel, fanGear: Int?
    let fanSteps: [Int?]
    let chamberEditable: Bool?
    let nozzleMaximum, bedMaximum, bedLimit, chamberMaximum: Double?
    let ams: AMSPatch?
    let external: TrayPatch?
    let externals: [TrayPatch]?
    let device: DevicePatch?

    var hasUpdate: Bool {
        if nozzleMaximum != nil || bedMaximum != nil || bedLimit != nil || chamberMaximum != nil { return true }
        if speedMagnitude != nil || speedLevel != nil || fanGear != nil || fanSteps.contains(where: { $0 != nil }) {
            return true
        }
        if chamberEditable != nil || device?.airduct?.parts?.isEmpty == false { return true }
        if status?.isEmpty == false || progress != nil || minutes != nil || layer != nil || totalLayers != nil { return true }
        if nozzle != nil || nozzleTarget != nil || bed != nil || bedTarget != nil || chamber != nil { return true }
        if errorCode != nil || features != nil || external?.hasUpdate == true { return true }
        if externals?.contains(where: { $0.id == 254 || $0.id == 255 }) == true { return true }
        if let ams, ams.active != nil || ams.unitMask != nil || ams.trayMask != nil ||
            ams.units?.contains(where: { ($0.id ?? -1) >= 0 }) == true {
            return true
        }
        guard let device else { return false }
        if device.nozzle?.exist != nil || device.extruder?.state != nil { return true }
        if device.chamber?.info?.temp != nil || device.plate?.code != nil { return true }
        if device.nozzle?.info?.contains(where: { ($0.id ?? -1) == 0 || ($0.id ?? -1) == 1 || (0x10..<0x20).contains($0.id ?? -1) }) == true { return true }
        return device.extruder?.info?.contains {
            ($0.id == 0 || $0.id == 1) && ($0.temp != nil || $0.snow != nil)
        } == true
    }

    private enum Key: String, CodingKey {
        case command, status = "gcode_state", progress = "mc_percent", minutes = "mc_remaining_time"
        case layer = "layer_num", totalLayers = "total_layer_num"
        case nozzle = "nozzle_temper", nozzleTarget = "nozzle_target_temper"
        case bed = "bed_temper", bedTarget = "bed_target_temper", chamber = "chamber_temper"
        case errorCode = "print_error", features = "fun", ams, external = "vt_tray"
        case message = "msg", speedMagnitude = "spd_mag", speedLevel = "spd_lvl", fanGear = "fan_gear"
        case cooling = "cooling_fan_speed", auxiliary = "big_fan1_speed", chamberFan = "big_fan2_speed"
        case nozzleRange = "nozzle_temp_range", bedRange = "bed_temp_range", bedLimit = "bed_temperature_limit"
        case chamberEditable = "support_chamber_temp_edit", chamberRange = "support_chamber_temp_edit_range"
        case externals = "vir_slot", device
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        command = fields.value(.command)
        status = fields.value(.status)
        progress = fields.integer(.progress)
        minutes = fields.integer(.minutes)
        layer = fields.integer(.layer)
        totalLayers = fields.integer(.totalLayers)
        nozzle = fields.decimal(.nozzle)
        nozzleTarget = fields.decimal(.nozzleTarget)
        bed = fields.decimal(.bed)
        bedTarget = fields.decimal(.bedTarget)
        chamber = fields.decimal(.chamber)
        errorCode = fields.value(.errorCode) ?? fields.value(.errorCode).flatMap { (text: String) in
            text.lowercased().hasPrefix("0x") ? UInt32(text.dropFirst(2), radix: 16) : UInt32(text)
        }
        features = fields.mask(.features)
        message = fields.integer(.message)
        speedMagnitude = fields.integer(.speedMagnitude)
        speedLevel = fields.integer(.speedLevel)
        fanGear = fields.integer(.fanGear)
        fanSteps = [fields.integer(.cooling), fields.integer(.auxiliary), fields.integer(.chamberFan)]
        chamberEditable = fields.value(.chamberEditable)
        nozzleMaximum = fields.maximum(.nozzleRange)
        bedMaximum = fields.maximum(.bedRange)
        chamberMaximum = fields.maximum(.chamberRange)
        bedLimit = fields.decimal(.bedLimit).flatMap { $0 >= 0 ? $0 : nil }
        ams = fields.value(.ams)
        external = fields.value(.external)
        externals = fields.items(.externals)
        device = fields.value(.device)
    }
}

private struct DevicePatch: Decodable {
    struct Airduct: Decodable {
        struct Part: Decodable {
            let id, state, range: Int?
            private enum Key: String, CodingKey { case id, state, range }
            init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: Key.self)
                id = fields.integer(.id)
                state = fields.integer(.state)
                range = fields.integer(.range)
            }
        }
        let parts: [Part]?
        private enum Key: String, CodingKey { case parts }
        init(from decoder: any Decoder) throws {
            parts = try decoder.container(keyedBy: Key.self).items(.parts)
        }
    }
    struct NozzleSystem: Decodable {
        let info: [NozzlePatch]?
        let exist: UInt64?
        private enum Key: String, CodingKey { case info, exist }
        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            info = fields.items(.info)
            exist = fields.mask(.exist)
        }
    }
    struct Plate: Decodable {
        let code: String?
        enum CodingKeys: String, CodingKey { case code = "cur_id" }
    }
    struct Extruders: Decodable {
        struct Item: Decodable {
            let id, temp, snow: Int?
            private enum Key: String, CodingKey { case id, temp, snow }
            init(from decoder: any Decoder) throws {
                let fields = try decoder.container(keyedBy: Key.self)
                id = fields.integer(.id)
                temp = fields.integer(.temp)
                snow = fields.integer(.snow)
            }
        }
        let info: [Item]?
        let state: Int?
        private enum Key: String, CodingKey { case info, state }
        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: Key.self)
            info = fields.items(.info)
            state = fields.integer(.state)
        }
    }
    struct Chamber: Decodable {
        struct Info: Decodable { let temp: Int? }
        let info: Info?
    }
    let nozzle: NozzleSystem?
    let plate: Plate?
    let extruder: Extruders?
    let airduct: Airduct?
    let chamber: Chamber?

    private enum Key: String, CodingKey { case nozzle, plate, extruder, airduct, chamber = "ctc" }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        nozzle = fields.value(.nozzle)
        plate = fields.value(.plate)
        extruder = fields.value(.extruder)
        airduct = fields.value(.airduct)
        chamber = fields.value(.chamber)
    }
}

private struct NozzlePatch: Decodable {
    let id: Int?
    let diameter: Double?
    let type: String?
    let color: String?

    private enum Key: String, CodingKey { case id, diameter, type, color = "color_m" }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        id = fields.integer(.id)
        diameter = fields.decimal(.diameter)
        type = fields.value(.type)
        color = fields.value(.color)
    }
}

private struct AMSPatch: Decodable {
    let active: Int?
    let units: [UnitPatch]?
    let unitMask, trayMask: UInt64?

    private enum Key: String, CodingKey {
        case active = "tray_now", units = "ams", unitMask = "ams_exist_bits", trayMask = "tray_exist_bits"
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        active = fields.integer(.active)
        units = fields.items(.units)
        unitMask = fields.mask(.unitMask)
        trayMask = fields.mask(.trayMask)
    }
}

private struct UnitPatch: Decodable {
    let id: Int?
    let trays: [TrayPatch]?
    let info: UInt64?
    let humidity: Int?

    private enum Key: String, CodingKey { case id, trays = "tray", info, humidity = "humidity_raw" }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        id = fields.integer(.id)
        trays = fields.items(.trays)
        info = fields.mask(.info)
        humidity = fields.integer(.humidity)
    }
}

private struct TrayPatch: Decodable {
    let id, remaining, grams: Int?
    let material, color, preset: String?

    var hasUpdate: Bool {
        id != nil || remaining != nil || grams != nil || material != nil || color != nil || preset != nil
    }

    private enum Key: String, CodingKey {
        case preset = "tray_info_idx"
        case id, remaining = "remain", grams = "remain_g", material = "tray_type", color = "tray_color"
    }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        id = fields.integer(.id)
        remaining = fields.integer(.remaining)
        grams = fields.integer(.grams)
        material = fields.value(.material)
        color = fields.value(.color)
        preset = fields.value(.preset)
    }
}

private extension KeyedDecodingContainer {
    func maximum(_ key: Key) -> Double? {
        guard var list = try? nestedUnkeyedContainer(forKey: key),
              (try? list.superDecoder()) != nil else { return nil }
        let limit = (try? list.decode(Double.self)) ?? (try? list.decode(String.self)).flatMap(Double.init)
        guard let limit, limit.isFinite, limit >= 0 else { return nil }
        return limit
    }

    // Delta reports may contain placeholders for slots that were not updated.
    func items<T: Decodable>(_ key: Key) -> [T]? {
        guard var list = try? nestedUnkeyedContainer(forKey: key) else { return nil }
        var result: [T] = []
        while !list.isAtEnd {
            guard let element = try? list.superDecoder() else { break }
            if let item = try? T(from: element) { result.append(item) }
        }
        return result
    }

    func value<T: Decodable>(_ key: Key) -> T? {
        try? decode(T.self, forKey: key)
    }

    func integer(_ key: Key) -> Int? {
        value(key) ?? value(key).flatMap { (text: String) in Int(text) }
    }

    func decimal(_ key: Key) -> Double? {
        let result: Double? = value(key) ?? value(key).flatMap { (text: String) in Double(text) }
        guard let result, result.isFinite else { return nil }
        return result
    }

    func mask(_ key: Key) -> UInt64? {
        value(key) ?? value(key).flatMap { (text: String) in
            let digits = text.lowercased().hasPrefix("0x") ? text.dropFirst(2) : text[...]
            return UInt64(digits, radix: 16)
        }
    }
}
