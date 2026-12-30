import Foundation

public enum EngineError: LocalizedError, Equatable, Sendable {
    case unavailable, invalidResponse, invalidFile, invalidArgument
    case core(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable: tr("Engine nicht enthalten")
        case .invalidResponse: tr("Die Engine hat eine ungültige Antwort gesendet.")
        case .invalidFile: tr("Bitte eine lokale Datei im Format STL, 3MF, STEP/STP, OBJ, AMF, GLB, FBX, DRC oder SVG auswählen.")
        case .invalidArgument: tr("Die Eingabe ist ungültig.")
        case .core(let message): message
        }
    }
}

// Implemented by the native adapter once the iOS core is linked. Both calls
// are synchronous on the engine thread. Retain the host for worker callbacks.
public protocol EngineTransport: Sendable {
    func initialize(resources: String, data: String, language: String, host: EngineHost) throws -> Data
    func call(_ command: String, arguments: Data) throws -> Data
}

func engineDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase
    return decoder
}

private struct Reply<Value: Decodable>: Decodable {
    let value: Value
    enum Key: CodingKey { case ok, error }
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        guard c.contains(.ok) != c.contains(.error) else { throw EngineError.invalidResponse }
        if c.contains(.error) { throw EngineError.core(try c.decode(String.self, forKey: .error)) }
        value = try c.decode(Value.self, forKey: .ok)
    }
}

// NSCondition protects the FIFO and stop flag. A serial dispatch queue alone
// would allow thread migration between invocations of the C++ core.
private final class EngineThread: @unchecked Sendable {
    private let condition = NSCondition()
    private var jobs: [@Sendable () -> Void] = []
    private var stopped = false

    init() {
        let thread = Thread { [self] in
            while let job = next() {
                #if canImport(ObjectiveC)
                autoreleasepool(invoking: job)
                #else
                job()
                #endif
            }
        }
        thread.name = "MobileSlicer.engine"
        thread.start()
    }

    private func next() -> (@Sendable () -> Void)? {
        condition.lock()
        defer { condition.unlock() }
        while jobs.isEmpty && !stopped { condition.wait() }
        return jobs.isEmpty ? nil : jobs.removeFirst()
    }

    func stop() {
        condition.lock()
        stopped = true
        condition.signal()
        condition.unlock()
    }

    func run<T: Decodable & Sendable>(_ operation: @escaping @Sendable () throws -> Data) async throws -> T {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            condition.lock()
            jobs.append {
                do {
                    let bytes = try operation()
                    let reply = try engineDecoder().decode(Reply<T>.self, from: bytes)
                    continuation.resume(returning: reply.value)
                } catch is DecodingError {
                    continuation.resume(throwing: EngineError.invalidResponse)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            condition.signal()
            condition.unlock()
        }
    }
}

public enum ResetTarget: String, Sendable { case saved, system }
public enum ExportFormat: Sendable {
    case sliced3MF(plate: Int), allSliced3MF, gcode(plate: Int), generic3MF, stl(selectionOnly: Bool)
}

public final class EngineClient: Sendable {
    private let transport: any EngineTransport
    private let worker: EngineThread
    let resourcesURL: URL
    public let info: EngineInfo

    public init(transport: any EngineTransport, resources: URL, data: URL, language: String = "de",
                host: EngineHost) async throws {
        guard resources.isFileURL, data.isFileURL else { throw EngineError.invalidFile }
        self.transport = transport
        resourcesURL = resources
        let queue = EngineThread()
        worker = queue
        do {
            info = try await queue.run {
                try transport.initialize(resources: resources.path, data: data.path, language: language, host: host)
            }
        } catch {
            queue.stop()
            throw error
        }
    }

    deinit { worker.stop() }

    func call<T: Decodable & Sendable>(_ command: String, _ args: [String: JSONValue] = [:]) async throws -> T {
        try await worker.run { [transport] in
            try transport.call(command, arguments: JSONEncoder().encode(args))
        }
    }

    public func drainCallbacks() async throws {
        let _: JSONValue = try await call("core.call_after")
    }

    public func project() async throws -> Project { try await call("project.state") }
    public func newProject() async throws -> Project { try await call("project.new") }
    public func undo() async throws -> Project { try await call("project.undo") }
    public func redo() async throws -> Project { try await call("project.redo") }

    /// `name` for a file that is called differently on disk.
    public func open(_ file: URL, name: String? = nil) async throws -> Project {
        try await load([file], newProject: true, loadConfig: true, name: name)
    }

    public func importModels(_ files: [URL], loadConfig: Bool = false) async throws -> Project {
        try await load(files, newProject: false, loadConfig: loadConfig)
    }

