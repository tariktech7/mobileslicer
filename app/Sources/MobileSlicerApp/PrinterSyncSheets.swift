#if os(iOS)
import SwiftUI
import EngineClient
import PrinterKit

@MainActor
struct PrinterAddSheet: View {
    private enum ConnectionKind: Hashable, Identifiable {
        case bambu
        case host(PrinterHostKind)

        var id: String {
            switch self {
            case .bambu: "bambu"
            case .host(let kind): kind.rawValue
            }
        }

        var title: String {
            switch self {
            case .bambu: "Bambu Lab"
            case .host(let kind): kind.title
            }
        }
    }

    private enum Step {
        case discover, model, kinds, connect
    }

    let store: PrinterSyncStore
    var engine: EngineClient? = nil
    @Environment(\.dismiss) private var dismiss

    @State private var step: Step = .discover
    @State private var found: [FoundPrinter] = []
    @State private var searching = false
    @State private var searchTask: Task<Void, Never>?
    @State private var models: [PrinterModelInfo] = []
    @State private var loadingModels = false
    @State private var modelProblem: String?
    @State private var query = ""
    @State private var selectedModel: PrinterModelInfo?
    @State private var detectedModelName: String?
    @State private var connectionKind: ConnectionKind?
    @State private var fromDiscovery = false
    @State private var showSerialField = false
    @State private var name = ""
    @State private var address = ""
    @State private var serial = ""
    @State private var user = ""
    @State private var code = ""
    @State private var problem: String?
    @State private var task: Task<Void, Never>?

    init(store: PrinterSyncStore, engine: EngineClient? = nil) {
        self.store = store
        self.engine = engine
    }

