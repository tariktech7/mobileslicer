#if os(iOS)
import SwiftUI
import UIKit
import EngineClient

@MainActor
struct EditorSheetView: View {
    let model: Workspace
    let panel: EditorSheet
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Group {
                switch panel {
                case .objects: EditorObjectList(model: model) { dismiss() }
                case .plates: EditorPlateList(model: model)
                case .more: EditorMoreView(model: model)
                case .filaments: EditorFilamentsView(model: model)
                case .legend: ToolpathLegendView(model: model)
                case .calibration: CalibrationList(model: model) { dismiss() }
                }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Schließen") { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                if let problem = model.editor.problem {
                    HStack(spacing: 8) {
                        Label(problem, systemImage: "exclamationmark.circle").font(.footnote)
                        Spacer(minLength: 0)
                        Button { model.editor.problem = nil } label: {
                            Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel("Hinweis schließen")
                    }
                    .padding(.leading, 12).frame(maxWidth: .infinity).background(.background)
                }
            }
        }
        .id(panel)
        .interactiveDismissDisabled(model.editor.busy)
        .presentationDetents([.medium, .large])
    }

    private var title: String {
        switch panel {
        case .objects: "Objekte"
        case .plates: "Platten"
        case .more: "Werkzeuge"
        case .filaments: "Filamente"
        case .legend: "Legende"
        case .calibration: "Kalibrierung"
        }
    }
}

@MainActor
private struct EditorMoreView: View {
    let model: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var delete = false

    var body: some View {
        List {
            Section("Projekt") {
                command("Projekt sichern (3MF)") { dismiss(); await model.saveProject() }
                    .disabled(model.project?.objects.isEmpty != false)
                Button("Filamente") { model.editor.panel = .filaments }.frame(minHeight: 44)
                Button("Objekte") { model.editor.panel = .objects }.frame(minHeight: 44)
                Button("Platten") { model.editor.panel = .plates }.frame(minHeight: 44)
                Button("Kalibrierung") { model.editor.panel = .calibration }.frame(minHeight: 44)
                command("Rückgängig") { await model.editProject { try await $0.undo() } }
                    .disabled(model.project?.canUndo != true)
                command("Wiederholen") { await model.editProject { try await $0.redo() } }
                    .disabled(model.project?.canRedo != true)
                command("Automatisch anordnen") {
                    let plate = model.project?.currentPlate ?? 0
                    if await model.editProject({ try await $0.arrange(plate: plate) }) { dismiss() }
                }
                command("Automatisch ausrichten") { if await model.editProject({ try await $0.orient() }) { dismiss() } }
            }
            if model.editTarget != nil {
                Section("Objekt") {
                    command("Auf Fläche ablegen") { dismiss(); await model.openEditorGizmo(.lay) }
                    command("Schneiden") { dismiss(); await model.openEditorGizmo(.cut) }
                    Menu("Malen") {
                        ForEach(PaintKind.allCases) { kind in
                            Button(kind.title) { dismiss(); Task { await model.openPainter(kind) } }
                        }
                    }.frame(minHeight: 44)
                    Menu("Spiegeln") {
                        ForEach(TransformAxis.allCases, id: \.self) { axis in
                            Button(axis.title) {
                                Task {
                                    guard let current = model.editTarget else { return }
                                    if await model.editProject({ try await $0.mirror(current, axis: axis) }) { dismiss() }
                                }
                            }
                        }
                    }.frame(minHeight: 44)
                    command("Duplizieren") { if await model.editProject({ try await $0.duplicateSelection() }) { dismiss() } }
                    command("In Teile aufteilen") {
                        guard let current = model.editTarget else { return }
                        if await model.editProject({ try await $0.split(current, asParts: true) }) { dismiss() }
                    }
                    command("In Objekte aufteilen") {
                        guard let current = model.editTarget else { return }
                        if await model.editProject({ try await $0.split(current, asParts: false) }) { dismiss() }
                    }
                    Button("Löschen", role: .destructive) { delete = true }.frame(minHeight: 44)
                }
            }
        }.disabled(!model.editingAvailable)
        .confirmationDialog("Auswahl löschen?", isPresented: $delete, titleVisibility: .visible) {
            Button("Löschen", role: .destructive) { Task { if await model.editProject({ try await $0.deleteSelection() }) { dismiss() } } }
        }
    }

