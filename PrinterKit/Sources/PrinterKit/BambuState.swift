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
        public var remainingGrams: Int? { isUnmeasured ? nil : reportedRemainingGrams }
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
    public private(set) var amsUnits: [Int: AMSUnit] = [:]
    public private(set) var activeTray: ActiveTray?
    public private(set) var externalSpool: Tray?
    /// Two-nozzle printers: spool holder of each nozzle by nozzle ID.
    public private(set) var externalSpools: [Int: Tray] = [:]
    public private(set) var nozzles: [Int: Nozzle] = [:]
    public private(set) var activeNozzleID: Int?
    /// Raw plate code. nil while the printer has not recognised a plate.
    public private(set) var plateCode: String?

    public init() {}

    /// Returns false for messages outside print.push_status. Invalid JSON leaves the state intact.
    @discardableResult
    public mutating func apply(report data: Data) throws -> Bool {
        let envelope: Envelope
        do {
            envelope = try JSONDecoder().decode(Envelope.self, from: data)
        } catch {
            throw ReportError.invalidJSON
        }
        guard let report = envelope.print, report.command == "push_status" else { return false }

        if let status = report.status, !status.isEmpty { printStatus = PrintStatus(status) }
        progressPercent = report.progress ?? progressPercent
        remainingMinutes = report.minutes ?? remainingMinutes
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

            for id in Array(amsUnits.keys) {
                let singleSlot = (128...135).contains(id)
                guard (0..<4).contains(id) || singleSlot else { continue }
                let unitBit = singleSlot ? 4 + id - 128 : id
                if let mask = ams.unitMask, mask & (1 << unitBit) == 0 {
                    amsUnits.removeValue(forKey: id)
                    continue
                }
                guard let mask = ams.trayMask, var unit = amsUnits[id] else { continue }
                for slot in Array(unit.trays.keys) where (0..<(singleSlot ? 1 : 4)).contains(slot) {
                    let trayBit = singleSlot ? 16 + id - 128 : id * 4 + slot
                    let isEmpty = mask & (1 << trayBit) == 0
                    if isEmpty {
                        unit.trays[slot] = Tray(id: slot, isEmpty: true)
                    } else {
                        unit.trays[slot]?.isEmpty = false
                    }
                }
                amsUnits[id] = unit
            }
        }

        if let patch = report.external {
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
            for patch in device.nozzle?.info ?? [] {
                // Higher IDs belong to a nozzle rack, not to the tool head.
                guard let id = patch.id, id == 0 || id == 1 else { continue }
                if let mask = device.nozzle?.exist, mask & (1 << id) == 0 {
                    nozzles.removeValue(forKey: id)
                    continue
                }
                Self.apply(patch, to: &nozzles[id, default: Nozzle(id: id)])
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
            if let system = device.extruder?.state, system & 0xF > 1 { activeNozzleID = system >> 4 & 0xF }
            if let id = activeNozzleID, let tray = nozzles[id]?.activeTray { activeTray = tray }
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

    private static func apply(_ patch: NozzlePatch, to nozzle: inout Nozzle) {
        if let diameter = patch.diameter { nozzle.diameter = diameter > 0 ? diameter : nil }
        guard let type = patch.type else { return }
        // "HS01": H, one letter for the flow, two digits for the material.
        guard type.count >= 4, type.first == "H" else {
            nozzle.flow = nil
            nozzle.material = nil
            return
        }
        let code = Array(type)
        nozzle.flow = switch code[1] {
        case "S", "A", "X": .standard
        case "H", "E": .high
        default: .other(String(code[1]))
        }
        nozzle.material = switch String(code[2...3]) {
        case "00": .stainlessSteel
        case "01": .hardenedSteel
        case "05": .tungstenCarbide
        default: .other(String(code[2...3]))
        }
    }

    private static func apply(_ patch: TrayPatch, to tray: inout Tray) {
        if let preset = patch.preset { tray.presetID = preset.isEmpty ? nil : preset }
        if let material = patch.material {
            let normalized = material.trimmingCharacters(in: .whitespacesAndNewlines)
            tray.material = normalized.isEmpty ? nil : normalized
        }
        if let hex = patch.color {
            if hex.isEmpty {
                tray.color = nil
            } else if let color = FilamentColor(hex: hex) {
                tray.color = color
            }
        }
        if let percent = patch.remaining {
            tray.reportedRemainingPercent = percent >= 0 ? percent : nil
        }
        if let grams = patch.grams {
            tray.reportedRemainingGrams = grams >= 0 ? grams : nil
        }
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
    let ams: AMSPatch?
    let external: TrayPatch?
    let externals: [TrayPatch]?
    let device: DevicePatch?

    private enum Key: String, CodingKey {
        case command, status = "gcode_state", progress = "mc_percent", minutes = "mc_remaining_time"
        case layer = "layer_num", totalLayers = "total_layer_num"
        case nozzle = "nozzle_temper", nozzleTarget = "nozzle_target_temper"
        case bed = "bed_temper", bedTarget = "bed_target_temper", chamber = "chamber_temper"
        case errorCode = "print_error", features = "fun", ams, external = "vt_tray"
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
        features = fields.value(.features).flatMap { (text: String) in
            let digits = text.lowercased().hasPrefix("0x") ? text.dropFirst(2) : text[...]
            return UInt64(digits, radix: 16)
        }
        ams = fields.value(.ams)
        external = fields.value(.external)
        externals = fields.value(.externals)
        device = fields.value(.device)
    }
}

private struct DevicePatch: Decodable {
    struct NozzleSystem: Decodable {
        let info: [NozzlePatch]?
        let exist: UInt64?
    }
    struct Plate: Decodable {
        let code: String?
        enum CodingKeys: String, CodingKey { case code = "cur_id" }
    }
    struct Extruders: Decodable {
        struct Item: Decodable { let id, temp, snow: Int? }
        let info: [Item]?
        let state: Int?
    }
    struct Chamber: Decodable {
        struct Info: Decodable { let temp: Int? }
        let info: Info?
    }
    let nozzle: NozzleSystem?
    let plate: Plate?
    let extruder: Extruders?
    let chamber: Chamber?

    private enum Key: String, CodingKey { case nozzle, plate, extruder, chamber = "ctc" }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        nozzle = fields.value(.nozzle)
        plate = fields.value(.plate)
        extruder = fields.value(.extruder)
        chamber = fields.value(.chamber)
    }
}

private struct NozzlePatch: Decodable {
    let id: Int?
    let diameter: Double?
    let type: String?

    private enum Key: String, CodingKey { case id, diameter, type }

    init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        id = fields.integer(.id)
        diameter = fields.decimal(.diameter)
        type = fields.value(.type)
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
        units = fields.value(.units)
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
        trays = fields.value(.trays)
        info = fields.value(.info).flatMap { (text: String) in UInt64(text, radix: 16) }
        humidity = fields.integer(.humidity)
    }
}

private struct TrayPatch: Decodable {
    let id, remaining, grams: Int?
    let material, color, preset: String?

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
