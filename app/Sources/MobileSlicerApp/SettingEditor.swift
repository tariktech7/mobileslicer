#if os(iOS)
import SwiftUI
import EngineClient

@MainActor
struct SettingEditor: View {
    let store: SettingsStore
    let field: ProcessSetting
    @Environment(\.dismiss) private var dismiss
    @State private var draft: [String]
    @State private var problem: String?
    private let vector: Bool

    init(store: SettingsStore, field: ProcessSetting) {
        self.store = store
        self.field = field
        if case .vector(let values) = field.value {
            vector = true
            _draft = State(initialValue: values.map { Self.shown($0, field) })
        } else {
            vector = false
            _draft = State(initialValue: [Self.shown(field.scalar ?? "", field)])
        }
    }

    /// Numbers with the decimal sign of the chosen language. Both signs are accepted when saving.
    private static func shown(_ text: String, _ field: ProcessSetting) -> String {
        field.definition.type.isNumeric && field.choices.isEmpty
            ? text.replacingOccurrences(of: ".", with: AppLanguage.current.decimalSeparator) : text
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(field.entry.path).font(.footnote).foregroundStyle(.secondary)
                    if !field.definition.tooltip.isEmpty { Text(field.definition.tooltip).font(.body) }
                }
                if field.enabled {
                    Section {
                        if draft.isEmpty { Text(tr("Keine Werte vorhanden")).foregroundStyle(.secondary) }
                        ForEach(draft.indices, id: \.self) { index in
                            if !vector || field.elementVisible(index) {
                                editor($draft[index], name: vector ? tr("Wert \(index + 1)") : field.title)
                                    .disabled(vector && !field.elementEnabled(index))
                            }
                        }
                    } footer: {
                        if let bounds = limits { Text(bounds) }
                    }
                    if field.changed {
                        Section { Button(tr("Wert zurücksetzen")) { Task { await reset() } }.frame(minHeight: 44) }
                    }
                } else {
                    Section { LabeledContent(tr("Wert"), value: field.display) }
                }
                if let problem {
                    Section { Label(problem, systemImage: "exclamationmark.circle") }
                }
            }
            .listColors()
            .disabled(store.busy)
            .navigationTitle(field.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton(field.enabled ? tr("Abbrechen") : tr("Schließen")) { dismiss() }
                        .disabled(store.busy)
                }
                if field.enabled {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(tr("Übernehmen")) { Task { await save() } }
                            .disabled(store.busy || draft.isEmpty)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large]).sheetColors()
        .interactiveDismissDisabled(store.busy)
    }

    @ViewBuilder private func editor(_ value: Binding<String>, name: String) -> some View {
        if !field.choices.isEmpty {
            if field.id == "sparse_infill_pattern" {
                ForEach(field.choices) { choice in
                    Button { value.wrappedValue = choice.id } label: {
                        HStack(spacing: 12) {
                            InfillSample(pattern: choice.id).frame(width: 32, height: 32)
                            Text(choice.label)
                            Spacer()
                            if value.wrappedValue == choice.id { Image(systemName: "checkmark") }
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(value.wrappedValue == choice.id ? .isSelected : [])
                }
            } else {
                Picker(name, selection: value) {
                    if !field.choices.contains(where: { $0.id == value.wrappedValue }) {
                        Text(value.wrappedValue.isEmpty ? tr("Nicht gewählt") : value.wrappedValue).tag(value.wrappedValue)
                    }
                    ForEach(field.choices) { Text($0.label).tag($0.id) }
                }.frame(minHeight: 44)
            }
        } else if field.definition.type == .bool || field.definition.type == .bools {
            Toggle(name, isOn: Binding(get: { ["1", "true"].contains(value.wrappedValue) },
                                       set: { value.wrappedValue = $0 ? "1" : "0" })).frame(minHeight: 44)
        } else if field.definition.multiline == true {
            TextEditor(text: value).frame(minHeight: 112).accessibilityLabel(name)
        } else {
            HStack(spacing: 8) {
                if vector { Text(name).accessibilityHidden(true) }
                TextField(name, text: value)
                    .multilineTextAlignment(vector ? .trailing : .leading)
                    .keyboardType(field.definition.type.isNumeric ? .numbersAndPunctuation : .default)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                if !field.unit.isEmpty, !value.wrappedValue.hasSuffix("%") {
                    Text(field.unit).foregroundStyle(.secondary)
                }
            }.frame(minHeight: 44)
        }
    }

    private var limits: String? {
        guard field.definition.type.isNumeric else { return nil }
        let locale = AppLanguage.current.locale
        if let min = field.definition.min, let max = field.definition.max {
            return tr("\(min.formatted(.number.locale(locale))) bis \(max.formatted(.number.locale(locale)))")
        }
        if let min = field.definition.min { return tr("Ab \(min.formatted(.number.locale(locale)))") }
        if let max = field.definition.max { return tr("Bis \(max.formatted(.number.locale(locale)))") }
        return nil
    }

    private func save() async {
        problem = nil
        do {
            let values: [String]
            do {
                values = try draft.enumerated().map { index, text in
                    if vector && !field.elementEnabled(index), case .vector(let old) = field.value, old.indices.contains(index) { return old[index] }
                    return try ProcessValueInput.scalar(text, definition: field.definition, choices: field.choices)
                }
            } catch {
                problem = tr("Prüfe den Wert, die Einheit und den zulässigen Bereich.")
                return
            }
            guard let first = values.first else { return }
            try await store.write(field, value: vector ? .vector(values) : .scalar(first))
            dismiss()
        } catch { problem = error.localizedDescription }
    }

    private func reset() async {
        problem = nil
        do {
            try await store.reset(field)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

@MainActor
struct PresetPicker: View {
    let store: SettingsStore
    let kind: PresetKind
    @Environment(\.dismiss) private var dismiss
    @State private var profiles: [Preset] = []
    @State private var query = ""
    @State private var slot = 0
    @State private var loading = true
    @State private var problem: String?
    @State private var attemptedName: String?
    @State private var confirmDelete = false

    private var currentName: String? {
        guard let presets = store.presets else { return nil }
        switch kind {
        case .printer: return presets.printer.name
        case .process: return presets.print.name
        case .filament:
            return presets.filaments.indices.contains(slot) ? presets.filaments[slot].name : presets.filament.name
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if kind == .filament, let slots = store.presets?.filaments, slots.count > 1 {
                    Picker(tr("Filamentplatz"), selection: $slot) {
                        ForEach(slots.indices, id: \.self) { index in
                            Text("\(index + 1) · \(slots[index].label)").tag(index)
                        }
                    }.frame(minHeight: 44)
                }
                if let problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.circle")
                        if let attemptedName {
                            Button(tr("Auswahl erneut versuchen")) { Task { await select(attemptedName) } }
                        } else {
                            Button(tr("Profile neu laden")) { Task { await load() } }
                        }
                    }
                }
                if loading {
                    ProgressView(tr("Profile werden geladen …"))
                } else {
                    let matches = profiles.filter {
                        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || [$0.label, $0.name, $0.vendor ?? ""].contains { $0.localizedStandardContains(query) }
                    }
                    if matches.isEmpty && problem == nil { Text(tr("Keine passenden Profile")) }
                    let own = kind == .process ? matches.filter(\.own) : []
                    if !own.isEmpty {
                        Section(tr("Eigene Profile")) {
                            ForEach(own, id: \.name) { row($0) }
                            if store.ownProcess, let currentName, own.contains(where: { $0.name == currentName }) {
                                Button(tr("„\(currentName)“ löschen"), role: .destructive) { confirmDelete = true }.frame(minHeight: 44)
                            }
                        }
                        Section(tr("Weitere Profile")) {
                            ForEach(matches.filter { !$0.own }, id: \.name) { row($0) }
                        }
                    } else {
                        ForEach(matches, id: \.name) { row($0) }
                    }
                }
            }
            .listColors()
            .disabled(store.busy)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: tr("\(kind.title) suchen"))
            .navigationTitle(kind.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseButton { dismiss() }.disabled(store.busy)
                }
            }
        }
        .confirmationDialog(tr("Profil löschen?"), isPresented: $confirmDelete, titleVisibility: .visible) {
            Button(tr("Löschen"), role: .destructive) { Task { await deleteCurrent() } }
        }
        .task { await load() }
        .presentationDetents([.medium, .large]).sheetColors()
        .interactiveDismissDisabled(store.busy)
    }

    private func row(_ profile: Preset) -> some View {
        Button { Task { await select(profile.name) } } label: {
            HStack {
                Text(profile.label)
                Spacer()
                if profile.name == currentName { Image(systemName: "checkmark") }
            }
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityAddTraits(profile.name == currentName ? .isSelected : [])
    }

    private func deleteCurrent() async {
        attemptedName = nil
        do {
            try await store.deleteOwnProcess()
            await load()
        } catch { problem = error.localizedDescription }
    }

    private func load() async {
        guard let engine = store.engine else { return }
        loading = true
        problem = nil
        defer { loading = false }
        do { profiles = try await engine.listPresets(kind) }
        catch is CancellationError {}
        catch { problem = error.localizedDescription }
    }

    private func select(_ name: String) async {
        // Choosing the current profile again would ask about unsaved changes for nothing.
        guard name != currentName else { dismiss(); return }
        problem = nil
        attemptedName = name
        let filamentSlot = kind == .filament && store.presets?.filaments.indices.contains(slot) == true ? slot : nil
        do {
            try await store.selectPreset(kind, name: name, slot: filamentSlot)
            dismiss()
        } catch is CancellationError {}
        catch { problem = error.localizedDescription }
    }
}

