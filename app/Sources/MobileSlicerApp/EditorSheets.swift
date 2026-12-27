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
            .listColors()
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { CloseButton { dismiss() } } }
            .safeAreaInset(edge: .bottom) {
                if let problem = model.editor.problem {
                    HStack(spacing: 8) {
                        Label(problem, systemImage: "exclamationmark.circle").font(.footnote)
                        Spacer(minLength: 0)
                        Button { model.editor.problem = nil } label: {
                            Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel(tr("Hinweis schließen"))
                    }
                    .padding(.leading, 12).frame(maxWidth: .infinity).background(.background)
                }
            }
        }
        .id(panel)
        .interactiveDismissDisabled(model.editor.busy)
        .presentationDetents([.medium, .large]).sheetColors()
    }

    private var title: String {
        switch panel {
        case .objects: tr("Objekte")
        case .plates: tr("Platten")
        case .more: tr("Werkzeuge")
        case .filaments: tr("Filamente")
        case .legend: tr("Legende")
        case .calibration: tr("Kalibrierung")
        }
    }
}

/// Symbol in the accent colour, text in ink, so that long lists of commands stay readable.
private struct CommandLabel: View {
    let title, icon: String
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        let colors = Palette(scheme: scheme)
        HStack(spacing: 12) {
            Image(systemName: icon).foregroundStyle(colors.accent).frame(width: 26)
            Text(title).foregroundStyle(colors.ink)
            Spacer(minLength: 0)
        }.opacity(enabled ? 1 : 0.4).frame(minHeight: 44).contentShape(Rectangle())
    }
}

@MainActor
private struct EditorMoreView: View {
    let model: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var delete = false

