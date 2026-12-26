#if os(iOS)
import SwiftUI
import EngineClient

extension CalibrationKind {
    var title: String {
        switch self {
        case .temperature: "Temperatur"
        case .flow: "Flussrate"
        case .pressureAdvance: "Pressure Advance"
        case .volumetricSpeed: "Maximaler Volumenstrom"
        case .retraction: "Rückzug"
        case .cornering: "Kurvenverhalten"
        case .vfa: "Feine Streifen (VFA)"
        case .shapingFrequency: "Input Shaping: Frequenz"
        case .shapingDamping: "Input Shaping: Dämpfung"
        }
    }
    var purpose: String {
        switch self {
        case .temperature: "Turm mit mehreren Temperaturen, zeigt die beste Düsentemperatur."
        case .flow: "Testflächen für die richtige Materialmenge."
        case .pressureAdvance: "Saubere Ecken und gleichmäßige Linien."
        case .volumetricSpeed: "Wie viel Filament die Düse höchstens schafft."
        case .retraction: "Gegen Fäden zwischen Teilen."
        case .cornering: "Schärfe von Ecken bei hohem Tempo."
        case .vfa: "Tempo finden, bei dem keine feinen Streifen entstehen."
        case .shapingFrequency, .shapingDamping: "Gegen Schwingungen an Kanten."
        }
    }
}

@MainActor
extension Workspace {
    /// Orca creates a new project for the test. True when it accepted the values.
    func runCalibration(_ kind: CalibrationKind, values: [String: JSONValue]) async -> Bool {
        var accepted = false
        let done = await editProject { engine in
            let result = try await engine.runCalibration(kind, values: values)
            accepted = result.accepted && !result.project.objects.isEmpty
            return result.project
        }
        if !done, let engine, let current = try? await engine.project() {
            // The old project is already gone when Orca refuses the test, so show what is really open.
            let text = editor.problem
            acceptEdit(current, changed: true)
            settings.projectChanged()
            editor.problem = text
        }
        guard done, accepted else { return false }
        settings.projectChanged()
        area = .edit
        return true
    }
}

@MainActor
struct CalibrationList: View {
    let model: Workspace
    let finished: () -> Void

    var body: some View {
        List {
            Section {
                ForEach(CalibrationKind.allCases) { kind in
                    NavigationLink {
                        CalibrationFormView(model: model, kind: kind, finished: finished)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.title)
                            Text(kind.purpose).font(.footnote).foregroundStyle(.secondary)
                        }.frame(minHeight: 44)
                    }
                }
            } footer: {
                Text("Der Test ersetzt das offene Projekt und nutzt den gewählten Drucker, das Filament und den Prozess.")
            }
        }.disabled(!model.editingAvailable)
    }
}

@MainActor
private struct CalibrationFormView: View {
    let model: Workspace
    let kind: CalibrationKind
    let finished: () -> Void
    @State private var form: CalibrationForm?
    @State private var loadError: String?
    @State private var values: [String: JSONValue] = [:]
    @State private var enabled: [String: Bool] = [:]
    @State private var updating = false
    @State private var updateGeneration = 0
    @State private var confirming = false

    var body: some View {
        Form {
            if let form {
                Section {
                    ForEach(form.fields.indices, id: \.self) { index in row(form.fields[index], previous: index > 0 ? form.fields[index - 1] : nil) }
                }
                Section {
                    Button("Test erstellen") {
                        if model.project?.objects.isEmpty == false { confirming = true } else { create() }
                    }.frame(maxWidth: .infinity, minHeight: 44).disabled(updating || !model.editingAvailable)
                }
            } else if let loadError {
                Section {
                    Label(loadError, systemImage: "exclamationmark.circle").font(.subheadline)
                    Button("Erneut versuchen") { Task { await load() } }.frame(minHeight: 44)
                }
            } else { ProgressView().frame(maxWidth: .infinity) }
        }
        .navigationTitle(kind.title).navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .confirmationDialog("Offenes Projekt ersetzen?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Ersetzen", role: .destructive) { create() }
                .disabled(!model.editingAvailable || updating)
        } message: {
            Text("Nicht gesicherte Änderungen am offenen Projekt gehen verloren. Sichern kannst du es unter Mehr.")
        }
    }

    @ViewBuilder
    private func row(_ field: CalibrationForm.Field, previous: CalibrationForm.Field?) -> some View {
        let label = title(field, previous: previous)
        if field.kind == "note" {
            Text(field.label).font(.footnote).foregroundStyle(.secondary)
        } else if let key = field.key {
            Group {
                switch field.kind {
                case "radio":
                    Picker(label, selection: Binding(get: { if case .integer(let x)? = values[key] { x } else { 0 } },
                                                     set: { values[key] = .integer($0); refresh() })) {
                        let options = field.options ?? []
                        ForEach(options.indices, id: \.self) { Text(options[$0]).tag($0) }
                    }
                case "check":
                    VStack(alignment: .leading) {
                        Toggle(label, isOn: Binding(get: { values[key] == .bool(true) }, set: { values[key] = .bool($0) }))
                        if let tip = field.tooltip, !tip.isEmpty { Text(tip).font(.footnote).foregroundStyle(.secondary) }
                    }
                default:
                    HStack {
                        Text(label)
                        TextField(label, text: Binding(get: { if case .string(let x)? = values[key] { x } else { "" } },
                                                       set: { values[key] = .string($0.replacingOccurrences(of: ",", with: isList(key) ? "," : ".")) }))
                            .multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation)
                        if let unit = field.unit, !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
                    }
                }
            }.frame(minHeight: 44).disabled(enabled[key] == false || updating)
        }
    }

    /// Accelerations and speeds are comma separated lists, everything else a single number.
    private func isList(_ key: String) -> Bool { key == "accels" || key == "speeds" }

    /// The desktop puts two inputs behind one label, the second one arrives without a label.
    private func title(_ field: CalibrationForm.Field, previous: CalibrationForm.Field?) -> String {
        let trim = CharacterSet(charactersIn: ": ")
        let own = field.label.trimmingCharacters(in: trim)
        if !own.isEmpty { return own }
        return (previous?.label.trimmingCharacters(in: trim)).map { "\($0), zweiter Wert" } ?? "Wert"
    }

    private func load() async {
        guard form == nil, let engine = model.engine else { return }
        loadError = nil
        do {
            let loaded = try await engine.calibrationForm(kind)
            values = loaded.initialValues
            form = loaded
            await update()
        } catch is CancellationError { return }
        catch {
            loadError = error.localizedDescription
            model.editor.problem = error.localizedDescription
        }
    }

    private func create() {
        guard model.editingAvailable, !updating else { return }
        Task {
            if await model.runCalibration(kind, values: values) { finished() }
            else if model.editor.problem == nil { model.editor.problem = "Orca hat diese Werte nicht angenommen." }
        }
    }

    private func refresh() { Task { await update() } }

    /// Lets Orca adjust defaults and locks that depend on a choice, as its dialogs do.
    private func update() async {
        guard let engine = model.engine else { return }
        updateGeneration &+= 1
        let gen = updateGeneration
        updating = true
        defer { if gen == updateGeneration { updating = false } }
        do {
            let result = try await engine.updateCalibration(kind, values: values)
            guard gen == updateGeneration else { return }
            values = result.values
            enabled = result.enabled
        } catch is CancellationError { return }
        catch {
            guard gen == updateGeneration else { return }
            model.editor.problem = error.localizedDescription
        }
    }
}
#endif