/// Saves the current process settings under a name of the user's choice.
@MainActor
struct SaveProcessView: View {
    let store: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var name = ""
    @State private var check: EngineClient.NameCheck?
    @State private var problem: String?

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(tr("Name, zum Beispiel 0,2 mm stabil"), text: $name)
                        .focused($focused).autocorrectionDisabled().submitLabel(.done)
                        .onSubmit { Task { await save() } }.frame(minHeight: 44)
                } footer: {
                    if let info = problem ?? (trimmed.isEmpty ? nil : check?.info), !info.isEmpty {
                        Label(info, systemImage: "exclamationmark.circle")
                    } else {
                        Text(tr("Speichert alle Prozess-Einstellungen, auch Schichthöhe, Wände und Füllung. Du wählst das Profil später unter „Prozess“ aus."))
                    }
                }
                if let base = store.presets?.print.label {
                    Section { LabeledContent(tr("Grundlage"), value: base) }
                }
            }
            .listColors()
            .disabled(store.busy)
            .navigationTitle(tr("Eigenes Profil")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { CloseButton(tr("Abbrechen")) { dismiss() }.disabled(store.busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Speichern")) { Task { await save() } }
                        .disabled(store.busy || trimmed.isEmpty || check?.level == .error)
                }
            }
        }
        .onAppear {
            if store.ownProcess, let current = store.presets?.print.name { name = current }
            focused = true
        }
        .task(id: trimmed) {
            check = nil
            problem = nil
            guard !trimmed.isEmpty, let engine = store.engine else { return }
            let result = try? await engine.checkPresetName(.process, name: trimmed)
            if !Task.isCancelled { check = result }
        }
        .presentationDetents([.medium, .large]).sheetColors()
        .interactiveDismissDisabled(store.busy)
    }

    private func save() async {
        guard !trimmed.isEmpty, let engine = store.engine, !store.busy else { return }
        do {
            let result = try await engine.checkPresetName(.process, name: trimmed)
            // Overwriting shows its warning first. A second tap then saves.
            let seen = check?.level == .warning
            check = result
            guard result.level == .ok || (result.level == .warning && seen) else { return }
            try await store.saveProcess(name: trimmed)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}
#endif
