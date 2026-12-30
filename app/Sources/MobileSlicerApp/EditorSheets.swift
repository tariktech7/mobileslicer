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
                case .add: EditorAddView(model: model)
                case .objects: EditorObjectList(model: model) { dismiss() }
                case .plates: EditorPlateList(model: model)
                case .more: EditorMoreView(model: model)
                case .filaments: EditorFilamentsView(model: model)
                case .legend: ToolpathLegendView(model: model)
                case .colorView: ColorViewList(model: model) { dismiss() }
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
        case .add: tr("Hinzufügen")
        case .objects: tr("Objekte")
        case .plates: tr("Platten")
        case .more: tr("Werkzeuge")
        case .filaments: tr("Filamente")
        case .legend: tr("Legende")
        case .colorView: tr("Farbansicht")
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

extension PartKind {
    var title: String {
        switch self {
        case .part: tr("Teil")
        case .negative: tr("Negativteil")
        case .modifier: tr("Modifikator")
        case .supportBlocker: tr("Stützen verhindern")
        case .supportEnforcer: tr("Stützen erzwingen")
        }
    }

    var symbol: String {
        switch self {
        case .part: "puzzlepiece"
        case .negative: "minus.circle"
        case .modifier: "slider.horizontal.3"
        case .supportBlocker: "nosign"
        case .supportEnforcer: "checkmark.shield"
        }
    }

    var explanation: String {
        switch self {
        case .part: tr("Wird mit dem Objekt zusammen gedruckt.")
        case .negative: tr("Schneidet seine Form aus dem Objekt heraus.")
        case .modifier: tr("Gibt dem Bereich eigene Einstellungen. Wähle ihn danach in den Einstellungen unter „Global“ aus.")
        case .supportBlocker: tr("In diesem Bereich entstehen keine Stützen.")
        case .supportEnforcer: tr("In diesem Bereich entstehen immer Stützen.")
        }
    }
}

extension PrimitiveShape {
    var title: String {
        switch self {
        case .cube: tr("Würfel")
        case .cylinder: tr("Zylinder")
        case .sphere: tr("Kugel")
        case .cone: tr("Kegel")
        case .disc: tr("Scheibe")
        case .torus: tr("Ring")
        }
    }

    var symbol: String {
        switch self {
        case .cube: "cube"
        case .cylinder: "cylinder"
        case .sphere: "circle.fill"
        case .cone: "cone"
        case .disc: "circle"
        case .torus: "circle.circle"
        }
    }
}

extension Workspace {
    /// The selected part, nil when a whole object is selected.
    func part(_ target: Selection) -> Project.Object.Volume? {
        guard let project, project.objects.indices.contains(target.obj),
              project.objects[target.obj].volumes.indices.contains(target.vol) else { return nil }
        return project.objects[target.obj].volumes[target.vol]
    }
}

/// Shapes and files, as a new object or as a part of the selected one.
@MainActor
private struct EditorAddView: View {
    let model: Workspace
    /// nil adds a new object.
    @State private var kind: PartKind?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let colors = Palette(scheme: scheme)
        List {
            if let target = model.editTarget, let object = model.project?.objects[target.obj] {
                Section {
                    Picker(tr("Hinzufügen als"), selection: $kind) {
                        Text(tr("Neues Objekt")).tag(PartKind?.none)
                        ForEach(PartKind.allCases) { Text($0.title).tag(PartKind?.some($0)) }
                    }.frame(minHeight: 44)
                } footer: {
                    if let kind { Text(kind.explanation + "\n" + tr("Gehört zu „\(object.name)“ und erscheint daneben. Zieh es an die richtige Stelle, die Höhe änderst du mit „Bewegen“.")) }
                }
            }
            Section(tr("Form")) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                    ForEach(PrimitiveShape.allCases) { shape in
                        Button { Task { await model.addShape(shape, as: kind) } } label: {
                            VStack(spacing: 6) {
                                Image(systemName: shape.symbol).font(.system(size: 26)).foregroundStyle(colors.accent).frame(height: 32)
                                Text(shape.title).font(.subheadline).foregroundStyle(colors.ink).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .frame(maxWidth: .infinity, minHeight: 80)
                            .background(colors.control, in: RoundedRectangle(cornerRadius: 12))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }.padding(.vertical, 6)
            }
            Section(tr("Datei")) {
                Button { Task { await model.chooseFile(as: kind) } } label: {
                    CommandLabel(title: kind == nil ? tr("Datei importieren") : tr("Eigene Datei als Teil laden"), icon: "square.and.arrow.down")
                }
            }
        }
        .disabled(!model.editingAvailable)
        // With an object selected the shape is usually meant for it.
        .onAppear { kind = model.editTarget == nil ? nil : .negative }
    }
}

@MainActor
private struct EditorMoreView: View {
    let model: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var delete = false
    private struct RangeTarget: Hashable { let obj: Int; let document: UUID }
    private struct CopyTarget: Hashable { let selection: Selection; let plate: Int; let document: UUID }

