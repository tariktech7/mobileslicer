#if os(iOS)
import Darwin
import Foundation
import Security
import EngineClient
import PrinterKit

struct SyncPrinter: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    /// IP address of a Bambu Lab printer, otherwise the web address
    let address: String
    /// Connection kind for non-Bambu printers. nil is a Bambu Lab printer.
    var host: PrinterHostKind?
    /// The user wants to see the live picture. Off unless switched on.
    var camera: Bool?
    var name: String
    var model: String?
    var modelLabel: String?
    var bed: SyncBedTypes.Choice?
    var fingerprint: Data?
    var reading: PrinterReading?
}

struct PrinterReading: Codable, Equatable, Sendable {
    struct Nozzle: Codable, Equatable, Identifiable, Sendable {
        let id: Int
        let diameter: Double?
        let material, flow: String?
        let current, target: Double?
        /// Tool name from the printer's own configuration
        var name: String? = nil
    }

    struct AMS: Codable, Equatable, Identifiable, Sendable {
        let id: Int
        let nozzle: Int?
        let humidity: Int?
        let spools: [SyncSpool]
    }

    let time: Date
    let nozzles: [Nozzle]
    let units: [AMS]
    let external: [SyncSpool]
    let status: String?
    let percent, remainingMinutes: Int?
    let bedTemperature, chamberTemperature: Double?
    var spools: [SyncSpool] { units.flatMap(\.spools) + external }

    #if MS_SCREENS
    init(time: Date, nozzles: [Nozzle], units: [AMS], external: [SyncSpool], status: String?, percent: Int?,
         remainingMinutes: Int?, bedTemperature: Double?, chamberTemperature: Double?) {
        self.time = time; self.nozzles = nozzles; self.units = units; self.external = external
        self.status = status; self.percent = percent; self.remainingMinutes = remainingMinutes
        self.bedTemperature = bedTemperature; self.chamberTemperature = chamberTemperature
    }
    #endif

    init(_ state: BambuState, time: Date = .now) {
        self.time = time
        var temps = state.nozzles.values.map { nozzle -> Nozzle in
            let material: String? = switch nozzle.material {
            case .stainlessSteel: tr("Edelstahl")
            case .hardenedSteel: tr("Gehärteter Stahl")
            case .tungstenCarbide: tr("Wolframkarbid")
            case .other(let value): value
            case nil: nil as String?
            }
            let flow: String? = switch nozzle.flow {
            case .standard: "Standard"
            case .high: tr("Hoher Durchfluss")
            case .other(let value): value
            case nil: nil as String?
            }
            return Nozzle(id: nozzle.id, diameter: nozzle.diameter, material: material, flow: flow,
                          current: nozzle.temperature.current, target: nozzle.temperature.target)
        }
        if temps.isEmpty, state.nozzle.current != nil || state.nozzle.target != nil {
            temps = [Nozzle(id: 0, diameter: nil, material: nil, flow: nil,
                            current: state.nozzle.current, target: state.nozzle.target)]
        }
        nozzles = temps.sorted { $0.id < $1.id }
        units = state.amsUnits.values.sorted { $0.id < $1.id }.map { unit in
            let spools = unit.trays.values.sorted { $0.id < $1.id }.map { tray in
                let globalID: Int? = if (128...135).contains(unit.id), tray.id == 0 { unit.id }
                                     else if (0...25).contains(unit.id), (0...3).contains(tray.id) { unit.id * 4 + tray.id }
                                     else { nil }
                let active = globalID.map { state.activeTray == .ams($0) } ?? false
                return Self.spool(tray, id: "ams-\(unit.id)-\(tray.id)",
                                  title: tr("AMS \(unit.id) · Fach \(tray.id == Int.max ? tray.id : tray.id + 1)"),
                                  nozzle: unit.nozzleID, active: active)
            }
            return AMS(id: unit.id, nozzle: unit.nozzleID, humidity: unit.humidityPercent, spools: spools)
        }
        if state.externalSpools.isEmpty {
            external = state.externalSpool.map { tray in
                [Self.spool(tray, id: "external", title: tr("Externe Spule"), nozzle: nil, active: state.activeTray == .external)]
            } ?? []
        } else {
            external = state.externalSpools.sorted { $0.key < $1.key }.map { nozzle, tray in
                let active = state.activeTray == .external && state.activeNozzleID == nozzle
                return Self.spool(tray, id: "external-\(nozzle)", title: tr("Externe Spule"), nozzle: nozzle, active: active)
            }
        }
        status = Self.text(state.printStatus)
        percent = state.progressPercent
        remainingMinutes = state.remainingMinutes
        bedTemperature = state.bed.current
        chamberTemperature = state.chamber.current
    }

