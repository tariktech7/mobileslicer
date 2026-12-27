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

    /// PrusaLink takes a key alone or a user name with a password.
    public var user: Need {
        switch self {
        case .prusaLink: .optional
        case .ultiMaker: .required
        default: .none
        }
    }

    /// The printer tells what it is doing. Otherwise the app only knows whether it answers.
    public var reportsStatus: Bool {
        switch self {
        case .moonraker, .octoPrint, .prusaLink, .duet: true
        default: false
        }
    }

    /// The card in the printer's slot (FlashAir) and Elegoo's Centauri Carbon 2 only take the file.
    public func canStart(model: String?) -> Bool {
        switch self {
        case .flashAir: false
        case .elegooLink: model?.contains("Centauri Carbon 2") != true
        default: true
        }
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
