import Foundation

public enum TransformAxis: Int, CaseIterable, Hashable, Sendable {
    case x, y, z
    public var title: String { ["X", "Y", "Z"][rawValue] }
}

/// The running drag of a handle in the 3D view.
public struct HandleDrag: Equatable, Sendable {
    public let tool: TransformTool
    /// nil: all axes at once.
    public let axis: TransformAxis?
    public let value: Double

    public init?(code: Int, value: Double) {
        guard code >= 0, code / 4 < 3 else { return nil }
        tool = [.move, .rotate, .scale][code / 4]
        axis = TransformAxis(rawValue: code % 4)
        self.value = value
    }

    /// The quarter turn the ring holds at. nil in between.
    public var quarter: Int? {
        guard tool == .rotate else { return nil }
        let turns = (value / 90).rounded()
        return abs(value - turns * 90) < 1e-6 ? Int(turns) : nil
    }

    public func text(_ locale: Locale) -> String {
        let name = axis.map { ["X", "Y", "Z"][$0.rawValue] } ?? "X Y Z"
        let number = (value == 0 ? 0 : value).formatted(.number.locale(locale).precision(.fractionLength(tool == .scale ? 0 : 1)))
        return switch tool { case .move: "\(name)  \(number) mm"; case .rotate: "\(name)  \(number)°"; case .scale: "\(name)  \(number) %" }
    }
}

public enum TransformTool: String, Hashable, Sendable {
    case move, rotate, scale

    public var gizmo: EditingGizmo {
        switch self { case .move: .move; case .rotate: .rotate; case .scale: .scale }
    }

    public func initial(_ t: Transform) -> [Double] {
        switch self {
        case .move: t.offset
        case .rotate: t.rotation
        case .scale: t.scale.map { $0 * 100 }
        }
    }

    /// Sizes in millimetres as the percentages the scale tool works with. `size` is the current size.
    public static func percentages(_ millimetres: [String], size: [Double], scale: [Double],
                                   lockedAxis: TransformAxis? = nil) throws -> [String] {
        try convertScale(millimetres, from: size, to: scale, lockedAxis: lockedAxis)
    }

    public static func millimetres(_ percentages: [String], size: [Double], scale: [Double],
                                   lockedAxis: TransformAxis? = nil) throws -> [String] {
        try convertScale(percentages, from: scale, to: size, lockedAxis: lockedAxis)
    }

    private static func convertScale(_ input: [String], from: [Double], to: [Double],
                                     lockedAxis: TransformAxis?) throws -> [String] {
        guard input.count == 3, from.count == 3, to.count == 3,
              (from + to).allSatisfy({ $0.isFinite && $0 > 0 }) else { throw EngineError.invalidArgument }
        return try input.indices.map { index in
            let source = lockedAxis?.rawValue ?? index
            let text = input[source].trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
            guard let wanted = Double(text), wanted.isFinite, wanted > 0 else { throw EngineError.invalidArgument }
            let converted = to[index] * (wanted / from[source])
            guard converted.isFinite, converted > 0 else { throw EngineError.invalidArgument }
            return String(converted)
        }
    }

    /// The inspector edits absolute values. Locked scale applies one ratio to
    /// the three existing scales, so existing nonuniform proportions survive.
    public func values(_ input: [String], initial: [Double], axis: TransformAxis, locked: Bool) throws -> SIMD3<Double> {
        guard input.count == 3, initial.count == 3 else { throw EngineError.invalidArgument }
        let values = input.compactMap { text in
            Double(text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        }
        guard values.count == 3, values.allSatisfy(\.isFinite) else { throw EngineError.invalidArgument }
        if self != .scale { return SIMD3(values[0], values[1], values[2]) }
        if locked {
            let dimension = axis.rawValue
            guard initial[dimension] > 0 else { throw EngineError.invalidArgument }
            let scaled = initial.map { $0 * (values[dimension] / initial[dimension]) / 100 }
            guard scaled.allSatisfy({ $0.isFinite && $0 > 0 }) else { throw EngineError.invalidArgument }
            return SIMD3(scaled[0], scaled[1], scaled[2])
        }
        guard values.allSatisfy({ $0 > 0 }) else { throw EngineError.invalidArgument }
        return SIMD3(values[0] / 100, values[1] / 100, values[2] / 100)
    }
}

/// What a part does to its object. The names are the core's.
public enum PartKind: String, CaseIterable, Identifiable, Sendable {
    case part, negative, modifier, supportBlocker = "support_blocker", supportEnforcer = "support_enforcer"
    public var id: String { rawValue }

