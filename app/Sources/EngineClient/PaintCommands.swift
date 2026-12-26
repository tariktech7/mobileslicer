import Foundation

public enum PaintKind: String, CaseIterable, Identifiable, Sendable {
    case color = "mmu", support, seam, fuzzy
    public var id: String { rawValue }

    public var gizmo: EditingGizmo {
        switch self { case .color: .paintColor; case .support: .paintSupport; case .seam: .paintSeam; case .fuzzy: .paintFuzzy }
    }

    /// The tools each of Orca's painting gizmos offers.
    public var tools: [PaintTool] {
        switch self {
        case .color: [.circle, .sphere, .pointer, .height, .fill, .gapFill]
        case .support: [.circle, .sphere, .fill]
        case .seam: [.circle, .sphere]
        case .fuzzy: [.circle, .sphere, .pointer, .smartFill]
        }
    }
}

public enum PaintTool: String, Sendable {
    case circle, sphere, pointer, fill, height = "height_range", smartFill = "smart_fill", gapFill = "gap_fill"
    public var isBrush: Bool { self == .circle || self == .sphere }
}

public struct PaintState: Decodable, Equatable, Sendable {
    public let kind, tool: String
    public let object, mode, extruder: Int
    public let radius, smartFillAngle, height, highlightAngle, gapArea: Double
    public let overhangsOnly, verticalOnly, horizontalOnly: Bool
    public let colors: [String]
}

public enum PaintChange: Sendable {
    case tool(PaintTool), mode(Int), filament(Int), radius(Double), fillAngle(Double), height(Double), gapArea(Double)
    case highlight(Double), overhangsOnly(Bool), verticalOnly(Bool), horizontalOnly(Bool)

    var argument: (String, JSONValue) {
        switch self {
        case .tool(let x): ("tool", .string(x.rawValue))
        case .mode(let x): ("mode", .integer(x))
        case .filament(let x): ("extruder", .integer(x))
        case .radius(let x): ("radius", .number(x))
        case .fillAngle(let x): ("smart_fill_angle", .number(x))
        case .height(let x): ("height", .number(x))
        case .gapArea(let x): ("gap_area", .number(x))
        case .highlight(let x): ("highlight_angle", .number(x))
        case .overhangsOnly(let x): ("overhangs_only", .bool(x))
        case .verticalOnly(let x): ("vertical_only", .bool(x))
        case .horizontalOnly(let x): ("horizontal_only", .bool(x))
        }
    }
}

extension EngineClient {
    public func paintState() async throws -> PaintState { try await call("paint.state") }
    public func setPaint(_ change: PaintChange) async throws -> PaintState {
        let (key, value) = change.argument
        return try await call("paint.set", [key: value])
    }
    public func erasePaint() async throws -> PaintState { try await call("paint.erase_all") }
    public func fillPaintGaps() async throws -> PaintState { try await call("paint.gap_fill") }
}