    /// Non-Bambu printers report temperatures, optional multi-tool hotends (`snapshot.tools`) and filament slots (`snapshot.slots`).
    init(_ snapshot: PrinterSnapshot, time: Date = .now) {
        self.time = time
        if !snapshot.tools.isEmpty {
            nozzles = snapshot.tools.sorted(by: { $0.id < $1.id }).map { tool in
                Nozzle(id: tool.id, diameter: tool.diameter, material: nil, flow: nil,
                       current: tool.temperature.current, target: tool.temperature.target, name: tool.name)
            }
        } else {
            nozzles = snapshot.nozzle.current == nil ? [] : [Nozzle(id: 0, diameter: nil, material: nil, flow: nil,
                                                                      current: snapshot.nozzle.current, target: snapshot.nozzle.target)]
        }
        let grouped = Dictionary(grouping: snapshot.slots, by: \.unit)
        units = grouped.keys.sorted().map { unitID in
            let unitSlots = (grouped[unitID] ?? []).sorted { $0.index < $1.index }
            let spools = unitSlots.map { slot -> SyncSpool in
                let occupancy: SyncSpool.Occupancy
                if let loaded = slot.loaded { occupancy = loaded ? .occupied : .empty }
                else if slot.active || slot.material?.isEmpty == false || slot.color != nil { occupancy = .occupied }
                else { occupancy = .unknown }
                let title = grouped.count > 1
                    ? tr("Einheit \(slot.unit + 1) · Fach \(slot.index + 1)")
                    : tr("Fach \(slot.index + 1)")
                return SyncSpool(
                    id: "slot-\(slot.unit)-\(slot.index)",
                    title: title,
                    nozzleID: nil,
                    occupancy: occupancy,
                    material: slot.material,
                    presetID: nil,
                    color: slot.color.flatMap { $0.alpha == 0 ? nil : SyncColor(red: $0.red, green: $0.green, blue: $0.blue) },
                    percent: nil,
                    grams: nil,
                    active: slot.active && occupancy != .empty
                )
            }
            return AMS(id: unitID, nozzle: nil, humidity: nil, spools: spools)
        }
        external = []
        status = Self.text(snapshot.status)
        percent = snapshot.progressPercent.map { Int(min(100, max(0, $0))) }
        remainingMinutes = snapshot.remainingSeconds.map { max(0, $0) / 60 }
        bedTemperature = snapshot.bed.current
        chamberTemperature = snapshot.chamber.current
    }

    private static func text(_ status: BambuState.PrintStatus?) -> String? {
        switch status {
        case .idle: tr("Bereit")
        case .preparing: tr("Bereitet vor")
        case .slicing: tr("Slicet")
        case .running: tr("Druckt")
        case .paused: tr("Pausiert")
        case .finished: tr("Druck beendet")
        case .failed: tr("Druckfehler")
        case .unknown, nil: nil
        }
    }

    private static func spool(_ tray: BambuState.Tray, id: String, title: String, nozzle: Int?, active: Bool) -> SyncSpool {
        let occupancy: SyncSpool.Occupancy
        if let empty = tray.isEmpty { occupancy = empty ? .empty : .occupied }
        else if active || tray.material?.isEmpty == false || tray.presetID?.isEmpty == false { occupancy = .occupied }
        else { occupancy = .unknown }
        // Physical presence wins. Zero on a spool without a valid measured amount is unknown.
        let unmeasured = occupancy == .occupied && (tray.remainingPercent ?? 0) == 0 && (tray.remainingGrams ?? 0) == 0
        return SyncSpool(id: id, title: title, nozzleID: nozzle, occupancy: occupancy, material: tray.material,
                         presetID: tray.presetID, color: tray.color.flatMap {
                             $0.alpha == 0 ? nil : SyncColor(red: $0.red, green: $0.green, blue: $0.blue)
                         },
                         percent: unmeasured ? nil : tray.remainingPercent, grams: unmeasured ? nil : tray.remainingGrams,
                         active: active && occupancy != .empty)
    }
}

