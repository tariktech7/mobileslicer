#if os(iOS)
import SwiftUI
import EngineClient

@MainActor
struct PrinterAddSheet: View {
    let store: PrinterSyncStore
    @Environment(\.dismiss) private var dismiss
    /// nil is Bambu Lab
    @State private var host: SyncPrinter.Host?
    @State private var name = ""
    @State private var address = ""
    @State private var serial = ""
    @State private var code = ""
    @State private var problem: String?
    @State private var task: Task<Void, Never>?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(tr("Verbindung"), selection: $host) {
                        Text(verbatim: "Bambu Lab").tag(SyncPrinter.Host?.none)
                        Text(verbatim: "Klipper").tag(SyncPrinter.Host?.some(.moonraker))
                        Text(verbatim: "OctoPrint").tag(SyncPrinter.Host?.some(.octoPrint))
                    }.pickerStyle(.segmented)
                }.disabled(store.testing)
                if let host {
                    Section {
                        TextField("Name (optional)", text: $name)
                        TextField(tr("Adresse, z. B. 192.168.x.x"), text: $address).keyboardType(.URL).textInputAutocapitalization(.never)
                        SecureField(host == .octoPrint ? tr("API-Schlüssel") : tr("API-Schlüssel (meist nicht nötig)"), text: $code)
                        Text(host == .octoPrint ? tr("Den API-Schlüssel erstellst du in OctoPrint unter Einstellungen, Application Keys. Die Adresse ist dieselbe wie im Browser.")
                             : tr("Die Adresse ist dieselbe wie für Mainsail oder Fluidd im Browser. Der Drucker braucht Klipper mit Moonraker."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }.autocorrectionDisabled().disabled(store.testing)
                } else {
                Section("Bambu LAN") {
                    TextField("Name (optional)", text: $name)
                    TextField(tr("IP-Adresse"), text: $address).keyboardType(.URL)
                    TextField(tr("Seriennummer"), text: $serial).textInputAutocapitalization(.characters)
                    SecureField(tr("LAN-Zugangscode"), text: $code)
                    Text(tr("Seriennummer und LAN-Zugangscode findest du am Drucker. Der Abgleich funktioniert im erreichbaren Heimnetz."))
                        .font(.footnote).foregroundStyle(.secondary)
                }.autocorrectionDisabled().disabled(store.testing)
                }
                if let problem { Section { Label(problem, systemImage: "exclamationmark.circle") } }
                Section {
                    if store.testing { ProgressView(tr("Verbindung wird geprüft …")).frame(minHeight: 44) }
                    else {
                        Button(tr("Verbindung testen und speichern")) { test() }
                            .frame(minHeight: 44).disabled(address.isEmpty || (host == nil && (serial.isEmpty || code.isEmpty)) || (host == .octoPrint && code.isEmpty))
                    }
                }
            }
            .listColors()
            .navigationTitle(tr("Drucker hinzufügen"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton(tr("Abbrechen")) { task?.cancel(); store.cancelTest(); dismiss() }
                }
            }
            .alert(tr("Druckerzertifikat prüfen"), isPresented: Binding(
                get: { store.certificate != nil },
                // Only the buttons answer. Treating the closing alert as "no" could overrule "Fingerabdruck bestätigen".
                set: { _ in }
            ), presenting: store.certificate) { _ in
                Button(tr("Ablehnen"), role: .cancel) { store.answerCertificate(false) }
                Button(tr("Fingerabdruck bestätigen")) { store.answerCertificate(true) }
            } message: { certificate in
                Text(tr("Bestätige diesen SHA-256-Fingerabdruck nur, wenn er zu deinem Drucker gehört.\n\n\(certificate.fingerprint.description)"))
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .sheetColors()
        .interactiveDismissDisabled(store.testing)
        .onDisappear { task?.cancel(); store.cancelTest(); code = "" }
    }

    private func test() {
        guard task == nil, !store.testing else { return }
        problem = nil
        task = Task {
            defer { task = nil }
            do {
                if let host { try await store.add(host, name: name, address: address, key: code) }
                else { try await store.add(name: name, address: address, serial: serial, code: code) }
                code = ""
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

/// One searchable list for both physical settings: the installed plate and the printer model.
@MainActor
struct PrinterChoiceSheet<Item: Identifiable>: View {
    let title: String
    let label: (Item) -> String
    /// Heading above the item. nil shows one plain list, which must be sorted by heading otherwise.
    var heading: ((Item) -> String)? = nil
    let selected: Item.ID?
    let load: @MainActor () async throws -> [Item]
    let choose: @MainActor (Item) -> Void
    @State private var items: [Item] = []
    @State private var query = ""
    @State private var problem: String?
    @State private var loading = true
    @State private var reloadGeneration = 0
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let filtered = items.filter { item in
            query.split(separator: " ").allSatisfy { "\(heading?(item) ?? "") \(label(item))".localizedStandardContains($0) }
        }
        let groups = Dictionary(grouping: filtered) { heading?($0) ?? "" }
        let titles = filtered.reduce(into: [String]()) { list, item in
            let title = heading?(item) ?? ""
            if list.last != title { list.append(title) }
        }
        NavigationStack {
            List {
                if let problem {
                    Label(problem, systemImage: "exclamationmark.circle")
                    Button(tr("Erneut versuchen")) { Task { await reload() } }.disabled(loading)
                } else if loading {
                    ProgressView(tr("Wird geladen …"))
                } else if filtered.isEmpty {
                    Text(query.isEmpty ? tr("Keine Einträge verfügbar.") : tr("Keine Treffer für „\(query)“."))
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(titles, id: \.self) { title in
                        if title.isEmpty { rows(groups[title] ?? []) }
                        else { Section(title) { rows(groups[title] ?? []) } }
                    }
                }
            }
            .listColors()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { CloseButton { dismiss() } }
            }
        }
        .task { await reload() }
        .sheetColors()
    }

    private func rows(_ items: [Item]) -> some View {
        ForEach(items) { item in
            Button {
                choose(item)
                dismiss()
            } label: {
                HStack {
                    Text(label(item))
                    Spacer()
                    if selected == item.id { Image(systemName: "checkmark") }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .accessibilityAddTraits(selected == item.id ? .isSelected : [])
            }
        }
    }

    private func reload() async {
        reloadGeneration &+= 1
        let gen = reloadGeneration
        problem = nil
        loading = true
        defer { if gen == reloadGeneration { loading = false } }
        do {
            let loaded = try await load()
            guard gen == reloadGeneration else { return }
            items = loaded
        }
        catch is CancellationError { return }
        catch {
            guard gen == reloadGeneration else { return }
            problem = error.localizedDescription
        }
    }
}

@MainActor
struct PrinterModelSheet: View {
    let engine: EngineClient
    let selected: String?
    /// A connected printer is always a Bambu.
    let bambuOnly: Bool
    let choose: @MainActor (String) -> Void

    var body: some View {
        PrinterChoiceSheet(title: tr("Druckermodell"), label: { (item: PrinterModelInfo) in item.model },
                           heading: bambuOnly ? nil : { $0.maker }, selected: selected,
                           load: { try await engine.printerModels(vendor: bambuOnly ? "BBL" : nil) }, choose: { choose($0.model) })
    }
}

@MainActor
struct PrinterPlateSheet: View {
    let store: PrinterSyncStore
    let engine: EngineClient
    let printer: SyncPrinter

    var body: some View {
        PrinterChoiceSheet(title: tr("Verbaute Druckplatte"), label: { (item: SyncBedTypes.Choice) in item.label },
                           selected: printer.bed?.id, load: {
            guard let labels = try await engine.schema()["curr_bed_type"]?.enumLabels, !labels.isEmpty else {
                throw EngineError.invalidResponse
            }
            return labels.enumerated().map { SyncBedTypes.Choice(value: $0.offset + 1, label: $0.element) }
        }, choose: { store.setBed($0, for: printer.id) })
    }
}
#endif
