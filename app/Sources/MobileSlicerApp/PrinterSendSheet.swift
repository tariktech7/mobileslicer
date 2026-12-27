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
        guard printerSync.selected != nil else {
            area = .printer
            problem = tr("Füge zuerst deinen Drucker hinzu. Danach kannst du das Ergebnis direkt senden.")
            return
        }
        if !checked, !printerAlreadyReviewed, await needsPrinterReview(.send) { return }
        await dialogs.untilNoSheet()
        guard hasToolpaths else { return }
        showSend = true
    }

    /// The same differences were accepted right before slicing, so asking again would only be in the way.
    private var printerAlreadyReviewed: Bool {
        guard let review = acceptedReview, review.documentID == syncDocumentID,
              review.project.project.currentPlate == project?.currentPlate else { return false }
        return review.sameSetup(as: printerSync.selected)
    }

    /// Returns the name under which the file is on the printer.
    func sendSliced(name: String, progress: @escaping @MainActor (Double) -> Void) async throws -> String {
        guard let engine, hasToolpaths else { throw PrinterConnectionError.invalidFile }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(name + ".gcode.3mf")
        try await engine.export(.sliced3MF(plate: project?.currentPlate ?? 0), to: file)
        try Task.checkCancellation()
        return try await printerSync.send(file, progress: progress)
    }
}

@MainActor
struct PrinterSendSheet: View {
    private enum Phase: Equatable { case ready, sending(Double), done(String), failed(String) }

    let model: Workspace
    @State private var name: String
    @State private var phase = Phase.ready
    @State private var task: Task<Void, Never>?
    @State private var handyMissing = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var colors: Palette { Palette(scheme: scheme) }

    init(model: Workspace) {
        self.model = model
        _name = State(initialValue: model.suggestedFileName)
    }

    private var sending: Bool { if case .sending = phase { true } else { false } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch phase {
                    case .ready, .failed: form
                    case .sending(let fraction): progress(fraction)
                    case .done(let file): finished(file)
                    }
                }
                .padding(16).frame(maxWidth: 620).frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(colors.background)
            .safeAreaInset(edge: .bottom) { bottomBar }
            .navigationTitle(tr("An Drucker senden")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !sending { CloseButton { dismiss() } }
                }
            }
        }
        .tint(colors.accent)
        .interactiveDismissDisabled(sending)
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
                Text(".gcode.3mf").font(.subheadline).foregroundStyle(colors.secondary)
            }
            .padding(.horizontal, 14).frame(minHeight: 50)
            .background(colors.surface, in: RoundedRectangle(cornerRadius: 14))
            Text(tr("Unter diesem Namen findest du den Druck in Bambu Handy.")).font(.footnote).foregroundStyle(colors.secondary)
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
        if printerBusy {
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

    private var printerBusy: Bool {
        guard model.printerSync.link == .online, let status = model.printerSync.reading?.status else { return false }
        return [tr("Bereitet vor"), tr("Slicet"), tr("Druckt"), tr("Pausiert")].contains(status)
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
            Text(tr("Bambu Handy ließ sich von hier nicht öffnen. Öffne es bitte vom Home-Bildschirm."))
                .font(.footnote).foregroundStyle(colors.secondary)
        }
    }

    private var bottomBar: some View {
        Group {
            switch phase {
            case .ready: mainButton(tr("Jetzt senden"), "paperplane.fill", action: send)
            case .failed: mainButton(tr("Erneut senden"), "arrow.clockwise", action: send)
            case .sending:
                Button(tr("Abbrechen"), role: .cancel) { task?.cancel() }
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
            case .done: mainButton(tr("Bambu Handy öffnen"), "arrow.up.forward.app", action: openHandy)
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

    private func send() {
        guard !sending else { return }
        name = model.rememberFileName(name)
        phase = .sending(0)
        task = Task {
            do {
                let file = try await model.sendSliced(name: name) { fraction in
                    // Reports can arrive out of order.
                    if case .sending(let shown) = phase, fraction > shown { phase = .sending(fraction) }
                }
                phase = .done(file)
            } catch {
                phase = Task.isCancelled ? .ready : .failed(error.localizedDescription)
            }
        }
    }

    private func openHandy() {
        Task {
            guard let url = URL(string: "bambu-handy://") else { return }
            handyMissing = !(await UIApplication.shared.open(url))
        }
    }
}
#endif
