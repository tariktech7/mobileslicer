#if os(iOS)
import SwiftUI
import EngineClient

struct DialogButton: Identifiable, Sendable {
    let id: Int
    let label: String
}

/// Antwortbare Rückfrage aus dem Orca-Kern (`orca_host.ask`).
struct PendingEngineDialog: Identifiable, Sendable {
    let id = UUID()
    let title: String
    let message: String
    let buttons: [DialogButton]
    let checkboxTitle: String?
    let defaultCheckbox: Bool
    let buildReply: @Sendable (Int, Bool) -> [String: JSONValue]
    let respond: @Sendable ([String: JSONValue]) -> Void
}

/// Thread-sichere Vermittlung zwischen Worker-Thread (`ask`) und SwiftUI-Dialog.
/// Blockiert ausschließlich den aufrufenden Worker-Thread (nie MainActor / Zeichenthread).
@Observable @MainActor
final class EngineDialogCenter {
    var active: PendingEngineDialog?
    var checkboxValue = false
    var onNotice: ((String) -> Void)?

    func submit(buttonID: Int) {
        guard let current = active else { return }
        let reply = current.buildReply(buttonID, checkboxValue)
        active = nil
        checkboxValue = false
        current.respond(reply)
    }

    private nonisolated func notify(_ text: String) {
        DispatchQueue.main.async { [weak self] in
            self?.onNotice?(text)
        }
    }