    private func load(_ files: [URL], newProject: Bool, loadConfig: Bool, name: String? = nil) async throws -> Project {
        guard !files.isEmpty, files.allSatisfy({ ModelFormat(file: $0) != nil }) else { throw EngineError.invalidFile }
        return try await call("project.load", [
            "paths": .array(files.map { .string($0.path) }),
            "names": .array(files.map { .string(name ?? $0.lastPathComponent) }),
            "new_project": .bool(newProject), "load_config": .bool(loadConfig)
        ])
    }

    public func save(to file: URL) async throws -> Project {
        guard ModelFormat(file: file) == .threeMF else { throw EngineError.invalidFile }
        return try await call("project.save", ["path": .string(file.path), "name": .string(file.lastPathComponent)])
    }

    /// Saves without renaming the open project and keeps it unsaved until `markSaved()` confirms storage.
    /// Without `pictures` nothing is drawn, which iOS does not allow in the background.
    public func saveCopy(to file: URL, pictures: Bool = true) async throws {
        guard ModelFormat(file: file) == .threeMF else { throw EngineError.invalidFile }
        let _: Project = try await call("project.save", [
            "path": .string(file.path),
            "pictures": .bool(pictures),
            "keep_dirty": .bool(true)
        ])
    }

    /// Marks the open project as saved if nothing changed since the last `saveCopy`.
    @discardableResult
    public func markSaved() async throws -> Project {
        try await call("project.mark_saved")
    }

    /// Writes the picture of the first plate. false when the 3MF has none.
    public func writePicture(of project: URL, to file: URL) async throws -> Bool {
        try await call("project.thumbnail", ["path": .string(project.path), "to": .string(file.path)])
    }

    public func select(_ items: [Selection], add: Bool = false) async throws -> Project {
        let selection = items.map { item in
            JSONValue.object(["obj": .integer(item.obj), "inst": .integer(item.inst), "vol": .integer(item.vol)])
        }
        return try await call("selection.set", ["items": .array(selection), "add": .bool(add)])
    }

    public func deleteSelection() async throws -> Project { try await call("selection.delete") }
    /// Keep a single batch bounded on mobile. The original counts toward the total in the editor.
    public static let duplicationTotals = 2...50

    public func duplicateSelection(total: Int, in original: Project) async throws -> Project {
        guard Self.duplicationTotals.contains(total) else { throw EngineError.invalidArgument }
        let current = try await project()
        guard current.selection == original.selection, current.currentPlate == original.currentPlate,
              current.matchesDocument(original) else { throw EngineError.core(tr("Die Objektauswahl hat sich geändert.")) }
        if let problem = current.duplicationProblem { throw EngineError.core(problem) }
        return try await duplicateSelection(copies: total - 1)
    }

    public func duplicateSelection(copies: Int = 1) async throws -> Project {
        guard copies > 0, copies < Self.duplicationTotals.upperBound else { throw EngineError.invalidArgument }
        return try await call("objects.clone", ["copies": .integer(copies)])
    }
    public func rename(object: Int, name: String) async throws -> Project {
        try await call("object.rename", ["obj": .integer(object), "name": .string(name)])
    }
    public func transform(object: Int, instance: Int = 0) async throws -> Transform {
        try await call("object.transform_get", ["obj": .integer(object), "inst": .integer(instance)])
    }
    public func setTransform(object: Int, instance: Int = 0, offset: SIMD3<Double>? = nil,
                             rotation: SIMD3<Double>? = nil, scale: SIMD3<Double>? = nil,
                             mirror: SIMD3<Double>? = nil, drop: Bool = true) async throws -> Project {
        var args: [String: JSONValue] = ["obj": .integer(object), "inst": .integer(instance), "drop": .bool(drop)]
        for (key, vector) in [("offset", offset), ("rotation", rotation), ("scale", scale), ("mirror", mirror)] {
            if let v = vector { args[key] = .array([.number(v.x), .number(v.y), .number(v.z)]) }
        }
        return try await call("object.transform", args)
    }

    public func arrange(plate: Int) async throws -> Project { try await call("arrange", ["plate": .integer(plate)]) }
    public func orient() async throws -> Project { try await call("orient") }
    public func addPlate() async throws -> Project { try await call("plate.add") }
    public func selectPlate(_ index: Int) async throws -> Project { try await call("plate.select", ["plate": .integer(index)]) }
    public func duplicatePlate(_ index: Int) async throws -> Project { try await call("plate.duplicate", ["plate": .integer(index)]) }
    public func deletePlate(_ index: Int) async throws -> Project { try await call("plate.delete", ["plate": .integer(index)]) }
    public func updatePlate(_ index: Int, name: String? = nil, locked: Bool? = nil) async throws -> Project {
        var args: [String: JSONValue] = ["plate": .integer(index)]
        if let name { args["name"] = .string(name) }
        if let locked { args["locked"] = .bool(locked) }
        return try await call("plate.set", args)
    }

