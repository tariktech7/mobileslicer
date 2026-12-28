import Foundation

public struct SyncFilamentIDs: Decodable, Sendable {
    public struct Entry: Decodable, Sendable {
        public let bambuID, name: String
        private enum CodingKeys: String, CodingKey { case bambuID = "bambu_id", name }
    }

    public let filaments: [String: Entry]

    public static func load(resources: URL) throws -> Self {
        let path = resources.appendingPathComponent("printers/bambu_filament_ids.json")
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: path))
    }

    // Case matters for Orca IDs. A duplicated Bambu ID is deliberately ambiguous.
    public func candidates(for reportedID: String) -> [String] {
        let mapped = filaments.keys.filter { filaments[$0]?.bambuID == reportedID }.sorted()
        return mapped.isEmpty ? [reportedID] : mapped
    }

    public func expectedName(_ id: String) -> String? { filaments[id]?.name }
}

public struct SyncColor: Codable, Equatable, Sendable {
    public let red, green, blue: UInt8

    public init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red; self.green = green; self.blue = blue
    }

    public init?(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard digits.utf8.count == 6, let rgb = UInt32(digits, radix: 16) else { return nil }
        self.init(red: UInt8(rgb >> 16), green: UInt8(truncatingIfNeeded: rgb >> 8), blue: UInt8(truncatingIfNeeded: rgb))
    }

    public var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }

    fileprivate func distance(to other: SyncColor?) -> Int {
        guard let other else { return Int.max }
        let r = Int(red) - Int(other.red), g = Int(green) - Int(other.green), b = Int(blue) - Int(other.blue)
        return r*r + g*g + b*b
    }
}

public struct SyncSpool: Codable, Equatable, Identifiable, Sendable {
    public let id, title: String
    public let nozzleID: Int?
    public let occupancy: Occupancy
    public let material, presetID: String?
    public let color: SyncColor?
    public let percent, grams: Int?
    public let active: Bool

    public enum Occupancy: String, Codable, Equatable, Sendable { case occupied, empty, unknown }

    public init(id: String, title: String, nozzleID: Int?, occupancy: Occupancy, material: String?,
                presetID: String?, color: SyncColor?, percent: Int? = nil, grams: Int? = nil, active: Bool = false) {
        self.id = id; self.title = title; self.nozzleID = nozzleID; self.occupancy = occupancy
        self.material = material; self.presetID = presetID; self.color = color
        self.percent = percent; self.grams = grams; self.active = active
    }
}

public struct SyncProfile: Equatable, Identifiable, Sendable {
    public let id, label: String
    public let presetIDs: Set<String>
    public let material: String?

    public init(name: String, label: String, presetIDs: Set<String> = [], material: String?) {
        id = name; self.label = label; self.presetIDs = presetIDs; self.material = material
    }
}

public struct SyncProjectFilament: Equatable, Identifiable, Sendable {
    public let id: Int
    public let profileName, material: String?
    public let color: SyncColor?
    public let nozzleID: Int?
    public let mixed: Bool

    public init(slot: Int, profileName: String?, material: String?, color: SyncColor?, nozzleID: Int?, mixed: Bool = false) {
        id = slot; self.profileName = profileName; self.material = material
        self.color = color; self.nozzleID = nozzleID; self.mixed = mixed
    }
}

public struct PrinterSyncMatch: Equatable, Identifiable, Sendable {
    public enum Warning: Equatable, Sendable {
        case noMaterial, differentMaterial, emptySlot, unknownOccupancy, differentNozzle, unknownNozzle
        case unknownProfile(String), ambiguousProfile, mixedFilament, missingColor
    }

    public let filament: SyncProjectFilament
    public let spool: SyncSpool?
    public let profile: SyncProfile?
    public let warnings: [Warning]
    public var id: Int { filament.id }
    public var canApply: Bool { spool?.color != nil && profile != nil && warnings.isEmpty }
}

public enum PrinterSync {
    public enum MachineWarning: Equatable, Sendable {
        case model(expected: String, installed: String)
        case nozzleDiameter(id: Int, expected: Double, installed: Double)
        case nozzleMissing(id: Int)
        case bed(expected: Int, installed: Int)
    }