    /// Beantwortet alle `Host::ask`-Arten aus `mobile/core/src` mit dem jeweils erwarteten JSON-Format.
    /// Arten ohne eigene Oberfläche werden sicher abgebrochen und verständlich gemeldet.
    nonisolated func askBlocking(_ question: EngineQuestion) -> [String: JSONValue] {
        let semaphore = DispatchSemaphore(value: 0)
        final class ReplyBox: @unchecked Sendable {
            var value: [String: JSONValue] = [:]
        }
        let box = ReplyBox()

        let dialog: PendingEngineDialog? = {
            switch question {
            case .message(let msg):
                let title = (msg.caption?.isEmpty == false) ? msg.caption! : "Hinweis"
                let buttons = msg.buttons.isEmpty
                    ? [DialogButton(id: 5100, label: "OK")]
                    : msg.buttons.map { DialogButton(id: $0.id, label: $0.label) }
                let hasDSA = (msg.dsa == true)
                let cbTitle: String? = hasDSA
                    ? ((msg.dsaLabel?.isEmpty == false) ? msg.dsaLabel : "Nicht erneut anzeigen")
                    : ((msg.checkbox?.isEmpty == false) ? msg.checkbox : nil)
                let hasCheckbox = (cbTitle != nil)
                return PendingEngineDialog(
                    title: title,
                    message: msg.message,
                    buttons: buttons,
                    checkboxTitle: cbTitle,
                    defaultCheckbox: msg.checkboxValue ?? false,
                    buildReply: { buttonID, checked in
                        var reply: [String: JSONValue] = ["id": .integer(buttonID)]
                        if hasDSA { reply["dsa"] = .bool(checked) }
                        else if hasCheckbox { reply["checkbox"] = .bool(checked) }
                        return reply
                    },
                    respond: { reply in
                        box.value = reply
                        semaphore.signal()
                    }
                )

            case .unsavedChanges(let fields):
                // Erwartetes Format laut Presets.cpp:279-302:
                // {"action": "save" | "transfer" | "discard" | "cancel", "name": "...", "selected": [...]}
                let presetName: String = {
                    if case .string(let s) = fields["preset"] { return s }
                    return ""
                }()
                let newPreset: String = {
                    if case .string(let s) = fields["new_preset"] { return s }
                    return ""
                }()
                let canSave: Bool = {
                    if case .bool(let b) = fields["can_save"] { return b }
                    return false
                }()
                let canTransfer: Bool = {
                    if case .bool(let b) = fields["can_transfer"] { return b }
                    return false
                }()
                let optionCount: Int = {
                    if case .array(let arr) = fields["options"] { return arr.count }
                    return 0
                }()
                // Button-IDs nur intern fuer dieses Dialog-Objekt
                let idCancel = 0, idDiscard = 1, idTransfer = 2, idSave = 3
                var buttons: [DialogButton] = [DialogButton(id: idCancel, label: "Abbrechen")]
                buttons.append(DialogButton(id: idDiscard, label: "Verwerfen"))
                if canTransfer {
                    buttons.append(DialogButton(id: idTransfer, label: "Übernehmen"))
                }
                if canSave {
                    buttons.append(DialogButton(id: idSave, label: "Speichern"))
                }
                let targetText = newPreset.isEmpty ? "dem Profilwechsel" : "dem Wechsel zu „\(newPreset)“"
                let countText = optionCount > 0 ? "\(optionCount) geänderte Einstellungen" : "Ungespeicherte Änderungen"
                let msg = "\(countText) in „\(presetName)“ vor \(targetText). Wie möchtest du fortfahren?"
                return PendingEngineDialog(
                    title: "Ungespeicherte Änderungen",
                    message: msg,
                    buttons: buttons,
                    checkboxTitle: nil,
                    defaultCheckbox: false,
                    buildReply: { buttonID, _ in
                        switch buttonID {
                        case idSave:
                            return ["action": .string("save"), "name": .string(presetName), "to_project": .bool(false)]
                        case idTransfer:
                            return ["action": .string("transfer")]
                        case idDiscard:
                            return ["action": .string("discard")]
                        default:
                            return ["action": .string("cancel")]
                        }
                    },
                    respond: { reply in
                        box.value = reply
                        semaphore.signal()
                    }
                )

            case .stepMesh:
                box.value = ["ok": .bool(false)]
                notify("STEP-Import ist in dieser Version nicht verfügbar und wurde abgebrochen.")
                return nil

            case .saveProject:
                box.value = [:]
                notify("Direktes Speichern per Rückfrage wird hier nicht unterstützt. Bitte über die Export-/Speichern-Funktion ausführen.")
                return nil

            case .other(let kind, _):
                switch kind {
                case "cloud_auth":
                    box.value = ["token": .string("")]
                    notify("Anmeldung am externen Druckerdienst ist in dieser App-Ansicht nicht verfügbar.")
                case "3dprinteros_upload":
                    box.value = ["ok": .bool(false)]
                    notify("3DPrinterOS-Upload ist in dieser Version nicht verfügbar.")
                case "plugin_picker":
                    box.value = ["ok": .bool(false), "index": .integer(-1)]
                    notify("Python-Plugins sind in dieser Version deaktiviert.")
                case "open_file":
                    box.value = ["path": .string("")]
                    notify("Dateiauswahl per Plugin-Rückfrage ist in dieser Version nicht verfügbar.")
                case "color_decompose":
                    box.value = ["ok": .bool(false)]
                    notify("Farbzerlegung hat in dieser Version noch keine eigene Ansicht und wurde abgebrochen.")
                case "mixed_filament":
                    box.value = ["ok": .bool(false)]
                    notify("Mischfilament-Editor hat in dieser Version noch keine eigene Ansicht und wurde abgebrochen.")
                case "texture_import":
                    box.value = ["ok": .bool(false), "action": .string("cancel")]
                    notify("Textur-Import hat in dieser Version noch keine eigene Ansicht und wurde abgebrochen.")
                default:
                    box.value = [:]
                    notify("Rückfrage „\(kind)“ wird noch nicht unterstützt und wurde sicher abgebrochen.")
                }
                return nil
            }
        }()

        guard let dialog else {
            return box.value
        }

        DispatchQueue.main.async { [weak self] in
            guard let self else {
                box.value = dialog.buildReply(0, false)
                semaphore.signal()
                return
            }
            self.checkboxValue = dialog.defaultCheckbox
            self.active = dialog
        }
        semaphore.wait()
        return box.value
    }
}

/// SwiftUI-Dialog für `PendingEngineDialog`.
struct EngineDialogOverlay: View {
    @Bindable var center: EngineDialogCenter

    var body: some View {
        if let dialog = center.active {
            ZStack {
                Color.black.opacity(0.35).ignoresSafeArea()
                VStack(alignment: .leading, spacing: 14) {
                    Text(dialog.title).font(.headline)
                    ScrollView {
                        Text(dialog.message)
                            .font(.body)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 220)
                    if let cbTitle = dialog.checkboxTitle {
                        Toggle(cbTitle, isOn: $center.checkboxValue)
                            .toggleStyle(.switch)
                    }
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        ForEach(dialog.buttons) { btn in
                            Button(btn.label) {
                                center.submit(buttonID: btn.id)
                            }
                            .buttonStyle(.borderedProminent)
                            .frame(minHeight: 44)
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 460)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(24)
            }
        }
    }
}
#endif
