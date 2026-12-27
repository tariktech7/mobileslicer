import Foundation

/// The ways OrcaSlicer reaches a printer in the home network. The raw values are saved on the phone, never rename them.
/// Services that need an account on a server (PrusaConnect, SimplyPrint, 3DPrinterOS, Obico) are left out on purpose.
public enum PrinterHostKind: String, CaseIterable, Codable, Sendable {
    case moonraker, octoPrint, prusaLink, duet, creality, elegooLink, flashforge, repetier, mks, esp3d, astroBox, ultiMaker, flashAir

    public enum Need: Equatable, Sendable { case none, optional, required }

    public var title: String {
        switch self {
        case .moonraker: "Klipper"
        case .octoPrint: "OctoPrint"
        case .prusaLink: "PrusaLink"
        case .duet: "Duet"
        case .creality: "Creality"
        case .elegooLink: "Elegoo"
        case .flashforge: "Flashforge"
        case .repetier: "Repetier-Server"
        case .mks: "MKS WiFi"
        case .esp3d: "ESP3D"
        case .astroBox: "AstroBox"
        case .ultiMaker: "UltiMaker"
        case .flashAir: "FlashAir"
        }
    }

    /// API key, password or check code
    public var key: Need {
        switch self {
        case .octoPrint, .repetier, .astroBox, .prusaLink, .ultiMaker: .required
        case .moonraker, .duet, .creality, .elegooLink, .flashforge: .optional
        case .mks, .esp3d, .flashAir: .none
        }
    }

    public func key(model: String?) -> Need {
        self == .elegooLink && Self.isCentauri2(model) ? .required : key
    }

    /// Flashforge's local HTTP API takes a serial number here and a check code as key.
    public var user: Need {
        switch self {
        case .prusaLink, .flashforge: .optional
        case .ultiMaker: .required
        default: .none
        }
    }

    /// The printer tells what it is doing. Otherwise the app only knows whether it answers.
    public var reportsStatus: Bool {
        switch self {
        case .moonraker, .octoPrint, .prusaLink, .duet, .repetier: true
        default: false
        }
    }

    /// The card in the printer's slot (FlashAir) and Elegoo's Centauri Carbon 2 only take the file.
    public func canStart(model: String?) -> Bool {
        switch self {
        case .flashAir: false
        case .elegooLink: !Self.isCentauri2(model)
        default: true
        }
    }

    static func isCentauri2(_ model: String?) -> Bool {
        let name = model?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return name.contains("centauri carbon 2") || (name.hasPrefix("elegoo centauri") && name.hasSuffix("2"))
    }

    /// For these hosts the UI requests upload and start in one explicit operation.
    /// Serial Flashforge also allows a separate start. UltiMaker cannot store without starting.
    public var startsWithUpload: Bool {
        switch self {
        case .astroBox, .repetier, .flashforge, .ultiMaker: true
        default: false
        }
    }

    public func address(_ text: String) -> URL? {
        let parser: HTTPPrinterKind = self == .moonraker ? .moonraker : .octoPrint
        guard let url = parser.address(text), (1...65535).contains(url.port ?? 80) else { return nil }
        if self == .repetier, !text.contains("://"), url.port == nil {
            var parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
            parts?.port = 3344
            return parts?.url
        }
        return url
    }

    /// The connection a printer profile of OrcaSlicer names. "octoprint" is Orca's default there, so the firmware decides.
    public init?(orca hostType: String, flavor: String?) {
        switch hostType.lowercased() {
        case "octoprint": self = flavor?.lowercased() == "klipper" ? .moonraker : .octoPrint
        case "moonraker": self = .moonraker
        case "prusalink": self = .prusaLink
        case "duet": self = .duet
        case "crealityprint": self = .creality
        case "elegoolink": self = .elegooLink
        case "flashforge": self = .flashforge
        case "repetier": self = .repetier
        case "mks": self = .mks
        case "esp3d": self = .esp3d
        case "astrobox": self = .astroBox
        case "ultimaker": self = .ultiMaker
        case "flashair": self = .flashAir
        default: return nil
        }
    }
}

/// A spool a printer without Bambu's AMS reports. Unknown values are nil.
public struct PrinterSlot: Equatable, Identifiable, Sendable {
    public var unit: Int
    public var index: Int
    public var material: String?
    public var color: FilamentColor?
    public var loaded: Bool?
    public var active: Bool
    public var id: String { "\(unit)-\(index)" }

    public init(unit: Int = 0, index: Int, material: String? = nil, color: FilamentColor? = nil, loaded: Bool? = nil, active: Bool = false) {
        self.unit = unit
        self.index = index
        self.material = material
        self.color = color
        self.loaded = loaded
        self.active = active
    }
}
