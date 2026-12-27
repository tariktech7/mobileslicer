#if os(iOS)
import Foundation
import EngineClient
import PrinterKit

/// What the app needs to know about each kind of connection. The connections themselves come from PrinterKit.
enum PrinterHostConnector {
    static func address(_ text: String, kind: PrinterHostKind) throws -> URL {
        guard let url = kind.address(text) else { throw PrinterSyncIssue.webAddress }
        return url
    }

    static func connection(_ kind: PrinterHostKind, address: String, user: String, key: String, model: String?) throws -> any PrinterConnection {
        try PrinterHosts.connection(kind, address: address, user: user.trimmingCharacters(in: .whitespacesAndNewlines),
                                    key: key.trimmingCharacters(in: .whitespacesAndNewlines), model: model)
    }

    static func supportsCamera(_ kind: PrinterHostKind?) -> Bool {
        guard let kind else { return true }
        return kind == .moonraker || kind == .octoPrint
    }

    static func camera(_ kind: PrinterHostKind, address: String, user: String, key: String) async throws -> (PrinterCameraStream, PrinterCameraOrientation) {
        let url = try self.address(address, kind: kind)
        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .moonraker:
            let cam = try await HTTPPrinterConnection(kind: .moonraker, baseURL: url, apiKey: trimmedKey.isEmpty ? nil : trimmedKey).camera()
            return (cam.frames(), cam.orientation)
        case .octoPrint:
            let cam = try await HTTPPrinterConnection(kind: .octoPrint, baseURL: url, apiKey: trimmedKey.isEmpty ? nil : trimmedKey).camera()
            return (cam.frames(), cam.orientation)
        default:
            throw PrinterConnectionError.cameraMissing
        }
    }

    static func addressHint(for kind: PrinterHostKind) -> String {
        switch kind {
        case .moonraker: tr("Die Adresse ist dieselbe wie für Mainsail oder Fluidd im Browser. Der Drucker braucht Klipper mit Moonraker.")
        case .octoPrint: tr("Die Adresse ist dieselbe wie im Browser für OctoPrint.")
        case .prusaLink: tr("Die IP-Adresse findest du am Prusa-Display unter Einstellungen, Netzwerk.")
        case .duet: tr("Die Adresse ist dieselbe wie für Duet Web Control im Browser.")
        case .creality: tr("Die IP-Adresse findest du am Drucker unter Einstellungen, Netzwerk.")
        case .elegooLink: tr("Die IP-Adresse findest du am Elegoo-Display in den WLAN-Einstellungen.")
        case .flashforge: tr("Die IP-Adresse steht am Drucker in den Netzwerkeinstellungen.")
        case .repetier: tr("Die Adresse ist dieselbe wie für Repetier-Server im Browser.")
        case .mks: tr("Die IP-Adresse wird nach der WLAN-Verbindung am Druckerdisplay angezeigt.")
        case .esp3d: tr("Die IP-Adresse findest du in der seriellen Konsole oder im Router.")
        case .astroBox: tr("Die Adresse ist dieselbe wie für AstroBox im Heimnetz im Browser.")
        case .ultiMaker: tr("Die IP-Adresse findest du am UltiMaker unter Einstellungen, Netzwerk.")
        case .flashAir: tr("Gib die Adresse der FlashAir-Speicherkarte im Heimnetz ein.")
        }
    }

    static func userLabel(for kind: PrinterHostKind) -> String {
        if kind == .flashforge { return tr("Seriennummer (optional)") }
        return kind.user == .required ? tr("Benutzername") : tr("Benutzername (optional)")
    }

    static func userHint(for kind: PrinterHostKind) -> String {
        switch kind {
        case .prusaLink: tr("Nur nötig, wenn du bei PrusaLink Benutzername und Passwort statt eines API-Schlüssels nutzt.")
        case .ultiMaker: tr("Die Anmelde-ID wird beim ersten Verbinden vom UltiMaker angezeigt.")
        case .flashforge: tr("Neuere Flashforge-Drucker wie der Adventurer 5M brauchen Seriennummer und Prüfcode, ältere keins von beiden.")
        default: tr("Den Benutzernamen findest du in den Netzwerkeinstellungen des Druckers.")
        }
    }

    static func keyLabel(for kind: PrinterHostKind, model: String? = nil) -> String {
        if kind == .elegooLink, kind.key(model: model) == .required { return tr("Zugangscode") }
        return switch kind {
        case .flashforge:
            tr("Prüfcode (optional)")
        case .duet, .creality, .elegooLink:
            tr("Passwort (optional)")
        case .prusaLink:
            tr("API-Schlüssel oder Passwort")
        case .ultiMaker:
            tr("Schlüssel")
        case .moonraker:
            tr("API-Schlüssel (optional)")
        default:
            tr("API-Schlüssel")
        }
    }

    static func keyHint(for kind: PrinterHostKind) -> String {
        switch kind {
        case .octoPrint: tr("Den API-Schlüssel erstellst du in OctoPrint unter Einstellungen, Application Keys.")
        case .moonraker: tr("Meist nicht nötig. Falls Moonraker einen Schlüssel verlangt, findest du ihn in Mainsail oder Fluidd.")
        case .prusaLink: tr("Den API-Schlüssel findest du am Drucker unter Einstellungen, Netzwerk, PrusaLink.")
        case .duet: tr("Nur nötig, wenn du in Duet Web Control ein Passwort vergeben hast.")
        case .creality: tr("Falls gesetzt, findest du das Passwort in den Netzwerkeinstellungen am Drucker.")
        case .elegooLink: tr("Falls dein Drucker einen Zugangscode verlangt, steht er in den WLAN-Einstellungen.")
        case .flashforge: tr("Den Prüfcode findest du im LAN-Modus am Druckerdisplay.")
        case .repetier: tr("Den API-Schlüssel findest du in Repetier-Server unter Benutzereinstellungen.")
        case .astroBox: tr("Den API-Schlüssel findest du in AstroBox unter Einstellungen.")
        case .ultiMaker: tr("Der Schlüssel erscheint nach dem Koppeln in der Druckeranzeige.")
        default: ""
        }
    }
}
#endif
