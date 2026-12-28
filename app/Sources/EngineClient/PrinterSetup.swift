import Foundation

/// Installs printer profiles through the core's setup guide (Guide.cpp).
/// Without this step Orca works with a generic default printer that cannot slice for a Bambu machine.
public struct PrinterModelInfo: Decodable, Equatable, Identifiable, Sendable {
    public let model, vendor, nozzleDiameter, nozzleSelected: String
    public var id: String { model }
    /// "BBL" is the only folder that is not named like the maker.
    public var maker: String { vendor == "BBL" ? "Bambu Lab" : vendor }
    public var installed: Bool { !nozzleSelected.isEmpty }
    public var nozzles: [Double] { nozzleDiameter.split(separator: ";").compactMap { Double($0) } }

    /// Raw value of the connection OrcaSlicer's profiles name for each model, nil where they name none.
    /// The table comes from resources/profiles of the OrcaSlicer version in this app.
    public var host: String? { Self.hosts[model] }
    private static let hosts: [String: String] = {
        guard let url = Bundle.module.url(forResource: "PrinterHosts", withExtension: "json"), let data = try? Data(contentsOf: url),
              let table = try? JSONDecoder().decode([String: [String]].self, from: data) else { return [:] }
        return Dictionary(table.flatMap { kind, models in models.map { ($0, kind) } }) { first, _ in first }
    }()
}

public enum BambuModel {
    /// The first three characters of a Bambu serial number name the machine.
    static let serialPrefixes = [
        "094": "Bambu Lab H2D", "093": "Bambu Lab H2S", "00M": "Bambu Lab X1 Carbon", "03W": "Bambu Lab X1E",
        "01P": "Bambu Lab P1S", "01S": "Bambu Lab P1P", "22E": "Bambu Lab P2S",
        "039": "Bambu Lab A1", "030": "Bambu Lab A1 mini"
    ]

    /// The list carries no diameter, only the name does. Bambu writes "<model> 0.4 nozzle", others "(0.4 nozzle)", "0.4mm nozzle"
    /// or "HF0.4 nozzle". Of several matches the shortest is the plain one, without "copy mode" and the like.
    public static func profile(for model: String, nozzle: Double, among names: [String]) -> String? {
        let size = String(nozzle)
        let sorted = names.sorted { ($0.count, $0) < ($1.count, $1) }
        return sorted.first { $0 == "\(model) \(size) nozzle" }
            ?? sorted.first { name in
                let rest = name.hasPrefix(model) ? String(name.dropFirst(model.count)) : name
                return rest.split { !($0.isNumber || $0 == ".") }.contains { Double($0) == nozzle }
            } ?? sorted.first
    }

    /// nil for unknown prefixes. The user then picks the model.
    public static func name(serial: String) -> String? { serialPrefixes[String(serial.prefix(3)).uppercased()] }
}

public enum PrinterSetupError: LocalizedError, Sendable {
    case unknownModel(String), failed(String)

    public var errorDescription: String? {
        switch self {
        case .unknownModel(let model): tr("Für \(model) gibt es kein Druckerprofil.")
        case .failed(let model): "\(model) konnte nicht eingerichtet werden."
        }
    }
}

extension EngineClient {
    private struct GuideReply: Decodable, Sendable {
        let scripts: [String]
        let close: String?
    }

    private struct GuideProfile: Decodable, Sendable {
        struct Filament: Decodable, Sendable {
            let models: String
            let selected: Int
        }
        struct Response: Decodable, Sendable {
            let model: [PrinterModelInfo]
            let filament: [String: Filament]
        }
        let response: Response
    }

    /// Sorted by maker, Bambu Lab first. nil: every maker Orca has profiles for.
    public func printerModels(vendor: String? = nil) async throws -> [PrinterModelInfo] {
        try await guideProfile().model.filter { vendor == nil || $0.vendor == vendor }.sorted {
            if $0.maker != $1.maker {
                if $0.vendor == "BBL" || $1.vendor == "BBL" { return $0.vendor == "BBL" }
                return $0.maker.localizedStandardCompare($1.maker) == .orderedAscending
            }
            return $0.model.localizedStandardCompare($1.model) == .orderedAscending
        }
    }

    /// False for Orca's placeholder printer and for a project whose printer was never set up here: both lack the machine's
    /// start G-code and make slicing fail with a cryptic error.
    public func printerIsSetUp() async throws -> Bool {
        try await activePrinterModel() != nil
    }

    public func activePrinterModel() async throws -> String? {
        guard let model = try await presets().printer.printerModel, !model.isEmpty else { return nil }
        let entry = try await guideProfile().model.first { $0.model == model }
        return entry?.installed == false ? nil : model
    }

    /// Installs the model if needed and selects its profile. Printers that are already installed stay installed.
    /// The nozzle size comes from the printer, 0.4 mm if it is not known.
    public func setUpPrinter(model: String, nozzle: Double? = nil) async throws -> Presets {
        let profile = try await guideProfile()
        guard let info = profile.model.first(where: { $0.model == model }) else { throw PrinterSetupError.unknownModel(model) }
        if !info.installed {
            // Both messages replace the whole selection, so the current one is sent along.
            let models = profile.model.filter { $0.installed || $0.model == model }.map(\.model)
            let filaments = profile.filament.filter { $0.value.selected == 1 || $0.value.models.contains("[\(model)++") }.map(\.key)
            try await guide(["command": .string("save_userguide_models"),
                             "data": .array(models.map { .object(["model": .string($0)]) })])
            try await guide(["command": .string("save_userguide_filaments"),
                             "data": .object(["filament": .array(filaments.sorted().map { .string($0) })])])
            guard try await guide(["command": .string("user_guide_finish")]).close == "ok" else {
                throw PrinterSetupError.failed(model)
            }
        }
        let size = nozzle.flatMap { value in info.nozzles.first { abs($0 - value) < 0.01 } }
            ?? (info.nozzles.contains(0.4) ? 0.4 : info.nozzles.first ?? 0.4)
        let candidates = try await listPresets(.printer, all: true).filter { $0.printerModel == model && $0.system }
        guard let name = BambuModel.profile(for: model, nozzle: size, among: candidates.map(\.name)) else {
            throw PrinterSetupError.failed(model)
        }
        let presets = try await presets()
        return presets.printer.name == name ? presets : try await selectPreset(.printer, name: name)
    }

    /// Colours of the 3D view. The core keeps its own copy of the appearance.
    public func setDarkMode(_ dark: Bool) async throws {
        let _: JSONValue = try await call("app.appearance", ["dark": .bool(dark)])
    }

    private func guideProfile() async throws -> GuideProfile.Response {
        let _: JSONValue = try await call("guide.open", ["page": .string("models_only")])
        let reply = try await guide(["command": .string("request_userguide_profile")])
        // The core answers for a web page: HandleStudio({...})
        guard let script = reply.scripts.first, let start = script.firstIndex(of: "{"), let end = script.lastIndex(of: "}") else {
            throw EngineError.invalidResponse
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let profile = try? decoder.decode(GuideProfile.self, from: Data(script[start...end].utf8)) else {
            throw EngineError.invalidResponse
        }
        return profile.response
    }

    @discardableResult
    private func guide(_ message: [String: JSONValue]) async throws -> GuideReply {
        let text = String(decoding: try JSONEncoder().encode(message), as: UTF8.self)
        return try await call("guide.message", ["message": .string(text)])
    }
}