struct PrinterCredentials: Codable, Sendable, CustomStringConvertible, CustomReflectable {
    let serial, code: String
    let user: String?
    init(serial: String, code: String, user: String? = nil) {
        self.serial = serial
        self.code = code
        self.user = user
    }
    var description: String { "Druckerzugang" }
    var customMirror: Mirror { Mirror(self, children: [Mirror.Child]()) }
}

enum PrinterSyncIssue: LocalizedError, Sendable {
    case address, webAddress, serial, code, noStatus, missingCredentials, storage, interrupted, changedReading

    var errorDescription: String? {
        switch self {
        case .address: tr("Gib eine gültige IPv4- oder IPv6-Adresse ein.")
        case .webAddress: tr("Gib die Adresse ein, unter der du den Drucker im Browser öffnest, zum Beispiel 192.168.x.x oder drucker.local.")
        case .serial: tr("Die Seriennummer darf nur aus Buchstaben und Ziffern bestehen.")
        case .code: tr("Gib den LAN-Zugangscode vom Druckerdisplay ein.")
        case .noStatus: tr("Der Drucker hat keinen Status gemeldet. Prüfe Seriennummer und Netzwerk.")
        case .missingCredentials: tr("Der Druckerzugang fehlt im Schlüsselbund. Füge den Drucker erneut hinzu.")
        case .storage: tr("Der Druckerzugang konnte nicht im iOS-Schlüsselbund gespeichert oder gelesen werden.")
        case .interrupted: tr("Die Verbindung wurde getrennt.")
        case .changedReading: tr("Die Filamentbelegung hat sich geändert. Prüfe den neuen Vorschlag.")
        }
    }

    static func webAddress(_ text: String, host: PrinterHostKind) throws -> URL {
        try PrinterHostConnector.address(text, kind: host)
    }

    static func validate(address: String, credentials: PrinterCredentials) throws {
        var ipv4 = in_addr(), ipv6 = in6_addr()
        guard !address.utf8.contains(0), address.withCString({
            inet_pton(AF_INET, $0, &ipv4) == 1 || inet_pton(AF_INET6, $0, &ipv6) == 1
        }) else { throw Self.address }
        guard !credentials.serial.isEmpty, credentials.serial.utf8.count <= 64,
              credentials.serial.utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
              }) else { throw Self.serial }
        guard !credentials.code.isEmpty, credentials.code.utf8.count <= 64,
              !credentials.code.utf8.contains(where: { $0 <= 32 || $0 == 127 }) else { throw Self.code }
    }
}

enum PrinterKeychain {
    private static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "MobileSlicer") + ".printer-sync",
         kSecAttrAccount as String: id.uuidString,
         kSecAttrSynchronizable as String: false]
    }

    static func save(_ credentials: PrinterCredentials, id: UUID) throws {
        let data = try JSONEncoder().encode(credentials)
        var item = query(id)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            guard SecItemUpdate(query(id) as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess else {
                throw PrinterSyncIssue.storage
            }
        } else if status != errSecSuccess { throw PrinterSyncIssue.storage }
    }

    static func load(_ id: UUID) throws -> PrinterCredentials {
        var item = query(id)
        item[kSecReturnData as String] = true
        item[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &result)
        if status == errSecItemNotFound { throw PrinterSyncIssue.missingCredentials }
        guard status == errSecSuccess, let bytes = result as? Data,
              let credentials = try? JSONDecoder().decode(PrinterCredentials.self, from: bytes) else {
            throw PrinterSyncIssue.storage
        }
        return credentials
    }
}

func syncNozzleTitle(_ id: Int?, isBambu: Bool = true, count: Int = 2, name: String? = nil) -> String {
    if let name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
    guard let id else { return tr("Düse nicht zugeordnet") }
    if isBambu && count == 2 {
        if id == 0 { return tr("Düse rechts") }
        if id == 1 { return tr("Düse links") }
    }
    return tr("Werkzeug \(id + 1)")
}
#endif
