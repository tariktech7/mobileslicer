import Foundation

public struct EngineInfo: Decodable, Sendable {
    public let version, language, error: String
    public let firstRun: Bool
}

public enum ModelFormat: String, CaseIterable, Sendable {
    case stl, threeMF = "3mf", step, obj, amf, glb, fbx, drc, svg

    /// All file name endings the app opens, in small letters.
    public static let fileExtensions = allCases.map(\.rawValue) + ["stp"]

    public init?(file: URL) {
        guard file.isFileURL else { return nil }
        let ext = file.pathExtension.lowercased()
        self.init(rawValue: ext == "stp" ? "step" : ext)
    }
}

public struct Selection: Codable, Hashable, Sendable {
    public let obj, inst, vol: Int

    public init(object: Int, instance: Int = -1, volume: Int = -1) {
        obj = object
        inst = instance
        vol = volume
    }
}

public struct Project: Decodable, Sendable {
    public struct Object: Decodable, Equatable, Sendable {
        public struct Instance: Decodable, Equatable, Sendable {
            public let plate: Int
            public let printable, outside: Bool
            public let offset: [Double]
        }

        public struct Volume: Decodable, Equatable, Sendable {
            public let name: String
            public let extruder: Int
            public let text, svg: Bool
            public let type: String?

            /// nil for kinds without their own entry in the app, such as precise seams.
            public var kind: PartKind? { type.flatMap(PartKind.init(rawValue:)) }
        }

        public let name: String
        public let printable: Bool
        public let instances: [Instance]
        public let volumes: [Volume]
        public let size: [Double]
        public let extruder, facets: Int
    }

    public struct Plate: Decodable, Sendable {
        public let name: String
        public let count: Int
        public let locked, outside, sliced: Bool
    }

    public let project: String
    public let objects: [Object]
    public let selection: [Selection]
    public let plates: [Plate]
    public let currentPlate: Int
    public let dirty, canUndo, canRedo, onlyGcode: Bool
    public let undoName, redoName: String
    public let canceled: Bool?

    /// The core has no document ID. Selection, current plate and slice flags can change without replacing a document.
    public func matchesDocument(_ previous: Project?) -> Bool {
        guard let previous else { return false }
        return project == previous.project && onlyGcode == previous.onlyGcode && objects == previous.objects &&
            canUndo == previous.canUndo && canRedo == previous.canRedo &&
            undoName == previous.undoName && redoName == previous.redoName &&
            plates.elementsEqual(previous.plates) { lhs, rhs in
                lhs.name == rhs.name && lhs.count == rhs.count && lhs.locked == rhs.locked
            }
    }

    public func shouldAutosave(alreadySaved: Bool) -> Bool {
        !onlyGcode && (alreadySaved || !objects.isEmpty)
    }

    /// A part is shared by every instance. Only an explicit instance selection is local to one copy.
    public var duplicationProblem: String? {
        guard !onlyGcode, plates.indices.contains(currentPlate), selection.count == 1,
              let item = selection.first, objects.indices.contains(item.obj) else {
            return tr("Die Objektauswahl hat sich geändert.")
        }
        let object = objects[item.obj]
        guard !object.instances.isEmpty, item.inst == -1 || object.instances.indices.contains(item.inst),
              item.vol == -1 || object.volumes.indices.contains(item.vol) else {
            return tr("Die Objektauswahl hat sich geändert.")
        }
        if plates[currentPlate].locked { return tr("Entsperre die aktive Platte, um die Auswahl zu duplizieren.") }
        let affected = item.inst >= 0 && item.vol < 0 ? [object.instances[item.inst]] : object.instances
        guard affected.allSatisfy({ $0.plate == currentPlate }) else {
            return tr("Wähle unter „Objekte“ eine Instanz auf der aktiven Platte. Du kannst nur auf dieser Platte duplizieren.")
        }
        return nil
    }

    /// The core may fall back to the same position repeatedly when the plate is full.
    public func copiesNeedReview(from before: Project) -> Bool {
        guard let item = before.selection.first else { return true }
        if item.vol >= 0 {
            guard objects.indices.contains(item.obj) else { return true }
            return objects[item.obj].instances.contains { $0.outside || $0.plate != before.currentPlate }
        }
        var positions = Set(before.objects.flatMap { $0.instances.map(\.offset) })
        for copy in objects.dropFirst(before.objects.count) {
            for instance in copy.instances {
                if instance.outside || instance.plate != before.currentPlate || !positions.insert(instance.offset).inserted {
                    return true
                }
            }
        }
        return false
    }
}