    var body: some View {
        List {
            if let project = model.project, !project.onlyGcode, model.editTarget != nil, let selected = project.selection.first {
                Section(project.objects[selected.obj].name) {
                    NavigationLink(value: CopyTarget(selection: selected, plate: project.currentPlate, document: model.syncDocumentID)) {
                        CommandLabel(title: tr("Duplizieren"), icon: "plus.square.on.square")
                    }
                    NavigationLink(value: RangeTarget(obj: selected.obj, document: model.syncDocumentID)) {
                        CommandLabel(title: tr("Höhenbereiche"), icon: "square.3.layers.3d")
                    }
                }
            }
            Section(tr("Projekt")) {
                Button { model.editor.panel = .add } label: { CommandLabel(title: tr("Form oder Teil hinzufügen"), icon: "plus") }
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
                                    let whole = model.editsWholeObject
                                    if await model.editProject({ try await $0.mirror(current, axis: axis, whole: whole) }) { dismiss() }
                                }
                            }
                        }
                    } label: { CommandLabel(title: tr("Spiegeln"), icon: "arrow.left.and.right") }
                    if let target = model.editTarget, let part = model.part(target) {
                        Menu {
                            ForEach(PartKind.allCases) { kind in
                                Button {
                                    Task { if await model.editProject({ try await $0.changeKind(of: target, to: kind) }) { dismiss() } }
                                } label: { Label(kind.title, systemImage: part.kind == kind ? "checkmark" : kind.symbol) }
                            }
                        } label: { CommandLabel(title: tr("Art des Teils ändern"), icon: "arrow.triangle.2.circlepath") }
                    }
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
        .navigationDestination(for: RangeTarget.self) { target in
            HeightRangeList(model: model, object: target.obj, document: target.document).id(target)
        }
        .navigationDestination(for: CopyTarget.self) { target in
            if let project = model.project, model.syncDocumentID == target.document,
               project.currentPlate == target.plate, project.selection == [target.selection] {
                CopySelectionView(model: model, project: project, item: target.selection) { dismiss() }
            } else {
                Text(tr("Die Objektauswahl hat sich geändert."))
            }
        }
        .confirmationDialog(tr("Auswahl löschen?"), isPresented: $delete, titleVisibility: .visible) {
            Button(tr("Löschen"), role: .destructive) { Task { if await model.editProject({ try await $0.deleteSelection() }) { dismiss() } } }
        }
    }

    private func command(_ title: String, _ icon: String, action: @escaping @MainActor () async -> Void) -> some View {
        Button { Task { await action() } } label: { CommandLabel(title: title, icon: icon) }
    }
}

@MainActor
private struct CopySelectionView: View {
    let model: Workspace
    let project: Project
    let item: Selection
    let done: () -> Void
    @State private var total = 2

    var body: some View {
        List {
            if let problem = project.duplicationProblem {
                Label(problem, systemImage: "exclamationmark.circle")
            } else {
                let object = project.objects[item.obj]
                Section {
                    if item.vol >= 0 {
                        LabeledContent(tr("Teil"), value: object.volumes[item.vol].name)
                    } else {
                        LabeledContent(tr("Objekt"), value: object.name)
                    }
                    if item.inst >= 0 && item.vol < 0 && object.instances.count > 1 {
                        Text(tr("Instanz \(item.inst + 1)"))
                    }
                    Picker(tr("Gesamtzahl inkl. Original"), selection: $total) {
                        ForEach(EngineClient.duplicationTotals, id: \.self) { Text(String($0)).tag($0) }
                    }.pickerStyle(.menu).frame(minHeight: 44)
                    Stepper(value: $total, in: EngineClient.duplicationTotals) {
                        Text(total == 2 ? tr("1 Original + 1 Kopie") : tr("1 Original + \(total - 1) Kopien"))
                            .monospacedDigit()
                    }.frame(minHeight: 44)
                } footer: {
                    if item.vol >= 0 {
                        Text(tr("Die Kopien gehören zum selben Objekt und erscheinen in jeder Instanz."))
                    } else if item.inst < 0 && object.instances.count > 1 {
                        Text(tr("Jedes Objekt enthält \(object.instances.count) Instanzen. Insgesamt entstehen \(total * object.instances.count) Instanzen."))
                    } else {
                        Text(tr("Prüfe danach die Abstände. Unter „Mehr“ kannst du die Platte automatisch anordnen."))
                    }
                }
                Button {
                    let count = total
                    Task {
                        guard await model.editProject({ try await $0.duplicateSelection(total: count, in: project) }) else { return }
                        if model.project?.copiesNeedReview(from: project) == true {
                            model.editor.problem = tr("Die Kopien passen nicht an ihre Positionen. Prüfe die Platte und ordne sie neu an oder mache den Schritt rückgängig.")
                        }
                        done()
                    }
                } label: {
                    Text(total == 2 ? tr("1 Kopie erstellen") : tr("\(total - 1) Kopien erstellen"))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .prominentButton().listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
        }
        .listColors()
        .navigationTitle(tr("Duplizieren"))
        .disabled(!model.editingAvailable)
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
