#if os(iOS)
import EngineClient
import PrinterKit
import SwiftUI

/// A file about to leave the app under a name the user can change.
enum FileExport: Identifiable {
    case sliced, project
    var id: Self { self }
}

@MainActor
extension Workspace {
    /// The name the user chose for this document, otherwise the project's.
    var suggestedFileName: String {
        if let chosenFileName, chosenFileName.document == syncDocumentID { return chosenFileName.name }
        return FileNaming.clean(project?.project ?? "", fallback: tr("Druck"))
    }

    func rememberFileName(_ text: String) -> String {
        let name = FileNaming.clean(text, fallback: suggestedFileName)
        chosenFileName = (syncDocumentID, name)
        return name
    }

    func startSending(checked: Bool = false) async {
        guard engine != nil, !slicing, !loading, !writingPrinterSettings, !editor.busy, hasToolpaths else { return }
        guard let printer = printerSync.selected else {
            area = .printer
            problem = tr("Füge zuerst deinen Drucker hinzu. Danach kannst du das Ergebnis direkt senden.")
            return
        }
        if !matchesProfile(printer) {
            if let own = printer.model {
                problem = tr("Die Platte ist für „\(profileModel ?? "–")“ geslict, „\(printer.name)“ ist aber ein „\(own)“. Stelle in den Einstellungen deinen Drucker ein und slice neu.")
            } else {
                area = .printer
                problem = tr("Wähle zuerst das Druckermodell von „\(printer.name)“ und slice dann neu.")
            }
            return
        }
        if !checked, !printerAlreadyReviewed, await needsPrinterReview(.send) { return }
        await dialogs.untilNoSheet()
        guard hasToolpaths, let current = printerSync.selected, current.id == printer.id, matchesProfile(current) else { return }
        showSend = true
    }

    private func matchesProfile(_ printer: SyncPrinter) -> Bool {
        PrinterSync.canSend(projectModel: profileModel, printerModel: printer.model, isBambu: printer.host == nil)
    }

    /// The same differences were accepted right before slicing, so asking again would only be in the way.
    private var printerAlreadyReviewed: Bool {
        guard let review = acceptedReview, review.documentID == syncDocumentID,
              review.project.project.currentPlate == project?.currentPlate else { return false }
        return review.sameSetup(as: printerSync.selected)
    }

    /// Returns the name under which the file is on the printer.
    func sendSliced(name: String, start: Bool = false, progress: @escaping @MainActor (Double) -> Void) async throws -> String {
        let direct = printsDirectly
        guard let engine, hasToolpaths, let printer = printerSync.selected, matchesProfile(printer) else {
            throw PrinterConnectionError.invalidFile
        }
        let document = syncDocumentID
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(name + (direct ? ".gcode" : ".gcode.3mf"))
        let plate = project?.currentPlate ?? 0
        try await engine.export(direct ? .gcode(plate: plate) : .sliced3MF(plate: plate), to: file)
        try Task.checkCancellation()
        guard document == syncDocumentID, plate == project?.currentPlate, hasToolpaths,
              let current = printerSync.selected, current.id == printer.id, current.host == printer.host,
              matchesProfile(current) else { throw SyncApplyError.projectChanged }
        return try await printerSync.send(file, start: start, progress: progress)
    }
}

@MainActor
struct PrinterSendSheet: View {
    private enum Phase: Equatable { case ready, sending(Double), done(String), starting, started(creality: Bool), unconfirmed, failed(String) }

    let model: Workspace
    @State private var name: String
    @State private var phase = Phase.ready
    @State private var task: Task<Void, Never>?
    @State private var handyMissing = false
    @State private var confirming = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var colors: Palette { Palette(scheme: scheme) }

    init(model: Workspace) {
        self.model = model
        _name = State(initialValue: model.suggestedFileName)
    }