    /// ModelVolumeType in libslic3r/Model.hpp
    var number: Int { Self.allCases.firstIndex(of: self) ?? 0 }
}

/// Orca's built-in shapes, a tenth of the plate in size.
public enum PrimitiveShape: String, CaseIterable, Identifiable, Sendable {
    case cube = "Cube", cylinder = "Cylinder", sphere = "Sphere", cone = "Cone", disc = "Disc", torus = "Torus"
    public var id: String { rawValue }
}

public struct ViewportPick: Decodable, Sendable {
    public struct Face: Decodable, Sendable {
        public let obj, inst: Int
        public let normal: [Double]
    }

    public let hit: Bool
    public let obj, inst, vol, plate: Int?
    public let face: Face?

    public init(json: String) throws {
        self = try engineDecoder().decode(Self.self, from: Data(json.utf8))
    }

    private enum CodingKeys: String, CodingKey { case hit, obj, inst, vol, plate, face = "flatten" }

    public var selection: Selection? {
        guard hit, let obj, obj >= 0 else { return nil }
        return Selection(object: obj, instance: inst ?? -1)
    }

    /// A tap on a negative part or modifier means that part, a tap on the model means the whole object.
    public func selection(in project: Project?) -> Selection? {
        guard let whole = selection, let vol, let project, project.objects.indices.contains(whole.obj),
              project.objects[whole.obj].volumes.indices.contains(vol),
              project.objects[whole.obj].volumes[vol].type != PartKind.part.rawValue else { return selection }
        return Selection(object: whole.obj, instance: whole.inst, volume: vol)
    }
}

public struct CutPlane: Decodable, Sendable {
    public let valid: Bool
    public let z, minZ, maxZ: Double?
}

public enum EditingGizmo: String, Sendable { 
    case move = "Move", rotate = "Rotate", scale = "Scale"
    case none = "", lay = "Lay on face", cut = "Cut"
    case paintColor = "Color painting", paintSupport = "Support painting", paintSeam = "Seam painting"
    case paintFuzzy = "Fuzzy skin painting"
}

extension EngineClient {
    public func absoluteTransform(_ target: Selection) async throws -> Transform {
        try await call("object.transform_get", ["obj": .integer(target.obj), "inst": .integer(max(0, target.inst)),
                                                "vol": .integer(target.vol)])
    }

    /// `whole`: the other instances of the object follow by the same change, like a drag of the whole object.
    public func applyTransform(_ target: Selection, tool: TransformTool, values: SIMD3<Double>, whole: Bool = false) async throws -> Project {
        let field = switch tool { case .move: "offset"; case .rotate: "rotation"; case .scale: "scale" }
        return try await transformTarget(target, field: field, values: values, drop: tool != .move, whole: whole)
    }

    public func mirror(_ target: Selection, axis: TransformAxis, whole: Bool = false) async throws -> Project {
        let t = try await absoluteTransform(target)
        guard t.mirror.count == 3 else { throw EngineError.invalidResponse }
        var values = SIMD3(t.mirror[0], t.mirror[1], t.mirror[2])
        values[axis.rawValue] *= -1
        return try await transformTarget(target, field: "mirror", values: values, drop: true, whole: whole)
    }

    private func transformTarget(_ target: Selection, field: String, values: SIMD3<Double>, drop: Bool, whole: Bool) async throws -> Project {
        try await call("object.transform", [
            "obj": .integer(target.obj), "inst": .integer(max(0, target.inst)), "vol": .integer(target.vol),
            field: .array([values.x, values.y, values.z].map(JSONValue.number)), "drop": .bool(drop), "all_instances": .bool(whole)
        ])
    }

    /// Writes a finished drag into the project. The 3D view only shows it until then. nil: nothing was moved.
    public func commitDrag(_ json: String) async throws -> Project? {
        switch try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) {
        case .array(let delta) where delta.count == 3:
            let zero = delta.allSatisfy { if case .integer(let v) = $0 { v == 0 } else if case .number(let v) = $0 { abs(v) < 1e-6 } else { false } }
            return zero ? nil : try await call("selection.translate", ["delta": .array(delta)])
        case .object(let drag):
            if let plate = drag["wipe_tower"], let delta = drag["delta"] {
                let _: JSONValue = try await call("wipe_tower.move", ["plate": plate, "delta": delta])
                return try await project()
            }
            guard let matrix = drag["matrix"] else { return nil }
            return try await call("selection.transform_world", ["matrix": matrix, "name": drag["name"] ?? .string("Gizmo-Move")])
        default: return nil
        }
    }