    private func command(_ title: String, action: @escaping @MainActor () async -> Void) -> some View {
        Button(title) { Task { await action() } }.frame(minHeight: 44)
    }
}

@MainActor
private struct EditorFilamentsView: View {
    let model: Workspace
    @State private var presets: Presets?
    @State private var profiles: [Preset] = []
    @State private var slot = 0
    @State private var color = Color.clear
    @State private var busy = false
    @State private var profileSearch = ""

    var body: some View {
        List {
            if let presets {
                Section("Filamentplätze") {
                    Picker("Platz", selection: $slot) {
                        ForEach(presets.filaments.indices, id: \.self) { index in
                            Text("\(index+1) · \(presets.filaments[index].label)").tag(index)
                        }
                    }.frame(minHeight: 44)
                    Button("Filamentplatz anlegen") { Task { await mutate { try await $0.addFilament() } } }.frame(minHeight: 44)
                }
                if presets.filaments.indices.contains(slot), presets.filaments[slot].mixed != true {
                    Section("Farbe und Profil") {
                        ColorPicker("Farbe", selection: $color, supportsOpacity: false).frame(minHeight: 44)
                        Button("Farbe übernehmen") {
                            guard let code = hex(color) else { model.editor.problem = "Die Farbe konnte nicht gelesen werden."; return }
                            let index = slot
                            Task { await mutate { try await $0.setFilamentColor(code, slot: index) } }
                        }.frame(minHeight: 44)
                        TextField("Profil suchen", text: $profileSearch).frame(minHeight: 44)
                        ForEach(profiles.filter { profileSearch.isEmpty || $0.label.localizedStandardContains(profileSearch) }, id: \.name) { p in
                            Button(p.label) {
                                let index = slot
                                Task { await mutate { try await $0.selectPreset(.filament, name: p.name, slot: index) } }
                            }.frame(minHeight: 44)
                        }
                    }
                }
                if let target = model.editTarget {
                    Section(target.vol >= 0 ? "Ausgewähltes Teil" : "Ausgewähltes Objekt") {
                        Button("Filament \(slot+1) zuweisen") {
                            let number = slot + 1
                            Task { await model.editProject { try await $0.assignFilament(number, to: target) } }
                        }.frame(minHeight: 44).disabled(!presets.filaments.indices.contains(slot))
                        if target.vol >= 0 {
                            Button("Filament vom Objekt erben") {
                                Task { await model.editProject { try await $0.assignFilament(0, to: target) } }
                            }.frame(minHeight: 44)
                        }
                    }
                }
            } else if busy { ProgressView("Filamente werden geladen …") }
            else { Button("Filamente laden") { Task { await load() } } }
        }
        .scrollDismissesKeyboard(.interactively)
        .disabled(busy || model.editor.busy)
        .task { await load() }
        .onChange(of: slot) { _, _ in updateColor() }
        .interactiveDismissDisabled(busy)
    }

    private func load() async {
        guard let engine = model.engine else { return }
        busy = true
        model.editor.problem = nil
        defer { busy = false }
        do {
            let loaded = try await engine.presets()
            let available = try await engine.listPresets(.filament)
            presets = loaded
            profiles = available
            if !loaded.filaments.indices.contains(slot) { slot = 0 }
            updateColor()
        } catch { model.editor.problem = error.localizedDescription }
    }

    private func mutate(_ operation: @MainActor (EngineClient) async throws -> Presets) async {
        guard !busy, model.editingAvailable, let engine = model.engine else { return }
        model.editor.busy = true
        model.editor.problem = nil
        defer { model.editor.busy = false }
        do {
            let result = try await operation(engine)
            guard result.canceled != true else { return }
            presets = result
            if !result.filaments.indices.contains(slot) { slot = 0 }
            updateColor()
            model.invalidateEditorPreview()
            let updated = try await engine.project()
            model.acceptEdit(updated, changed: true)
            model.settings.projectChanged()
        } catch { model.editor.problem = error.localizedDescription }
    }

    private func updateColor() {
        guard let presets, presets.filaments.indices.contains(slot) else { color = .clear; return }
        color = Color(filamentHex: presets.filaments[slot].color) ?? .clear
    }

    private func hex(_ color: Color) -> String? {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha), alpha > 0 else { return nil }
        let bytes = [red, green, blue].map { Int((min(1, max(0, $0)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", bytes[0], bytes[1], bytes[2])
    }
}
#endif