/// Trust the loaded project's slices until the first edit. After that, require a fresh result for each plate.
public struct PlateSlices: Sendable {
    private var refreshed: Set<Int>?

    public init() {}

    public mutating func invalidate() { refreshed = [] }

    public mutating func finished(_ plate: Int) { refreshed?.insert(plate) }

    public func hasToolpaths(in project: Project) -> Bool {
        hasToolpaths(on: project.currentPlate, in: project)
    }

    public func hasToolpaths(on plate: Int, in project: Project) -> Bool {
        guard refreshed?.contains(plate) != false else { return false }
        return (project.onlyGcode && plate == project.currentPlate) ||
            (project.plates.indices.contains(plate) && project.plates[plate].sliced)
    }
}

public struct Transform: Decodable, Sendable {
    public let offset, rotation, scale, mirror, size, bboxMin: [Double]
}

public enum PresetKind: String, Codable, Sendable, CaseIterable {
    case printer, filament, process = "print"
}

public struct Preset: Decodable, Sendable {
    public let name, label: String
    public let compatible, dirty, system, user, project: Bool
    public let selected: Bool?
    public let vendor, color, filamentType, printerModel: String?
    public let nozzleDiameter: Double?
    public let bedType: SyncBedTypes?

    /// Saved by the user in the app, not shipped with Orca and not part of an opened project.
    public var own: Bool { user && !system && !project }
}

public struct Presets: Decodable, Sendable {
    public struct Filament: Decodable, Equatable, Sendable {
        public let name, label, type, color: String
        public let compatible: Bool
        public let mixed: Bool?
    }
    public let printer, print, filament: Preset
    public let filaments: [Filament]
    public let technology: String
    public let extruders: Int
    public let canceled: Bool?
}

public struct SettingDefinition: Decodable, Sendable {
    public enum Kind: String, Decodable, Sendable {
        case float, floats, int, ints, string, strings, percent, percents, point, points, point3
        case bool, bools, enumeration = "enum", enums, none
        case floatOrPercent = "float_or_percent", floatsOrPercents = "floats_or_percents"
        case intGroups = "ints_groups", pointGroups = "points_groups"
    }
    public let type: Kind
    public let label, fullLabel, category, tooltip, sidetext, mode: String
    public let min, max, maxLiteral: Double?
    public let enumValues, enumLabels: [String]?
    public let readonly, nullable, multiline: Bool?
}

// Settings.cpp serializes even numeric options as text, including units such as "%".
public enum SettingValue: Codable, Sendable, Equatable {
    case scalar(String)
    case vector([String])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let text = try? c.decode(String.self) { self = .scalar(text) }
        else { self = .vector(try c.decode([String].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .scalar(let text): try c.encode(text)
        case .vector(let values): try c.encode(values)
        }
    }
}

public struct Settings: Decodable, Sendable {
    public let type: PresetKind
    public let preset: String
    public let mode: SettingsMode
    public let item: String?
    public let dirty, sysDiff: Set<String>
    public let values: [String: SettingValue?]
    public let enabled, visible: [String: Bool]
    public let labels: [String: String]
    public let enums: [String: [String]]?

    public func isChanged(_ key: String, index: Int? = nil) -> Bool {
        if dirty.contains(key) { return true }
        if let index { return dirty.contains(key + "#" + String(index)) }
        return dirty.contains { $0.hasPrefix(key + "#") }
    }
}

public enum SliceStart: Decodable, Sendable, Equatable {
    case started, busy, canceled

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let started = try? c.decode(Bool.self) { self = started ? .started : .busy }
        else if try c.decode([String: Bool].self)["canceled"] == true { self = .canceled }
        else { throw EngineError.invalidResponse }
    }
}

public struct SliceResult: Decodable, Sendable {
    public let plate: Int
    public let time, weight, cost, filamentM: Double
    public let conflict: String?
    public let warnings: [String]?
}