    var body: some View {
        List {
            Section(tr("Projekt")) {
                command(tr("Projekt sichern (3MF)"), "square.and.arrow.down") { dismiss(); await model.saveProject() }
                    .disabled(model.project?.objects.isEmpty != false)
                Button { model.editor.panel = .filaments } label: { CommandLabel(title: tr("Filamente"), icon: "paintpalette") }
                Button { model.editor.panel = .objects } label: { CommandLabel(title: tr("Objekte"), icon: "list.bullet") }
                Button { model.editor.panel = .plates } label: { CommandLabel(title: tr("Platten"), icon: "square.stack") }
                Button { model.editor.panel = .calibration } label: { CommandLabel(title: tr("Kalibrierung"), icon: "slider.horizontal.3") }
                command(tr("Rückgängig"), "arrow.uturn.backward") { await model.editProject { try await $0.undo() } }
                    .disabled(model.project?.canUndo != true)
                command(tr("Wiederholen"), "arrow.uturn.forward") { await model.editProject { try await $0.redo() } }
                    .disabled(model.project?.canRedo != true)
                command(tr("Automatisch anordnen"), "square.grid.2x2") {
                    let plate = model.project?.currentPlate ?? 0
                    if await model.editProject({ try await $0.arrange(plate: plate) }) { dismiss() }
                }
                command(tr("Automatisch ausrichten"), "rotate.right") { if await model.editProject({ try await $0.orient() }) { dismiss() } }
            }
            if model.editTarget != nil {
                Section(tr("Objekt")) {
                    command(tr("Auf Fläche ablegen"), "square.on.square") { dismiss(); await model.openEditorGizmo(.lay) }
                    command(tr("Schneiden"), "scissors") { dismiss(); await model.openEditorGizmo(.cut) }
                    Menu {
                        ForEach(PaintKind.allCases) { kind in
                            Button(kind.title) { dismiss(); Task { await model.openPainter(kind) } }
                        }
                    } label: { CommandLabel(title: tr("Malen"), icon: "paintbrush") }
                    Menu {
                        ForEach(TransformAxis.allCases, id: \.self) { axis in
                            Button(axis.title) {
                                Task {
                                    guard let current = model.editTarget else { return }
                                    if await model.editProject({ try await $0.mirror(current, axis: axis) }) { dismiss() }
                                }
                            }
                        }
                    } label: { CommandLabel(title: tr("Spiegeln"), icon: "arrow.left.and.right") }
                    command(tr("Duplizieren"), "plus.square.on.square") { if await model.editProject({ try await $0.duplicateSelection() }) { dismiss() } }
                    command(tr("In Teile aufteilen"), "puzzlepiece") {
                        guard let current = model.editTarget else { return }
                        if await model.editProject({ try await $0.split(current, asParts: true) }) { dismiss() }
                    }
                    command(tr("In Objekte aufteilen"), "cube") {
                        guard let current = model.editTarget else { return }
                        if await model.editProject({ try await $0.split(current, asParts: false) }) { dismiss() }
                    }
                    Button(role: .destructive) { delete = true } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "trash").frame(width: 26)
                            Text(tr("Löschen"))
                        }.foregroundStyle(.red).frame(minHeight: 44)
                    }
                }
            }
        }.disabled(!model.editingAvailable)
        .confirmationDialog(tr("Auswahl löschen?"), isPresented: $delete, titleVisibility: .visible) {
            Button(tr("Löschen"), role: .destructive) { Task { if await model.editProject({ try await $0.deleteSelection() }) { dismiss() } } }
        }
    }

    private func command(_ title: String, _ icon: String, action: @escaping @MainActor () async -> Void) -> some View {
        Button { Task { await action() } } label: { CommandLabel(title: title, icon: icon) }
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
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        List {
            if let presets {
                Section(tr("Filamentplätze")) {
                    Picker(tr("Platz"), selection: $slot) {
                        ForEach(presets.filaments.indices, id: \.self) { index in
                            Text("\(index+1) · \(presets.filaments[index].label)").tag(index)
                        }
                    }.frame(minHeight: 44)
                    Button(tr("Filamentplatz anlegen")) { Task { await mutate { try await $0.addFilament() } } }.frame(minHeight: 44)
                }
                if presets.filaments.indices.contains(slot), presets.filaments[slot].mixed != true {
                    Section(tr("Farbe und Profil")) {
                        ColorPicker(tr("Farbe"), selection: $color, supportsOpacity: false).frame(minHeight: 44)
                        Button(tr("Farbe übernehmen")) {
                            guard let code = hex(color) else { model.editor.problem = tr("Die Farbe konnte nicht gelesen werden."); return }
                            let index = slot
                            Task { await mutate { try await $0.setFilamentColor(code, slot: index) } }
                        }.frame(minHeight: 44)
                        TextField(tr("Profil suchen"), text: $profileSearch).frame(minHeight: 44)
                        ForEach(profiles.filter { profileSearch.isEmpty || $0.label.localizedStandardContains(profileSearch) }, id: \.name) { p in
                            Button {
                                let index = slot
                                Task { await mutate { try await $0.selectPreset(.filament, name: p.name, slot: index) } }
                            } label: {
                                HStack {
                                    Text(p.label)
                                    Spacer()
                                    if p.name == presets.filaments[slot].name { Image(systemName: "checkmark") }
                                }.foregroundStyle(Palette(scheme: scheme).ink).frame(minHeight: 44).contentShape(Rectangle())
                            }
                        }
                    }
                }
                if let target = model.editTarget {
                    Section(target.vol >= 0 ? tr("Ausgewähltes Teil") : tr("Ausgewähltes Objekt")) {
                        Button(tr("Filament \(slot+1) zuweisen")) {
                            let number = slot + 1
                            Task { await model.editProject { try await $0.assignFilament(number, to: target) } }
                        }.frame(minHeight: 44).disabled(!presets.filaments.indices.contains(slot))
                        if target.vol >= 0 {
                            Button(tr("Filament vom Objekt erben")) {
                                Task { await model.editProject { try await $0.assignFilament(0, to: target) } }
                            }.frame(minHeight: 44)
                        }
                    }
                }
            } else if busy { ProgressView(tr("Filamente werden geladen …")) }
            else { Button(tr("Filamente laden")) { Task { await load() } } }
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
