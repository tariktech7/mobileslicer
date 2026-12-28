import Foundation

// Preserve additional dialog fields for editors that have their own reply formats.
public enum JSONValue: Codable, Sendable, Equatable {
    case null, bool(Bool), integer(Int), number(Double), string(String)
    case array([JSONValue]), object([String: JSONValue])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let x = try? c.decode(Bool.self) { self = .bool(x) }
        else if let x = try? c.decode(Int.self) { self = .integer(x) }
        else if let x = try? c.decode(Double.self) { self = .number(x) }
        else if let x = try? c.decode(String.self) { self = .string(x) }
        else if let x = try? c.decode([JSONValue].self) { self = .array(x) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let x): try c.encode(x)
        case .integer(let x): try c.encode(x)
        case .number(let x): try c.encode(x)
        case .string(let x): try c.encode(x)
        case .array(let x): try c.encode(x)
        case .object(let x): try c.encode(x)
        }
    }
}

public enum EngineQuestion: Sendable {
    public struct Button: Decodable, Sendable {
        public let id: Int
        public let label: String
    }
    public struct Message: Decodable, Sendable {
        public let message: String
        public let caption, icon, dsaLabel, checkbox: String?
        public let dsa, checkboxValue: Bool?
        public let buttons: [Button]
    }
    case message(Message)
    case stepMesh(linear: Double, angle: Double, split: Bool)
    case saveProject
    case unsavedChanges([String: JSONValue])
    case other(kind: String, fields: [String: JSONValue])

    public init(json: Data) throws {
        let fields = try JSONDecoder().decode([String: JSONValue].self, from: json)
        guard case .string(let kind) = fields["kind"] else { throw EngineError.invalidResponse }
        switch kind {
        case "message": self = .message(try engineDecoder().decode(Message.self, from: json))
        case "step_mesh":
            struct Mesh: Decodable { let linear, angle: Double; let split: Bool }
            let mesh = try JSONDecoder().decode(Mesh.self, from: json)
            self = .stepMesh(linear: mesh.linear, angle: mesh.angle, split: mesh.split)
        case "save_project": self = .saveProject
        case "unsaved_changes": self = .unsavedChanges(fields)
        default: self = .other(kind: kind, fields: fields)
        }
    }
}

public enum EngineEvent: Sendable {
    case project(Project), presets(Presets)
    case progress(percent: Int, text: String)
    case sliceStarted(plate: Int)
    case sliceProgress(plate: Int, percent: Int, text: String)
    case sliceWarning(plate: Int, text: String, needsSupport: Bool)
    case sliceDone(SliceResult)
    case sliceEmpty(plate: Int, text: String)
    case sliceError(plate: Int, text: String)
    case sliceCanceled(plate: Int)
    case sliceFinished(canceled: Bool)
    /// The core has written the file it asked for with `saveProject`, or could not.
    case projectSaved(Bool)
    case callAfter
    case other(kind: String, data: Data)

    public init(kind: String, data: Data) throws {
        struct Progress: Decodable { let percent: Int; let text: String }
        struct Plate: Decodable { let plate: Int }
        struct Slice: Decodable {
            let plate: Int
            let state: String
            let percent: Int?
            let needsSupport: Bool?
            let text: String?
        }
        let decoder = engineDecoder()
        switch kind {
        case "call_after": self = .callAfter
        case "project_saved":
            struct Saved: Decodable { let ok: Bool }
            self = .projectSaved(try decoder.decode(Saved.self, from: data).ok)
        case "project": self = .project(try decoder.decode(Project.self, from: data))
        case "presets": self = .presets(try decoder.decode(Presets.self, from: data))
        case "progress":
            let p = try decoder.decode(Progress.self, from: data)
            self = .progress(percent: p.percent, text: p.text)
        case "slice_started": self = .sliceStarted(plate: try decoder.decode(Plate.self, from: data).plate)
        case "slice_finished":
            struct Finished: Decodable { let canceled: Bool }
            self = .sliceFinished(canceled: try decoder.decode(Finished.self, from: data).canceled)
        case "slice":
            let s = try decoder.decode(Slice.self, from: data)
            switch s.state {
            case "progress":
                guard let percent = s.percent else { throw EngineError.invalidResponse }
                self = .sliceProgress(plate: s.plate, percent: percent, text: s.text ?? "")
            case "warning": self = .sliceWarning(plate: s.plate, text: s.text ?? "", needsSupport: s.needsSupport ?? false)
            case "done": self = .sliceDone(try decoder.decode(SliceResult.self, from: data))
            case "empty": self = .sliceEmpty(plate: s.plate, text: s.text ?? "")
            case "error": self = .sliceError(plate: s.plate, text: s.text ?? "")
            case "canceled": self = .sliceCanceled(plate: s.plate)
            default: self = .other(kind: kind, data: data)
            }
        default: self = .other(kind: kind, data: data)
        }
    }
}

public struct EngineHost: Sendable {
    public let event: @Sendable (EngineEvent) -> Void
    public let ask: @Sendable (EngineQuestion) -> [String: JSONValue]

    public init(event: @escaping @Sendable (EngineEvent) -> Void,
                ask: @escaping @Sendable (EngineQuestion) -> [String: JSONValue]) {
        self.event = event
        self.ask = ask
    }

    public func receive(kind: String, json: Data) throws {
        event(try EngineEvent(kind: kind, data: json))
    }

    public func answer(json: Data) throws -> Data {
        try JSONEncoder().encode(ask(try EngineQuestion(json: json)))
    }
}
