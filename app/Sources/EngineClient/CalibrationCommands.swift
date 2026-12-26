import Foundation

public enum CalibrationKind: String, CaseIterable, Identifiable, Sendable {
    case temperature = "temp", flow = "flowrate", pressureAdvance = "pa", volumetricSpeed = "max_flowrate"
    case retraction, cornering, vfa, shapingFrequency = "is_freq", shapingDamping = "is_damp"
    public var id: String { rawValue }
}

public struct CalibrationForm: Decodable, Sendable {
    public struct Field: Decodable, Sendable {
        public let kind, label: String
        public let key, unit, tooltip: String?
        public let options: [String]?
        public let value: JSONValue?
    }
    public let title: String
    public let fields: [Field]

    public var initialValues: [String: JSONValue] {
        Dictionary(fields.compactMap { field in
            guard let key = field.key, let value = field.value else { return nil }
            return (key, value)
        }, uniquingKeysWith: { first, _ in first })
    }
}

public struct CalibrationUpdate: Decodable, Sendable {
    public let values: [String: JSONValue]
    public let enabled: [String: Bool]
}

public struct CalibrationResult: Decodable, Sendable {
    /// False when Orca rejected the values and kept its dialog open.
    public let accepted: Bool
    public let project: Project
    private enum CodingKeys: String, CodingKey { case accepted = "closed" }
    public init(from decoder: any Decoder) throws {
        accepted = try decoder.container(keyedBy: CodingKeys.self).decode(Bool.self, forKey: .accepted)
        project = try Project(from: decoder)
    }
}

extension EngineClient {
    public func calibrationForm(_ kind: CalibrationKind) async throws -> CalibrationForm {
        try await call("calib.dialog", ["kind": .string(kind.rawValue)])
    }
    public func updateCalibration(_ kind: CalibrationKind, values: [String: JSONValue]) async throws -> CalibrationUpdate {
        try await call("calib.update", ["kind": .string(kind.rawValue), "values": .object(values)])
    }
    /// Replaces the open project. Orca ignores a declined "save first?" for most tests and would add the test to
    /// the user's project, so the project is always emptied first.
    public func runCalibration(_ kind: CalibrationKind, values: [String: JSONValue]) async throws -> CalibrationResult {
        _ = try await discardProject()
        return try await call("calib.run", ["kind": .string(kind.rawValue), "values": .object(values)])
    }
}