    public func setGizmo(_ gizmo: EditingGizmo) async throws {
        let _: JSONValue = try await call("gizmo.set", ["name": .string(gizmo.rawValue)])
    }

    public func layOnFace(_ face: ViewportPick.Face) async throws -> Project {
        guard face.obj >= 0, face.inst >= 0, face.normal.count == 3, face.normal.allSatisfy(\.isFinite),
              face.normal.contains(where: { $0 != 0 }) else { throw EngineError.invalidResponse }
        return try await call("object.lay_on_face", ["obj": .integer(face.obj), "inst": .integer(face.inst),
                                                   "normal": .array(face.normal.map(JSONValue.number))])
    }

    /// An empty project without Orca's "save first?" question. The caller has asked the user already.
    public func discardProject() async throws -> Project { try await call("project.new", ["skip_confirm": .bool(true)]) }

    public func cutPlane() async throws -> CutPlane { try await call("gizmo.cut_info") }

    public func cut(height: Double, upper: Bool, lower: Bool, asParts: Bool) async throws -> Project {
        guard height.isFinite, upper || lower else { throw EngineError.invalidArgument }
        let plane: CutPlane = try await call("gizmo.cut_set", ["z": .number(height)])
        guard plane.valid else { throw EngineError.core(tr("Auf dieser Höhe ist kein Schnitt möglich.")) }
        return try await call("gizmo.cut_perform", [
            "keep_upper": .bool(upper), "keep_lower": .bool(lower), "keep_as_parts": .bool(asParts && upper && lower)
        ])
    }

    public func split(_ target: Selection, asParts: Bool) async throws -> Project {
        try await call("object.split", ["obj": .integer(target.obj), "vol": .integer(max(0, target.vol)),
                                        "to_parts": .bool(asParts)])
    }

    public func addShape(_ shape: PrimitiveShape) async throws -> Project {
        try await call("object.add_shape", ["shape": .string(shape.rawValue)])
    }

    /// Adds a shape to an object. Orca puts it next to the object and selects it.
    public func addShape(_ shape: PrimitiveShape, as kind: PartKind, to target: Selection) async throws -> Project {
        _ = try await select([Selection(object: target.obj, instance: target.inst)])
        return try await call("menu.run", ["id": .string("add:\(kind.rawValue):\(shape.rawValue)")])
    }

    public func addPart(_ file: URL, as kind: PartKind, to target: Selection) async throws -> Project {
        guard ModelFormat(file: file) != nil else { throw EngineError.invalidFile }
        _ = try await select([Selection(object: target.obj, instance: target.inst)])
        return try await call("object.load_part", ["paths": .array([.string(file.path)]), "type": .string(kind.rawValue),
                                                  "names": .array([.string(file.lastPathComponent)])])
    }

    public func changeKind(of target: Selection, to kind: PartKind) async throws -> Project {
        let project = try await select([target])
        guard target.vol >= 0, project.objects.indices.contains(target.obj),
              project.objects[target.obj].volumes.indices.contains(target.vol) else { throw EngineError.invalidArgument }
        // The core answers a change to the same kind with nothing.
        guard project.objects[target.obj].volumes[target.vol].kind != kind else { return project }
        return try await call("menu.run", ["id": .string("type:\(kind.number)")])
    }

    public func assignFilament(_ number: Int, to target: Selection) async throws -> Project {
        guard number >= 0 else { throw EngineError.invalidArgument }
        return try await call("object.extruder", ["obj": .integer(target.obj), "vol": .integer(target.vol),
                                                 "extruder": .integer(number)])
    }

    public func addFilament() async throws -> Presets {
        struct Result: Decodable, Sendable { let presets: Presets }
        let result: Result = try await call("filaments.add")
        return result.presets
    }

    public func setFilamentColor(_ color: String, slot: Int) async throws -> Presets {
        guard slot >= 0, color.hasPrefix("#"), color.utf8.count == 7,
              UInt32(color.dropFirst(), radix: 16) != nil else { throw EngineError.invalidArgument }
        return try await call("presets.filament_color", ["color": .string(color), "slot": .integer(slot)])
    }

    public func setPreviewVisible(_ visible: Bool) async throws {
        let _: JSONValue = try await call("slice.preview_shown", ["shown": .bool(visible)])
    }
}
