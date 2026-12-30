import Foundation

/// A modifier belongs to the whole model object, not one instance or volume.
/// Orca identifies it by the original pair of Z coordinates, not its row number.
public struct HeightRange: Decodable, Equatable, Hashable, Sendable {
    public let min, max, layerHeight: Double
    public let extruder: Int
    fileprivate var key: JSONValue { .array([.number(min), .number(max)]) }

    /// The field may display fewer decimals than Orca stores. An untouched endpoint must stay exact.
    public static func millimetres(_ input: String, initially shown: String, original: Double) throws -> Double {
        if input == shown { return original }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard text.allSatisfy({ $0.isNumber || $0 == "." }),
              let value = Double(text), value.isFinite else { throw EngineError.invalidArgument }
        return value
    }
}

public struct HeightRanges: Decodable, Equatable, Sendable {
    public let obj: Int
    public let ranges: [HeightRange]
}

public struct HeightRangeReply: Decodable, Sendable {
    public let project: Project
    public let layers: HeightRanges
    public let notice: String?

    private enum Key: CodingKey { case layers, notice }
    public init(from decoder: any Decoder) throws {
        // layers.* returns the regular project state and these two extra top-level members.
        project = try Project(from: decoder)
        let fields = try decoder.container(keyedBy: Key.self)
        layers = try fields.decode(HeightRanges.self, forKey: .layers)
        notice = try fields.decodeIfPresent(String.self, forKey: .notice)
    }
}

public enum HeightRangeChange: Sendable {
    case append
    case bounds(HeightRange, min: Double, max: Double)
    case layerHeight(HeightRange, Double)
    case remove(HeightRange)

    func command(for state: HeightRanges) throws -> (String, [String: JSONValue]) {
        guard state.obj >= 0 else { throw EngineError.invalidArgument }
        var args: [String: JSONValue] = ["obj": .integer(state.obj)]
        func requireRange(_ range: HeightRange) throws {
            guard state.ranges.contains(range) else { throw EngineError.core(tr("Dieser Höhenbereich ist nicht mehr vorhanden.")) }
        }
        switch self {
        case .append:
            // Only append after the last interval. Inserting in the middle can split a neighbour's settings.
            if let last = state.ranges.last { args["range"] = last.key; return ("layers.add_after", args) }
            return ("layers.add", args)
        case .bounds(let range, let lower, let upper):
            try requireRange(range)
            guard lower.isFinite, upper.isFinite, lower >= 0, upper > lower else {
                throw EngineError.core(tr("Der Start muss mindestens 0 mm betragen und unter dem Ende liegen."))
            }
            guard !state.ranges.contains(where: { $0 != range && lower < $0.max && $0.min < upper }) else {
                throw EngineError.core(tr("Höhenbereiche dürfen sich nicht überschneiden."))
            }
            args["range"] = range.key
            args["min"] = .number(lower)
            args["max"] = .number(upper)
        case .layerHeight(let range, let height):
            try requireRange(range)
            guard height.isFinite, height > 0 else { throw EngineError.core(tr("Die Schichthöhe muss größer als 0 mm sein.")) }
            args["range"] = range.key
            args["layer_height"] = .number(height)
        case .remove(let range):
            try requireRange(range)
            args["range"] = range.key
            return ("layers.delete", args)
        }
        // Never send bounds and layer height in the same edit: Orca validates them separately.
        return ("layers.edit", args)
    }
}

extension EngineClient {
    public func heightRanges(for object: Int) async throws -> HeightRangeReply {
        guard object >= 0 else { throw EngineError.invalidArgument }
        return try await heightRangeCall("layers.state", ["obj": .integer(object)], object: object)
    }

    public func updateHeightRanges(_ previous: HeightRanges, change: HeightRangeChange) async throws -> HeightRangeReply {
        let (command, args) = try change.command(for: previous)
        return try await heightRangeCall(command, args, object: previous.obj)
    }

    private func heightRangeCall(_ command: String, _ args: [String: JSONValue], object: Int) async throws -> HeightRangeReply {
        let reply: HeightRangeReply = try await call(command, args)
        guard reply.layers.obj == object else { throw EngineError.invalidResponse }
        return reply
    }
}