    private var allKinds: [ConnectionKind] {
        [.bambu] + PrinterHostKind.allCases.map { .host($0) }
    }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .discover: discoverStep
                case .model: modelStep
                case .kinds: kindsStep
                case .connect: connectStep
                }
            }
            .listColors()
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if step == .discover {
                        CloseButton(tr("Abbrechen")) { cancelAll(); dismiss() }
                    } else if step == .model {
                        Button(tr("Zurück")) {
                            problem = nil
                            step = .discover
                        }
                        .disabled(store.testing)
                    } else if step == .kinds {
                        Button(tr("Zurück")) {
                            step = engine != nil ? .model : .discover
                        }
                        .disabled(store.testing)
                    } else {
                        Button(tr("Zurück")) {
                            problem = nil
                            if fromDiscovery {
                                fromDiscovery = false
                                step = .discover
                            } else {
                                step = selectedModel != nil ? .model : .kinds
                            }
                        }
                        .disabled(store.testing)
                    }
                }
                if step != .discover {
                    ToolbarItem(placement: .topBarTrailing) {
                        CloseButton { cancelAll(); dismiss() }
                            .disabled(store.testing)
                    }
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
        .task {
            startSearch()
        }
        .onDisappear { cancelAll(); code = ""; user = "" }
    }

    private var navigationTitle: String {
        switch step {
        case .discover: tr("Drucker hinzufügen")
        case .model: tr("Druckermodell")
        case .kinds: tr("Verbindungsart")
        case .connect:
            if fromDiscovery, !name.isEmpty { name }
            else { selectedModel?.model ?? detectedModelName ?? connectionKind?.title ?? tr("Drucker hinzufügen") }
        }
    }

    private var discoverStep: some View {
        List {
            Section(tr("Im WLAN gefunden")) {
                if searching {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(tr("Suche im WLAN …"))
                            .foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                }

                ForEach(found) { item in
                    let saved = isSaved(item)
                    Button {
                        selectFound(item)
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name ?? item.address)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(saved ? .secondary : .primary)
                                Text(foundSubtitle(item))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if saved {
                                Label(tr("Hinzugefügt"), systemImage: "checkmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            } else {
                                Image(systemName: "chevron.right")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .disabled(saved || store.testing)
                }

                if !searching && found.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(tr("Kein Drucker im WLAN gefunden."))
                            .font(.subheadline.weight(.semibold))
                        Text(tr("Häufige Gründe: anderes WLAN, Drucker ausgeschaltet oder der Zugriff auf das lokale Netzwerk ist in den iOS-Einstellungen abgelehnt."))
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                            Button(tr("Einstellungen öffnen")) {
                                UIApplication.shared.open(settingsURL)
                            }
                            .font(.subheadline.weight(.semibold))
                            .frame(minHeight: 36)
                        }
                    }
                    .padding(.vertical, 4)
                }

                if !searching {
                    Button {
                        startSearch()
                    } label: {
                        Label(tr("Erneut suchen"), systemImage: "arrow.clockwise")
                            .frame(minHeight: 44)
                    }
                    .disabled(store.testing)
                }
            }

            Section {
                Button {
                    fromDiscovery = false
                    showSerialField = false
                    problem = nil
                    if engine != nil {
                        step = .model
                        if models.isEmpty { Task { await loadModels() } }
                    } else {
                        step = .kinds
                    }
                } label: {
                    HStack {
                        Text(tr("Nicht dabei? Von Hand hinzufügen"))
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
            }
        }
    }

    private var modelStep: some View {
        let filtered = models.filter { item in
            query.split(separator: " ").allSatisfy { "\(item.maker) \(item.model)".localizedStandardContains($0) }
        }
        let groups = Dictionary(grouping: filtered, by: \.maker)
        let titles = filtered.reduce(into: [String]()) { list, item in
            if list.last != item.maker { list.append(item.maker) }
        }

        return List {
            Section {
                Button {
                    selectedModel = nil
                    detectedModelName = nil
                    connectionKind = nil
                    query = ""
                    step = .kinds
                } label: {
                    HStack {
                        Text(tr("Ich weiß mein Modell nicht"))
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
            }

            if let modelProblem {
                Section {
                    Label(modelProblem, systemImage: "exclamationmark.circle")
                    Button(tr("Erneut versuchen")) { Task { await loadModels() } }
                        .disabled(loadingModels)
                }
            } else if loadingModels {
                Section { ProgressView(tr("Wird geladen …")) }
            } else if filtered.isEmpty {
                Section {
                    Text(query.isEmpty ? tr("Keine Einträge verfügbar.") : tr("Keine Treffer für „\(query)“."))
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(titles, id: \.self) { title in
                    Section(title) {
                        ForEach(groups[title] ?? []) { item in
                            Button {
                                selectModel(item)
                            } label: {
                                HStack {
                                    Text(item.model)
                                    Spacer()
                                    if selectedModel?.id == item.id { Image(systemName: "checkmark") }
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                        }
                    }
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
    }

    private var kindsStep: some View {
        List {
            Section {
                ForEach(allKinds) { item in
                    Button {
                        connectionKind = item
                        showSerialField = false
                        problem = nil
                        step = .connect
                    } label: {
                        HStack {
                            Text(verbatim: item.title)
                            Spacer()
                            if connectionKind == item { Image(systemName: "checkmark") }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                }
            } footer: {
                Text(tr("Wähle die Verbindungsart, die dein Drucker im Heimnetz unterstützt."))
            }
        }
    }

    private var connectStep: some View {
        Form {
            if !fromDiscovery, let selectedModel {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tr("Druckermodell")).font(.caption).foregroundStyle(.secondary)
                            Text(selectedModel.model).font(.subheadline.weight(.semibold))
                        }
                        Spacer()
                        Button(tr("Ändern")) { step = .model }
                            .font(.subheadline)
                            .disabled(store.testing)
                    }
                    .frame(minHeight: 44)
                }
            }

            if !fromDiscovery {
                Section {
                    Picker(tr("Verbindungsart"), selection: Binding(
                        get: { connectionKind },
                        set: { next in
                            connectionKind = next
                            showSerialField = false
                            problem = nil
                        }
                    )) {
                        if connectionKind == nil {
                            Text(tr("Bitte wählen")).tag(ConnectionKind?.none)
                        }
                        ForEach(allKinds) { item in
                            Text(verbatim: item.title).tag(ConnectionKind?.some(item))
                        }
                    }
                }
                .disabled(store.testing)
            }

            if let connectionKind {
                switch connectionKind {
                case .bambu:
                    Section("Bambu LAN") {
                        if !fromDiscovery {
                            TextField("Name (optional)", text: $name)
                            TextField(tr("IP-Adresse"), text: $address).keyboardType(.URL)
                        }
                        if showSerialField {
                            TextField(tr("Seriennummer"), text: $serial).textInputAutocapitalization(.characters)
                        }
                        SecureField(tr("LAN-Zugangscode"), text: $code)
                        Text(fromDiscovery
                             ? tr("Den LAN-Zugangscode findest du am Drucker im Menü Netzwerk unter Nur LAN.")
                             : tr("Den LAN-Zugangscode findest du am Drucker im Menü Netzwerk unter Nur LAN. Die Seriennummer liest die App automatisch aus."))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .autocorrectionDisabled()
                    .disabled(store.testing)
                case .host(let kind):
                    if !fromDiscovery {
                        Section {
                            TextField("Name (optional)", text: $name)
                            TextField(tr("Adresse, z. B. 192.168.x.x"), text: $address)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                            Text(PrinterHostConnector.addressHint(for: kind))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .autocorrectionDisabled()
                        .disabled(store.testing)
                    }

                    if kind.user != .none {
                        Section {
                            TextField(PrinterHostConnector.userLabel(for: kind), text: $user)
                                .textInputAutocapitalization(.never)
                            Text(PrinterHostConnector.userHint(for: kind))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        .autocorrectionDisabled()
                        .disabled(store.testing)
                    }

                    if kind.key != .none {
                        Section {
                            SecureField(PrinterHostConnector.keyLabel(for: kind, model: selectedModel?.model), text: $code)
                            let hint = PrinterHostConnector.keyHint(for: kind)
                            if !hint.isEmpty {
                                Text(hint).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .autocorrectionDisabled()
                        .disabled(store.testing)
                    }
                }
            }

            if let problem {
                Section { Label(problem, systemImage: "exclamationmark.circle") }
            }

            Section {
                if store.testing {
                    ProgressView(tr("Verbindung wird geprüft …")).frame(minHeight: 44)
                } else {
                    Button(tr("Verbindung testen und speichern")) { test() }
                        .frame(minHeight: 44)
                        .disabled(!canSubmit)
                }
            }
        }
    }

    private var canSubmit: Bool {
        guard let connectionKind else { return false }
        let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAddress.isEmpty else { return false }
        switch connectionKind {
        case .bambu:
            if showSerialField && serial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
            return !code.isEmpty
        case .host(let kind):
            if kind.user == .required && user.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
            if kind.key(model: selectedModel?.model) == .required && code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
            return true
        }
    }

    private func isSaved(_ item: FoundPrinter) -> Bool {
        let savedAddresses = Set(store.printers.map { $0.address.trimmingCharacters(in: CharacterSet(charactersIn: "/")) })
        let raw = item.address.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if savedAddresses.contains(raw) { return true }
        if let kind = item.kind, let normalized = try? PrinterHostConnector.address(item.address, kind: kind).absoluteString {
            return savedAddresses.contains(normalized.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
        }
        return false
    }

    private func foundSubtitle(_ item: FoundPrinter) -> String {
        let kindTitle = item.kind?.title ?? "Bambu Lab"
        let model = item.kind == nil ? item.serial.flatMap(BambuModel.name(serial:)) : nil
        let parts = [model, kindTitle].compactMap { $0 }
        return parts.joined(separator: " · ")
    }

    private func startSearch() {
        searchTask?.cancel()
        found = []
        searching = true
        searchTask = Task {
            for await items in PrinterFinder.search() {
                if Task.isCancelled { return }
                found = items
            }
            if !Task.isCancelled { searching = false }
        }
    }

    private func cancelAll() {
        searchTask?.cancel()
        searchTask = nil
        task?.cancel()
        task = nil
        store.cancelTest()
    }

    private func selectFound(_ item: FoundPrinter) {
        fromDiscovery = true
        showSerialField = false
        problem = nil
        selectedModel = nil
        name = item.name ?? ""
        address = item.address
        user = ""
        code = ""
        if let kind = item.kind {
            serial = ""
            detectedModelName = nil
            connectionKind = .host(kind)
            step = .connect
            if kind.user != .required && kind.key != .required {
                test()
            }
        } else {
            serial = item.serial ?? ""
            detectedModelName = item.serial.flatMap(BambuModel.name(serial:))
            connectionKind = .bambu
            step = .connect
        }
    }

    private func loadModels() async {
        guard let engine else { return }
        loadingModels = true
        modelProblem = nil
        defer { loadingModels = false }
        do {
            models = try await engine.printerModels(vendor: nil)
        } catch is CancellationError {
            return
        } catch {
            modelProblem = error.localizedDescription
        }
    }

    private func selectModel(_ item: PrinterModelInfo) {
        selectedModel = item
        detectedModelName = nil
        fromDiscovery = false
        showSerialField = false
        problem = nil
        query = ""
        if item.vendor == "BBL" {
            connectionKind = .bambu
            step = .connect
            return
        }
        connectionKind = item.host.flatMap(PrinterHostKind.init(rawValue:)).map { .host($0) }
        step = .connect
    }

    private func test() {
        guard task == nil, !store.testing, let connectionKind else { return }
        problem = nil
        task = Task {
            defer { task = nil }
            do {
                switch connectionKind {
                case .bambu:
                    let trimmedAddress = address.trimmingCharacters(in: .whitespacesAndNewlines)
                    var resolvedSerial = serial.trimmingCharacters(in: .whitespacesAndNewlines)
                    if resolvedSerial.isEmpty {
                        do {
                            resolvedSerial = try await PrinterFinder.bambuSerial(at: trimmedAddress)
                            serial = resolvedSerial
                        } catch is CancellationError {
                            return
                        } catch {
                            showSerialField = true
                            problem = tr("Die Seriennummer konnte nicht automatisch gelesen werden. Gib sie bitte selbst ein.")
                            return
                        }
                    }
                    let modelName = selectedModel?.model ?? detectedModelName ?? BambuModel.name(serial: resolvedSerial)
                    try await store.add(name: name, address: trimmedAddress, serial: resolvedSerial, code: code, model: modelName)
                case .host(let kind):
                    try await store.add(kind, name: name, address: address, user: user, key: code, model: selectedModel?.model)
                }
                code = ""
                user = ""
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