    public func presets() async throws -> Presets { try await call("presets.state") }
    public func listPresets(_ type: PresetKind, all: Bool = false) async throws -> [Preset] {
        try await call("presets.list", ["type": .string(type.rawValue), "all": .bool(all)])
    }
    public func selectPreset(_ type: PresetKind, name: String, slot: Int? = nil) async throws -> Presets {
        var args: [String: JSONValue] = ["type": .string(type.rawValue), "name": .string(name)]
        if let slot {
            guard type == .filament, slot >= 0 else { throw EngineError.invalidArgument }
            args["slot"] = .integer(slot)
        }
        return try await call("presets.select", args)
    }
    public func savePreset(_ type: PresetKind, name: String, toProject: Bool = false) async throws -> Presets {
        try await call("presets.save", ["type": .string(type.rawValue), "name": .string(name), "to_project": .bool(toProject)])
    }
    public struct NameCheck: Decodable, Sendable {
        public enum Level: String, Decodable, Sendable { case ok, warning, error }
        public let level: Level
        public let info: String
    }
    public func checkPresetName(_ type: PresetKind, name: String) async throws -> NameCheck {
        try await call("presets.validate_name", ["type": .string(type.rawValue), "name": .string(name)])
    }
    /// Deletes the selected profile. Orca then selects the one it was made from.
    public func deleteSelectedPreset(_ type: PresetKind) async throws -> Presets {
        try await call("presets.delete", ["type": .string(type.rawValue)])
    }
    public func schema() async throws -> [String: SettingDefinition] { try await call("config.schema") }
    public func settings(_ type: PresetKind) async throws -> Settings {
        try await call("config.get", ["type": .string(type.rawValue)])
    }
    public func setSettingsMode(_ mode: SettingsMode) async throws {
        let accepted: Bool = try await call("config.set_mode", ["mode": .string(mode.rawValue)])
        guard accepted else { throw EngineError.invalidResponse }
    }
    public func set(_ type: PresetKind, key: String, value: SettingValue, index: Int? = nil) async throws -> Settings {
        var args = settingArguments(key, value: value, index: index)
        args["type"] = .string(type.rawValue)
        return try await call("config.set", args)
    }

    public func objectSettings(_ selection: Selection) async throws -> Settings {
        try await call("objconfig.get", ["obj": .integer(selection.obj), "vol": .integer(selection.vol)])
    }

    public func setObjectSetting(_ selection: Selection, key: String, value: SettingValue,
                                 index: Int? = nil) async throws -> Settings {
        var args = settingArguments(key, value: value, index: index)
        args["obj"] = .integer(selection.obj)
        args["vol"] = .integer(selection.vol)
        return try await call("objconfig.set", args)
    }

    public func resetObjectSetting(_ selection: Selection, key: String) async throws -> Settings {
        try await call("objconfig.reset", ["obj": .integer(selection.obj), "vol": .integer(selection.vol),
                                         "key": .string(key)])
    }

    private func settingArguments(_ key: String, value: SettingValue, index: Int?) -> [String: JSONValue] {
        var args: [String: JSONValue] = ["key": .string(key)]
        switch value {
        case .scalar(let text): args["value"] = .string(text)
        case .vector(let values): args["value"] = .array(values.map(JSONValue.string))
        }
        if let index { args["index"] = .integer(index) }
        return args
    }
    public func reset(_ type: PresetKind, key: String, to target: ResetTarget = .saved) async throws -> Settings {
        try await call("config.reset", ["type": .string(type.rawValue), "key": .string(key), "to": .string(target.rawValue)])
    }

    /// nil slices all plates. Results arrive independently through EngineHost.
    public func slice(plate: Int?) async throws -> SliceStart {
        try await call("slice.start", ["plate": .integer(plate ?? -1)])
    }
    public func cancelSlice() async throws -> Bool { try await call("slice.cancel") }
    public func gcodeName(plate: Int) async throws -> String {
        try await call("slice.gcode_name", ["plate": .integer(plate)])
    }
    public func export(_ format: ExportFormat, to file: URL) async throws {
        guard file.isFileURL else { throw EngineError.invalidFile }
        let path = JSONValue.string(file.path)
        let _: JSONValue = switch format {
        case .sliced3MF(let index): try await call("project.export_sliced", ["path": path, "plate": .integer(index)])
        case .allSliced3MF: try await call("project.export_sliced", ["path": path, "all": .bool(true)])
        case .gcode(let index): try await call("slice.export_gcode", ["path": path, "plate": .integer(index)])
        case .generic3MF: try await call("export.generic_3mf", ["path": path])
        case .stl(let selection): try await call("export.stl", ["path": path, "selection_only": .bool(selection)])
        }
    }
}