    public static func physicalNozzleID(forOrcaIndex index: Int, physicalExtruderMap: [Int]) -> Int {
        physicalExtruderMap.indices.contains(index) ? physicalExtruderMap[index] : index
    }

    static func filamentMap(_ raw: String) -> [Int] {
        // Zero means unassigned. Dropping an empty entry would move every
        // following assignment to the wrong filament.
        raw.split(separator: ",", omittingEmptySubsequences: false).map {
            Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
    }

    /// Maps Orca's extruder-ordered `nozzle_diameter` list to physical printer nozzle IDs
    /// via `physical_extruder_map` (H2D: index 0 = left = printer 1, index 1 = right = printer 0).
    public static func mapNozzleDiameters(_ rawDiameters: [String], physicalExtruderMap: [Int]) -> [Int: Double] {
        var result: [Int: Double] = [:]
        for (index, value) in rawDiameters.enumerated() {
            guard let size = Double(value), size.isFinite, size > 0 else { continue }
            result[physicalNozzleID(forOrcaIndex: index, physicalExtruderMap: physicalExtruderMap)] = size
        }
        return result
    }

    /// Resolves the physical printer nozzle ID for each filament slot.
    /// - `filament_map` is 1-based Orca extruder index (mapped through `physical_extruder_map[v - 1]`).
    /// - `filament_nozzle_map` is 0-based and counts nozzle groups (never subtracted by 1).
    /// - In automatic modes, `filament_map` is trusted only when the plate has a current slice.
    public static func resolveFilamentNozzleID(slot: Int,
                                               extruderCount: Int,
                                               sliced: Bool,
                                               filamentMapMode: String?,
                                               filamentMap: [Int]?,
                                               physicalExtruderMap: [Int],
                                               singleExtruderMultiMaterial: Bool = true) -> Int? {
        let isManual = filamentMapMode == "Manual" || filamentMapMode == "Nozzle Manual"
        if (isManual || sliced),
           let filamentMap,
           filamentMap.indices.contains(slot),
           filamentMap[slot] > 0 {
            guard filamentMap[slot] <= extruderCount else { return nil }
            return physicalNozzleID(forOrcaIndex: filamentMap[slot] - 1, physicalExtruderMap: physicalExtruderMap)
        }
        if extruderCount == 1 {
            return physicalExtruderMap.first ?? 0
        }
        if !singleExtruderMultiMaterial, slot >= 0, slot < extruderCount {
            return physicalNozzleID(forOrcaIndex: slot, physicalExtruderMap: physicalExtruderMap)
        }
        return nil
    }

    public static func canSend(projectModel: String?, printerModel: String?, isBambu: Bool) -> Bool {
        guard let printerModel else { return isBambu }
        return printerModel == projectModel
    }

    public static func machineWarnings(projectModel: String?, printerModel: String?,
                                       projectNozzles: [Int: Double], printerNozzles: [Int: Double],
                                       projectBed: Int?, installedBed: Int?) -> [MachineWarning] {
        var warnings: [MachineWarning] = []
        if let projectModel, let printerModel, !projectModel.isEmpty, !printerModel.isEmpty, projectModel != printerModel {
            warnings.append(.model(expected: projectModel, installed: printerModel))
        }
        for (id, diameter) in projectNozzles.sorted(by: { $0.key < $1.key }) {
            if let measured = printerNozzles[id] {
                if abs(measured - diameter) > 0.005 {
                    warnings.append(.nozzleDiameter(id: id, expected: diameter, installed: measured))
                }
            } else if !printerNozzles.isEmpty {
                warnings.append(.nozzleMissing(id: id))
            }
        }
        if let projectBed, let installedBed, projectBed != installedBed {
            warnings.append(.bed(expected: projectBed, installed: installedBed))
        }
        return warnings
    }

    public static func suggestions(filaments: [SyncProjectFilament], spools: [SyncSpool],
                                   profiles: [SyncProfile], ids: SyncFilamentIDs,
                                   selections: [Int: String] = [:]) -> [PrinterSyncMatch] {
        // A single reel can supply several project slots. It is not consumed by matching.
        filaments.map { filament in
            if filament.mixed { return PrinterSyncMatch(filament: filament, spool: nil, profile: nil, warnings: [.mixedFilament]) }
            let spool: SyncSpool?
            if let selected = selections[filament.id] {
                spool = spools.first { $0.id == selected }
            } else {
                let material = normalized(filament.material)
                let matching = spools.filter {
                    $0.occupancy == .occupied
                        && (material == nil || normalized($0.material) == material)
                }
                spool = matching.min { a, b in
                    let aNozzle = nozzleRank(a, filament), bNozzle = nozzleRank(b, filament)
                    if aNozzle != bNozzle { return aNozzle < bNozzle }
                    let aProfile = resolve(a, profiles: profiles, ids: ids, preferred: filament.profileName)
                    let bProfile = resolve(b, profiles: profiles, ids: ids, preferred: filament.profileName)
                    let aKnown = aProfile.profile != nil && a.color != nil
                    let bKnown = bProfile.profile != nil && b.color != nil
                    if aKnown != bKnown { return aKnown }
                    let aColor = filament.color?.distance(to: a.color) ?? 0, bColor = filament.color?.distance(to: b.color) ?? 0
                    if aColor != bColor { return aColor < bColor }
                    return a.id < b.id
                }
            }
            guard let spool else {
                let warning: PrinterSyncMatch.Warning =
                    !spools.isEmpty && spools.allSatisfy { $0.occupancy == .empty } ? .emptySlot : .noMaterial
                return PrinterSyncMatch(filament: filament, spool: nil, profile: nil, warnings: [warning])
            }

            var warnings: [PrinterSyncMatch.Warning] = []
            if spool.occupancy == .empty { warnings.append(.emptySlot) }
            if spool.occupancy == .unknown { warnings.append(.unknownOccupancy) }
            if let material = normalized(filament.material), material != normalized(spool.material) {
                warnings.append(normalized(spool.material) == nil ? .noMaterial : .differentMaterial)
            }
            if let nozzle = filament.nozzleID, spool.nozzleID != nozzle {
                warnings.append(spool.nozzleID == nil ? .unknownNozzle : .differentNozzle)
            }
            if spool.color == nil { warnings.append(.missingColor) }
            let resolved = resolve(spool, profiles: profiles, ids: ids, preferred: filament.profileName)
            if let warning = resolved.warning, !warnings.contains(warning) { warnings.append(warning) }
            return PrinterSyncMatch(filament: filament, spool: spool, profile: resolved.profile, warnings: warnings)
        }
    }

    private static func resolve(_ spool: SyncSpool, profiles: [SyncProfile], ids: SyncFilamentIDs,
                                preferred: String?) -> (profile: SyncProfile?, warning: PrinterSyncMatch.Warning?) {
        let matches: [SyncProfile]
        let description: String
        if let preset = spool.presetID, !preset.isEmpty {
            let keys = ids.candidates(for: preset)
            description = keys.joined(separator: " / ")
            // An unrecognized reported ID remains an ID, even when the material is known.
            let identified = profiles.filter { !$0.presetIDs.isDisjoint(with: keys) }
            matches = identified.filter { profile in
                guard let reported = normalized(spool.material), let actual = normalized(profile.material) else { return true }
                // Bambu reports support material as "PLA-S", while its profile says "PLA".
                return reported == actual || reported == actual + "-S"
            }
            if !identified.isEmpty && matches.isEmpty { return (nil, .differentMaterial) }
        } else if let material = normalized(spool.material) {
            description = material
            matches = profiles.filter { normalized($0.material) == material }
        } else {
            return (nil, .noMaterial)
        }
        if let match = matches.first(where: { $0.id == preferred }) { return (match, nil) }
        if matches.count == 1 { return (matches.first, nil) }
        return (nil, matches.isEmpty ? .unknownProfile(description) : .ambiguousProfile)
    }

    private static func normalized(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text.uppercased()
    }

    private static func nozzleRank(_ spool: SyncSpool, _ filament: SyncProjectFilament) -> Int {
        guard let nozzle = filament.nozzleID else { return 0 }
        if spool.nozzleID == nozzle { return 0 }
        return spool.nozzleID == nil ? 1 : 2
    }
}
