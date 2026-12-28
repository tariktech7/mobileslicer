#if os(iOS)
import SwiftUI
import UIKit
import os
import EngineClient

struct DialogButton: Identifiable, Sendable {
    let id: Int
    let label: String
    var prominent = false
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
    /// The process profile the user has just tapped. Its question about unsaved edits then offers it unchanged first.
    nonisolated static let chosenProcess = OSAllocatedUnfairLock<String?>(initialState: nil)
    private nonisolated let pendingBackup = OSAllocatedUnfairLock<(url: URL, name: String)?>(initialState: nil)
    private(set) var active: PendingEngineDialog?
    /// The slicing thread can ask while a command is waiting for its own answer. Each one needs a reply or it hangs.
    private var waiting: [PendingEngineDialog] = []
    var checkboxValue = false
    var onNotice: ((String) -> Void)?
    /// Any view of the main window, to find out whether a sheet is open.
    @ObservationIgnored weak var anchor: UIView?

    func submit(buttonID: Int) {
        guard let current = active else { return }
        let reply = current.buildReply(buttonID, checkboxValue)
        active = nil
        if !waiting.isEmpty { show(waiting.removeFirst()) }
        current.respond(reply)
    }

    private func show(_ dialog: PendingEngineDialog) {
        checkboxValue = dialog.defaultCheckbox
        active = dialog
    }

    /// iOS drops a sheet that is requested while another one is open or closing. Waits until there is room for it.
    func untilNoSheet() async {
        repeat { try? await Task.sleep(for: .milliseconds(100)) }
        while !Task.isCancelled && anchor?.window?.rootViewController?.presentedViewController != nil
    }

