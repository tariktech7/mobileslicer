#if os(iOS)
import SwiftUI
import EngineClient

extension CalibrationKind {
    var title: String {
        switch self {
        case .temperature: tr("Temperatur")
        case .flow: tr("Flussrate")
        case .pressureAdvance: "Pressure Advance"
        case .volumetricSpeed: tr("Maximaler Volumenstrom")
        case .retraction: tr("Rückzug")
        case .cornering: tr("Kurvenverhalten")
        case .vfa: tr("Feine Streifen (VFA)")
        case .shapingFrequency: tr("Input Shaping: Frequenz")
        case .shapingDamping: tr("Input Shaping: Dämpfung")
        }
    }
    var purpose: String {
        switch self {
        case .temperature: tr("Turm mit mehreren Temperaturen, zeigt die beste Düsentemperatur.")
        case .flow: tr("Testflächen für die richtige Materialmenge.")
        case .pressureAdvance: tr("Saubere Ecken und gleichmäßige Linien.")
        case .volumetricSpeed: tr("Wie viel Filament die Düse höchstens schafft.")
        case .retraction: tr("Gegen Fäden zwischen Teilen.")
        case .cornering: tr("Schärfe von Ecken bei hohem Tempo.")
        case .vfa: tr("Tempo finden, bei dem keine feinen Streifen entstehen.")
        case .shapingFrequency, .shapingDamping: tr("Gegen Schwingungen an Kanten.")
        }
    }
}

@MainActor
extension Workspace {
    /// Orca creates a new project for the test. True when it accepted the values.
    func runCalibration(_ kind: CalibrationKind, values: [String: JSONValue]) async -> Bool {
        var accepted = false
        guard editingAvailable else { return false }
        await saveNow()
        // From here on the core holds another project, it must not overwrite the saved one.
        syncDocumentID = UUID()
        calibrationDocument = syncDocumentID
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
                Text(tr("Der Test ersetzt das offene Projekt und nutzt den gewählten Drucker, das Filament und den Prozess."))
            }
        }.listColors().disabled(!model.editingAvailable)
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
                    Button {
                        if model.project?.objects.isEmpty == false { confirming = true } else { create() }
                    } label: { Text(tr("Test erstellen")).font(.headline).frame(maxWidth: .infinity, minHeight: 38) }
                        .prominentButton().disabled(updating || !model.editingAvailable)
                }.listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            } else if let loadError {
                Section {
                    Label(loadError, systemImage: "exclamationmark.circle").font(.subheadline)
                    Button(tr("Erneut versuchen")) { Task { await load() } }.frame(minHeight: 44)
                }
            } else { ProgressView().frame(maxWidth: .infinity) }
        }
        .listColors()
        .navigationTitle(kind.title).navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .confirmationDialog(tr("Offenes Projekt ersetzen?"), isPresented: $confirming, titleVisibility: .visible) {
            Button(tr("Ersetzen"), role: .destructive) { create() }
                .disabled(!model.editingAvailable || updating)
        } message: {
            Text(tr("Dein offenes Projekt bleibt gesichert, du findest es unter Projekte. Die Kalibrierung selbst wird nicht gesichert."))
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
                    HStack {
                        Text(label).accessibilityHidden(true)
                        Spacer(minLength: 8)
                        Picker(label, selection: Binding(get: { if case .integer(let x)? = values[key] { x } else { 0 } },
                                                         set: { values[key] = .integer($0); refresh() })) {
                            let options = field.options ?? []
                            ForEach(options.indices, id: \.self) { Text(options[$0]).tag($0) }
                        }.labelsHidden().lineLimit(1).fixedSize(horizontal: false, vertical: true).padding(.trailing, -12)
                    }
                case "check":
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle(label, isOn: Binding(get: { values[key] == .bool(true) }, set: { values[key] = .bool($0) }))
                        if let tip = field.tooltip, !tip.isEmpty { Text(tip).font(.footnote).foregroundStyle(.secondary) }
                    }
                default:
                    HStack {
                        Text(label)
                        TextField(label, text: Binding(get: { shown(key) },
                                                       set: { values[key] = .string($0.replacingOccurrences(of: ",", with: isList(key) ? "," : ".")) }),
                                  prompt: Text("optional"))
                            .multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation)
                        if let unit = field.unit, !unit.isEmpty { Text(unit).foregroundStyle(.secondary) }
                    }
                }
            }.frame(minHeight: 44).disabled(enabled[key] == false || updating)
        }
    }

    /// Accelerations and speeds are comma separated lists, everything else a single number.
    private func isList(_ key: String) -> Bool { key == "accels" || key == "speeds" }

    private func shown(_ key: String) -> String {
        guard case .string(let text)? = values[key] else { return "" }
        return isList(key) ? text : text.replacingOccurrences(of: ".", with: AppLanguage.current.decimalSeparator)
    }

    /// "1.000" from Orca means one, a German reader takes it for a thousand.
    private func tidy(_ values: [String: JSONValue]) -> [String: JSONValue] {
        var result = values
        for case (let key, .string(var text)) in values where !isList(key) && text.contains(".") && Double(text) != nil {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
            result[key] = .string(text)
        }
        return result
    }

    /// The desktop puts two inputs behind one label, the second one arrives without a label.
    private func title(_ field: CalibrationForm.Field, previous: CalibrationForm.Field?) -> String {
        let trim = CharacterSet(charactersIn: ": ")
        let own = field.label.trimmingCharacters(in: trim)
        if !own.isEmpty { return own }
        return (previous?.label.trimmingCharacters(in: trim)).map { tr("\($0), zweiter Wert") } ?? tr("Wert")
    }

    private func load() async {
        guard form == nil, let engine = model.engine else { return }
        loadError = nil
        do {
            let loaded = try await engine.calibrationForm(kind)
            values = tidy(loaded.initialValues)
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
            else if model.editor.problem == nil { model.editor.problem = tr("Orca hat diese Werte nicht angenommen.") }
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
            values = tidy(result.values)
            enabled = result.enabled
        } catch is CancellationError { return }
        catch {
            guard gen == updateGeneration else { return }
            model.editor.problem = error.localizedDescription
        }
    }
}
#endif