    private var sending: Bool {
        switch phase {
        case .sending, .starting: true
        default: false
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch phase {
                    case .ready, .failed: form
                    case .sending(let fraction): progress(fraction)
                    case .done(let file): if model.printsDirectly { uploaded(file) } else { finished(file) }
                    case .starting: ProgressView(tr("Druck wird gestartet …"))
                    case .unconfirmed:
                        Label(tr("Druckstart unbestätigt"), systemImage: "exclamationmark.triangle")
                            .font(.title3.weight(.semibold))
                        Text(tr("Prüfe am Drucker, ob der Druck gestartet ist."))
                    case .started(let creality):
                        Label(creality ? tr("Startbefehl gesendet") : tr("Druck gestartet"),
                              systemImage: creality ? "paperplane.fill" : "checkmark.circle.fill")
                            .font(.title3.weight(.semibold)).foregroundStyle(colors.accent)
                        Text(creality ? tr("Prüfe am Drucker, ob der Druck gestartet ist.") :
                             tr("Fortschritt, Pause und Abbruch findest du im Tab Drucker."))
                    }
                }
                .padding(16).frame(maxWidth: 620).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(colors.background)
            .safeAreaInset(edge: .bottom) { bottomBar }
            .navigationTitle(model.printsDirectly ? (model.canStartPrint ? tr("Drucken") : tr("Hochladen")) : tr("An Drucker senden")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !sending { CloseButton { dismiss() } }
                }
            }
        }
        .tint(colors.accent)
        .interactiveDismissDisabled(sending)
        .alert(tr("Druck jetzt starten?"), isPresented: $confirming) {
            Button(tr("Abbrechen"), role: .cancel) {}
            Button(tr("Druck starten")) { if case .done = phase { start() } else { send(thenPrint: true) } }
        } message: {
            Text(tr("„\(model.printerSync.selected?.name ?? "")“ heizt auf und druckt los. Ist die Druckplatte leer und das richtige Filament eingelegt?"))
        }
        .onDisappear { task?.cancel() }
    }

    @ViewBuilder private var form: some View {
        if case .failed(let text) = phase {
            Label(text, systemImage: "exclamationmark.circle").font(.subheadline)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 14))
        }
        VStack(alignment: .leading, spacing: 6) {
            Text(tr("Dateiname")).font(.subheadline.weight(.medium))
            HStack(spacing: 6) {
                TextField("Name", text: $name).submitLabel(.done).autocorrectionDisabled()
                if !name.isEmpty {
                    Button { name = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(colors.secondary).frame(width: 32, height: 44)
                    }.accessibilityLabel(tr("Namen löschen"))
                }
                Text(model.printsDirectly ? ".gcode" : ".gcode.3mf").font(.subheadline).foregroundStyle(colors.secondary)
            }
            .padding(.horizontal, 14).frame(minHeight: 50)
            .background(colors.surface, in: RoundedRectangle(cornerRadius: 14))
            Text(model.printsDirectly ? tr("Unter diesem Namen liegt die Datei auf dem Drucker. Eine Datei mit demselben Namen wird ersetzt.")
                 : tr("Unter diesem Namen findest du den Druck in Bambu Handy.")).font(.footnote).foregroundStyle(colors.secondary)
        }
        HStack(spacing: 12) {
            Image(systemName: "printer").foregroundStyle(colors.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.printerSync.selected?.name ?? tr("Drucker")).font(.headline)
                Text(printerState).font(.subheadline).foregroundStyle(colors.secondary)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.surface, in: RoundedRectangle(cornerRadius: 14))
        if statusUnknown {
            Label(tr("Der Drucker meldet nicht, ob er gerade druckt. Sieh vor dem Start nach, ob er frei ist."),
                  systemImage: "exclamationmark.triangle")
                .font(.subheadline)
        } else if model.printsDirectly && !model.canStartPrint {
            Label(tr("Die Datei wird nur hochgeladen. Den Druck startest du direkt am Drucker."),
                  systemImage: "info.circle").font(.subheadline)
        } else if printerBusy {
            Label(tr("Der Drucker arbeitet gerade. Warte am besten, bis er fertig ist. Du kannst die Datei auch jetzt schon hochladen."),
                  systemImage: "exclamationmark.triangle").font(.subheadline)
        }
    }

    private var printerState: String {
        switch model.printerSync.link {
        case .online: model.printerSync.reading?.status ?? tr("Verbunden")
        case .connecting: tr("Verbindet …")
        case .offline: tr("Nicht verbunden. Beim Senden wird es erneut versucht.")
        }
    }

    private var statusUnknown: Bool {
        model.canStartPrint && model.printerSync.selected?.host?.reportsStatus == false
    }

    private var printerBusy: Bool {
        guard model.printerSync.link == .online else { return false }
        switch model.printerSync.live?.status {
        case .preparing, .slicing, .running, .paused: return true
        default: return false
        }
    }

    private func progress(_ fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(fraction >= 1 ? tr("Der Drucker bestätigt den Empfang …") : fraction > 0 ? tr("Wird übertragen …") : tr("Wird vorbereitet …"))
                .font(.title3.weight(.semibold))
            if fraction > 0, fraction < 1 {
                ProgressView(value: fraction)
                Text("\(Int(fraction * 100)) %").monospacedDigit().font(.subheadline).foregroundStyle(colors.secondary)
            } else { ProgressView() }
            Text(tr("Lass die App so lange geöffnet. Die Bestätigung kann eine Minute dauern."))
                .font(.footnote).foregroundStyle(colors.secondary)
        }
    }

    @ViewBuilder private func finished(_ file: String) -> some View {
        Label(tr("Auf dem Drucker angekommen"), systemImage: "checkmark.circle.fill")
            .font(.title3.weight(.semibold)).foregroundStyle(colors.accent)
        VStack(alignment: .leading, spacing: 10) {
            Text(tr("So startest du den Druck")).font(.headline)
            Text(tr("1. Bambu Handy öffnen und deinen Drucker wählen"))
            Text(tr("2. „Files“ antippen, dann den USB-Stick"))
            Text(tr("3. „\(file)“ auswählen, Filamente prüfen und starten"))
        }
        .font(.subheadline)
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.surface, in: RoundedRectangle(cornerRadius: 14))
        if handyMissing {
            Text(tr("\(MakerApp.bambu.name) ließ sich von hier nicht öffnen. Öffne die App bitte vom Home-Bildschirm."))
                .font(.footnote).foregroundStyle(colors.secondary)
        }
    }

    @ViewBuilder private func uploaded(_ file: String) -> some View {
        Label(tr("Auf dem Drucker angekommen"), systemImage: "checkmark.circle.fill")
            .font(.title3.weight(.semibold)).foregroundStyle(colors.accent)
        Text(file).font(.subheadline).foregroundStyle(colors.secondary)
        if !model.canStartPrint || model.startsWithUpload {
            Text(tr("Starte den Druck direkt am Drucker.")).font(.subheadline)
        } else if printerBusy {
            Text(tr("Der Drucker arbeitet noch. Starte die Datei, sobald er fertig ist.")).font(.subheadline)
        }
    }

    @ViewBuilder private var directBar: some View {
        switch phase {
        case .ready, .failed:
            if model.canStartPrint {
                VStack(spacing: 6) {
                    // UltiMaker has no storage for files, it prints what it receives.
                    let stores = model.printerSync.selected?.host != .ultiMaker
                    if !printerBusy || !stores {
                        mainButton(tr("Drucken"), "printer.fill") { confirming = true }.disabled(printerBusy).opacity(printerBusy ? 0.5 : 1)
                    }
                    if stores {
                        Button(tr("Nur hochladen")) { send(thenPrint: false) }.font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
            } else {
                mainButton(tr("Hochladen"), "arrow.up.doc.fill") { send(thenPrint: false) }
            }
        case .done:
            if model.canStartPrint && !model.startsWithUpload {
                mainButton(tr("Drucken"), "printer.fill") { confirming = true }.disabled(printerBusy).opacity(printerBusy ? 0.5 : 1)
            } else {
                mainButton(tr("Fertig"), "checkmark") { dismiss() }
            }
        case .started, .unconfirmed: mainButton(tr("Zum Drucker"), "printer") { model.area = .printer; dismiss() }
        case .sending:
            Button(tr("Abbrechen"), role: .cancel) { task?.cancel() }.font(.headline).frame(maxWidth: .infinity, minHeight: 50)
        case .starting: EmptyView()
        }
    }

    private var bottomBar: some View {
        Group {
            if model.printsDirectly { directBar } else {
            switch phase {
            case .ready: mainButton(tr("Jetzt senden"), "paperplane.fill") { send(thenPrint: false) }
            case .failed: mainButton(tr("Erneut senden"), "arrow.clockwise") { send(thenPrint: false) }
            case .sending:
                Button(tr("Abbrechen"), role: .cancel) { task?.cancel() }
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
            case .done: mainButton(tr("\(MakerApp.bambu.name) öffnen"), "arrow.up.forward.app", action: openHandy)
            case .starting, .started, .unconfirmed: EmptyView()
            }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12).frame(maxWidth: 620).frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func mainButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.title3.weight(.bold)).frame(maxWidth: .infinity, minHeight: 58)
                .foregroundStyle(colors.onAccent).background(colors.accent, in: RoundedRectangle(cornerRadius: 16))
        }.buttonStyle(.plain)
    }

    private func start() {
        guard !sending, !printerBusy else { return }
        phase = .starting
        task = Task { await startNow() }
    }

    private func startNow() async {
        phase = .starting
        do {
            let creality = model.printerSync.selected?.host == .creality
            try await model.printerSync.startPrint()
            phase = .started(creality: creality)
        } catch PrinterConnectionError.printStartUnconfirmed {
            phase = .unconfirmed
        } catch { phase = .failed(error.localizedDescription) }
    }

    /// `thenPrint` only after the user confirmed the start.
    private func send(thenPrint: Bool) {
        guard !sending else { return }
        name = model.rememberFileName(name)
        phase = .sending(0)
        task = Task {
            do {
                let together = thenPrint && model.startsWithUpload
                let file = try await model.sendSliced(name: name, start: together) { fraction in
                    // Reports can arrive out of order.
                    if case .sending(let shown) = phase, fraction > shown { phase = .sending(fraction) }
                }
                if together { phase = .started(creality: false); return }
                try Task.checkCancellation()
                phase = .done(file)
                // The connection checks the printer again after the upload, right before starting.
                if thenPrint { await startNow() }
            } catch PrinterConnectionError.printStartUnconfirmed {
                phase = .unconfirmed
            } catch {
                phase = Task.isCancelled ? .ready : .failed(error.localizedDescription)
            }
        }
    }

    private func openHandy() {
        Task {
            handyMissing = !(await MakerApp.bambu.open())
        }
    }
}
#endif