    /// Creates the file for "save before continuing". The core writes the project into it and closes it.
    private nonisolated static func openProjectFile() -> (descriptor: Int32, url: URL, name: String)? {
        guard let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return nil }
        let format = DateFormatter()
        format.locale = AppLanguage.current.locale
        format.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let name = tr("Projekt \(format.string(from: Date())).3mf")
        let url = folder.appendingPathComponent(name)
        let descriptor = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        return descriptor >= 0 ? (descriptor, url, name) : nil
    }

    /// The core has finished writing. Only now it is known whether the project really is in Files.
    nonisolated func projectSaved(_ ok: Bool) {
        guard let backup = pendingBackup.withLock({ state -> (url: URL, name: String)? in
            defer { state = nil }
            return state
        }) else { return }
        if ok {
            notify(tr("Das bisherige Projekt liegt als „\(backup.name)“ in der App Dateien unter MobileSlicer."))
        } else {
            try? FileManager.default.removeItem(at: backup.url)
            notify(tr("Das Projekt konnte nicht gesichert werden. Der Vorgang wurde abgebrochen."))
        }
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
                let title = (msg.caption?.isEmpty == false) ? msg.caption! : tr("Hinweis")
                // The core lists the confirming answer first.
                let buttons = msg.buttons.isEmpty
                    ? [DialogButton(id: 5100, label: "OK", prominent: true)]
                    : msg.buttons.enumerated().map { DialogButton(id: $1.id, label: $1.label, prominent: $0 == 0) }
                let hasDSA = (msg.dsa == true)
                let cbTitle: String? = hasDSA
                    ? ((msg.dsaLabel?.isEmpty == false) ? msg.dsaLabel : tr("Nicht erneut anzeigen"))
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
                var buttons: [DialogButton] = []
                let unchanged = !newPreset.isEmpty && Self.chosenProcess.withLock { $0 } == newPreset
                if unchanged { buttons.append(DialogButton(id: idDiscard, label: tr("„\(newPreset)“ unverändert verwenden"), prominent: true)) }
                if canTransfer { buttons.append(DialogButton(id: idTransfer, label: tr("Änderungen mitnehmen"), prominent: !unchanged)) }
                // Orca's own profiles are read-only, so the changes go into a profile of their own.
                let ownName = presetName.hasSuffix(tr(" - Angepasst")) ? presetName : presetName + tr(" - Angepasst")
                if canSave { buttons.append(DialogButton(id: idSave, label: tr("Als eigenes Profil speichern"), prominent: !canTransfer && !unchanged)) }
                if !unchanged { buttons.append(DialogButton(id: idDiscard, label: tr("Änderungen verwerfen"))) }
                buttons.append(DialogButton(id: idCancel, label: tr("Abbrechen")))
                let count = optionCount == 1 ? tr("eine Einstellung") : optionCount > 0 ? tr("\(optionCount) Einstellungen") : tr("Einstellungen")
                let target = newPreset.isEmpty ? tr("das Profil wechselst") : tr("zu „\(newPreset)“ wechselst")
                let msg = tr("Du hast \(count) in „\(presetName)“ geändert. Was soll damit passieren, wenn du \(target)?")
                return PendingEngineDialog(
                    title: tr("Ungespeicherte Änderungen"),
                    message: msg,
                    buttons: buttons,
                    checkboxTitle: nil,
                    defaultCheckbox: false,
                    buildReply: { buttonID, _ in
                        switch buttonID {
                        case idSave:
                            return ["action": .string("save"), "name": .string(ownName), "to_project": .bool(false)]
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

            case .stepMesh(let linear, let angle, let split):
                // STEP holds exact curves, the slicer needs triangles. The core suggests what Orca uses on the desktop.
                let idCancel = 0, idFine = 1, idSimple = 2
                return PendingEngineDialog(
                    title: tr("STEP-Datei öffnen"),
                    message: tr("Wie genau sollen Rundungen werden? Fein ist wie in OrcaSlicer. Einfach öffnet große Dateien schneller."),
                    buttons: [DialogButton(id: idFine, label: tr("Fein"), prominent: true), DialogButton(id: idSimple, label: tr("Einfach")),
                              DialogButton(id: idCancel, label: tr("Abbrechen"))],
                    checkboxTitle: tr("Baugruppe in einzelne Objekte aufteilen"),
                    defaultCheckbox: split,
                    buildReply: { button, checked in
                        ["ok": .bool(button != idCancel), "split": .bool(checked),
                         "linear": .number(button == idSimple ? max(linear, 0.05) : linear),
                         "angle": .number(button == idSimple ? max(angle, 0.8) : angle)]
                    },
                    respond: { reply in
                        box.value = reply
                        semaphore.signal()
                    }
                )

            case .other("texture_import", let fields):
                // OBJ, GLB and FBX can bring colours. The core has already matched them with filaments.
                let idCancel = 0, idColors = 1, idPlain = 2
                let matched = fields["ok"] == .bool(true)
                return PendingEngineDialog(
                    title: tr("Modell mit Farben"),
                    message: matched ? tr("Sollen die Farben des Modells übernommen und auf Filamente verteilt werden?")
                        : tr("Die Farben dieses Modells lassen sich nicht auf Filamente verteilen."),
                    buttons: (matched ? [DialogButton(id: idColors, label: tr("Farben übernehmen"), prominent: true)] : [])
                        + [DialogButton(id: idPlain, label: tr("Ohne Farben öffnen"), prominent: !matched), DialogButton(id: idCancel, label: tr("Abbrechen"))],
                    checkboxTitle: nil,
                    defaultCheckbox: false,
                    buildReply: { button, _ in ["action": .string(button == idColors ? "ok" : button == idPlain ? "skip" : "cancel")] },
                    respond: { reply in
                        box.value = reply
                        semaphore.signal()
                    }
                )

            case .saveProject:
                if let file = Self.openProjectFile() {
                    pendingBackup.withLock { $0 = (file.url, file.name) }
                    box.value = ["fd": .integer(Int(file.descriptor))]
                } else {
                    box.value = [:]
                    notify(tr("Das Projekt konnte nicht gesichert werden. Der Vorgang wurde abgebrochen."))
                }
                return nil

            case .other(let kind, _):
                switch kind {
                case "cloud_auth":
                    box.value = ["token": .string("")]
                    notify(tr("Anmeldung am externen Druckerdienst ist in dieser App-Ansicht nicht verfügbar."))
                case "3dprinteros_upload":
                    box.value = ["ok": .bool(false)]
                    notify(tr("3DPrinterOS-Upload ist in dieser Version nicht verfügbar."))
                case "plugin_picker":
                    box.value = ["ok": .bool(false), "index": .integer(-1)]
                    notify(tr("Python-Plugins sind in dieser Version deaktiviert."))
                case "open_file":
                    box.value = ["path": .string("")]
                    notify(tr("Dateiauswahl per Plugin-Rückfrage ist in dieser Version nicht verfügbar."))
                case "color_decompose":
                    box.value = ["ok": .bool(false)]
                    notify(tr("Farbzerlegung hat in dieser Version noch keine eigene Ansicht und wurde abgebrochen."))
                case "mixed_filament":
                    box.value = ["ok": .bool(false)]
                    notify(tr("Mischfilament-Editor hat in dieser Version noch keine eigene Ansicht und wurde abgebrochen."))
                default:
                    box.value = [:]
                    notify(tr("Rückfrage „\(kind)“ wird noch nicht unterstützt und wurde sicher abgebrochen."))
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
            if self.active == nil { self.show(dialog) } else { self.waiting.append(dialog) }
        }
        semaphore.wait()
        return box.value
    }
}

/// Shows the core's questions and the app's notices in a window of their own, above every sheet, picker and menu.
/// Inside the main window an open sheet would cover them, and the sheet stays locked until they are answered.
@MainActor
struct DialogWindowHost: UIViewRepresentable {
    let model: Workspace
    let visible: Bool
    let scheme: ColorScheme
    let tint: Color

    @MainActor
    final class Coordinator {
        var window: UIWindow?
        var wanted = false

        func update(anchor: UIView, model: Workspace, scheme: ColorScheme, tint: Color) {
            guard wanted, let scene = anchor.window?.windowScene else {
                window?.isHidden = true
                window = nil
                return
            }
            if window == nil {
                let host = UIHostingController(rootView: DialogLayer(model: model).tint(tint))
                host.view.backgroundColor = .clear
                let new = UIWindow(windowScene: scene)
                new.windowLevel = .alert
                new.rootViewController = host
                new.isHidden = false
                window = new
            }
            window?.overrideUserInterfaceStyle = scheme == .dark ? .dark : .light
        }
    }

    final class Anchor: UIView {
        var moved: (() -> Void)?
        override func didMoveToWindow() { super.didMoveToWindow(); moved?() }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Anchor {
        let view = Anchor()
        view.isUserInteractionEnabled = false
        model.dialogs.anchor = view
        return view
    }

    func updateUIView(_ view: Anchor, context: Context) {
        let coordinator = context.coordinator
        coordinator.wanted = visible
        let refresh = { [weak view] in
            guard let view else { return }
            coordinator.update(anchor: view, model: model, scheme: scheme, tint: tint)
        }
        view.moved = refresh
        refresh()
    }

    static func dismantleUIView(_ view: Anchor, coordinator: Coordinator) {
        coordinator.window?.isHidden = true
        coordinator.window = nil
    }
}

@MainActor
private struct DialogLayer: View {
    @Bindable var model: Workspace

    var body: some View {
        ZStack {
            Color.black.opacity(0.4).ignoresSafeArea()
            if let dialog = model.dialogs.active {
                card(dialog.title, dialog.message, dialog.buttons, checkbox: dialog.checkboxTitle) {
                    model.dialogs.submit(buttonID: $0)
                }.id(dialog.id)
            } else if let problem = model.problem {
                card(tr("Hinweis"), problem, [DialogButton(id: 0, label: "OK", prominent: true)], checkbox: nil) { _ in
                    model.problem = nil
                }
            }
        }
    }

    private func card(_ title: String, _ message: String, _ buttons: [DialogButton], checkbox: String?,
                      answer: @escaping (Int) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            ViewThatFits(in: .vertical) {
                Text(message).frame(maxWidth: .infinity, alignment: .leading)
                ScrollView { Text(message).frame(maxWidth: .infinity, alignment: .leading) }
            }
            if let checkbox { Toggle(checkbox, isOn: Bindable(model.dialogs).checkboxValue) }
            VStack(spacing: 8) {
                ForEach(buttons) { button in
                    if button.prominent {
                        Button { answer(button.id) } label: { label(button) }.prominentButton()
                    } else {
                        Button { answer(button.id) } label: { label(button) }.buttonStyle(.bordered)
                    }
                }
            }
        }
        .buttonBorderShape(.roundedRectangle(radius: 14))
        .padding(20).frame(maxWidth: 400)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20))
        .padding(24)
        .accessibilityElement(children: .contain).accessibilityAddTraits(.isModal)
    }

    private func label(_ button: DialogButton) -> some View {
        Text(button.label).multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 34)
    }
}
#endif
