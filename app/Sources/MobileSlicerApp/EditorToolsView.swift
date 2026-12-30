#if os(iOS)
import SwiftUI
import EngineClient

@MainActor
struct EditorToolsView: View {
    let model: Workspace
    var vertical = false

    var body: some View {
        let buttons = Group {
            if model.editTarget != nil {
                tool(tr("Bewegen"), "arrow.up.and.down.and.arrow.left.and.right") { await model.beginTransform(.move) }
                tool(tr("Drehen"), "rotate.right") { await model.beginTransform(.rotate) }
                tool(tr("Skalieren"), "arrow.up.left.and.arrow.down.right") { await model.beginTransform(.scale) }
                entry(tr("Hinzufügen"), "plus") { model.editor.panel = .add }
                tool(tr("Ablegen"), "square.on.square") { await model.openEditorGizmo(.lay) }
                tool(tr("Schneiden"), "scissors") { await model.openEditorGizmo(.cut) }
                Menu {
                    ForEach(PaintKind.allCases) { kind in
                        Button { Task { await model.openPainter(kind) } } label: { Label(kind.title, systemImage: kind.symbol) }
                    }
                } label: { toolLabel(tr("Malen"), "paintbrush") }.accessibilityLabel(tr("Malen"))
            } else {
                entry(tr("Hinzufügen"), "plus") { model.editor.panel = .add }
                tool(tr("Anordnen"), "square.grid.2x2") {
                    let plate = model.project?.currentPlate ?? 0
                    await model.editProject { try await $0.arrange(plate: plate) }
                }
                tool(tr("Ausrichten"), "rotate.right") { await model.editProject { try await $0.orient() } }
                entry(tr("Platten"), "square.stack") { model.editor.panel = .plates }
                entry(tr("Objekte"), "list.bullet") { model.editor.panel = .objects }
            }
            entry(tr("Mehr"), "ellipsis") { model.editor.panel = .more }
        }
        Group {
            if vertical {
                ScrollView {
                    VStack(spacing: 0) { buttons }
                }.frame(width: 55)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) { buttons }
                    HStack(spacing: 0) {
                        if model.editTarget != nil {
                            tool(tr("Bewegen"), "arrow.up.and.down.and.arrow.left.and.right") { await model.beginTransform(.move) }
                            tool(tr("Drehen"), "rotate.right") { await model.beginTransform(.rotate) }
                            tool(tr("Skalieren"), "arrow.up.left.and.arrow.down.right") { await model.beginTransform(.scale) }
                            entry(tr("Hinzufügen"), "plus") { model.editor.panel = .add }
                            entry(tr("Mehr"), "ellipsis") { model.editor.panel = .more }
                        } else {
                            entry(tr("Hinzufügen"), "plus") { model.editor.panel = .add }
                            entry(tr("Platten"), "square.stack") { model.editor.panel = .plates }
                            entry(tr("Objekte"), "list.bullet") { model.editor.panel = .objects }
                            entry(tr("Mehr"), "ellipsis") { model.editor.panel = .more }
                        }
                    }
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!model.editingAvailable)
    }

    private func tool(_ title: String, _ symbol: String, action: @escaping @MainActor () async -> Void) -> some View {
        entry(title, symbol) { Task { await action() } }
    }

    private func entry(_ title: String, _ symbol: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(action: action) { toolLabel(title, symbol) }.accessibilityLabel(title)
    }

    private func toolLabel(_ title: String, _ symbol: String) -> some View {
        VStack(spacing: 3) {
            // Symbols differ in height. A fixed box keeps all titles on one line.
            Image(systemName: symbol).font(.system(size: 17)).frame(height: 22)
            if !vertical { Text(title).font(.system(size: 11)).lineLimit(1).minimumScaleFactor(0.85) }
        }
        .padding(.horizontal, vertical ? 0 : 2)
        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 48)
        .contentShape(Rectangle())
    }
}

@MainActor
struct EditorInspector: View {
    let model: Workspace
    @FocusState private var fieldFocused: Bool

    var body: some View {
        @Bindable var editor = model.editor
        VStack(alignment: .leading, spacing: 6) {
            if let draft = editor.transform {
                let name: String = switch draft.tool { case .move: tr("Bewegen"); case .rotate: tr("Drehen"); case .scale: tr("Skalieren") }
                let unit: String = switch draft.tool { case .move: "mm"; case .rotate: "°"; case .scale: draft.millimetres ? "mm" : "%" }
                Text(name).font(.headline)
                Text(draft.tool == .scale ? tr("Zieh an den Pfeilen für eine Achse, an den Würfeln für alle zugleich.") : tr("Zieh an den farbigen Griffen oder gib Werte ein."))
                    .font(.footnote).foregroundStyle(.secondary)
                Picker(tr("Achse"), selection: Binding(get: { draft.axis }, set: { editor.transform?.axis = $0 })) {
                    ForEach(TransformAxis.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).frame(minHeight: 44)
                HStack(spacing: 8) { TextField(tr("Wert in \(unit)"), text: Binding(
                    get: {
                        guard draft.fields.indices.contains(draft.axis.rawValue) else { return "" }
                        return editor.transform?.fields[draft.axis.rawValue] ?? ""
                    },
                    set: {
                        guard editor.transform?.fields.indices.contains(draft.axis.rawValue) == true else { return }
                        editor.transform?.fields[draft.axis.rawValue] = $0
                        editor.transform?.editedAxis = draft.axis
                    }
                )).textFieldStyle(.roundedBorder).keyboardType(.numbersAndPunctuation)
                    .focused($fieldFocused).submitLabel(.done)
                    .onSubmit { fieldFocused = false; Task { await model.finishTransform() } }
                    .frame(minHeight: 44).accessibilityLabel(tr("Achse \(draft.axis.title) in \(unit)"))
                    if draft.tool == .scale, draft.size != nil {
                        Picker(tr("Einheit"), selection: Binding(get: { draft.millimetres }, set: { model.setScaleUnit(millimetres: $0) })) {
                            Text("%").tag(false)
                            Text("mm").tag(true)
                        }.pickerStyle(.segmented).frame(width: 110)
                    } else {
                        Text(unit).foregroundStyle(.secondary).frame(minWidth: 26, alignment: .leading)
                    }
                }
                if draft.tool == .scale {
                    Toggle(tr("Proportionen sperren"), isOn: Binding(get: { draft.locked }, set: { editor.transform?.locked = $0 }))
                        .frame(minHeight: 44)
                }
                HStack {
                    Button(tr("Abbrechen")) { fieldFocused = false; Task { await model.cancelTransform() } }.buttonStyle(.bordered)
                    Spacer()
                    Button(tr("Fertig")) { fieldFocused = false; Task { await model.finishTransform() } }.prominentButton()
                }.frame(minHeight: 44)
            } else if let kind = editor.paintKind, let state = editor.paint {
                PaintInspector(model: model, kind: kind, state: state)
            } else if editor.gizmo == .lay {
                Text(tr("Fläche zum Ablegen antippen")).font(.headline)
                Button(tr("Abbrechen")) { Task { await model.closeEditorGizmo() } }.buttonStyle(.bordered).frame(minHeight: 44)
            } else if editor.gizmo == .cut {
                Text(tr("Schneiden")).font(.headline)
                HStack(spacing: 8) { TextField(tr("Schnitthöhe in mm"), text: $editor.cutHeight).textFieldStyle(.roundedBorder)
                    .keyboardType(.numbersAndPunctuation).focused($fieldFocused).submitLabel(.done)
                    .onSubmit { fieldFocused = false }
                    .frame(minHeight: 44)
                    Text("mm").foregroundStyle(.secondary)
                }
                if let min = editor.cutPlane?.minZ, let max = editor.cutPlane?.maxZ {
                    Text(tr("\(min.formatted(.number.locale(AppLanguage.current.locale))) bis \(max.formatted(.number.locale(AppLanguage.current.locale))) mm")).font(.footnote)
                }
                Toggle(tr("Oben behalten"), isOn: $editor.keepUpper).frame(minHeight: 44)
                Toggle(tr("Unten behalten"), isOn: $editor.keepLower).frame(minHeight: 44)
                Toggle(tr("Als Teile behalten"), isOn: $editor.cutAsParts).frame(minHeight: 44)
                    .disabled(!editor.keepUpper || !editor.keepLower)
                HStack {
                    Button(tr("Abbrechen")) { fieldFocused = false; Task { await model.closeEditorGizmo() } }.buttonStyle(.bordered)
                    Spacer()
                    Button(tr("Schneiden")) { fieldFocused = false; Task { await model.finishCut() } }.prominentButton()
                        .disabled(editor.cutPlane?.valid != true || (!editor.keepUpper && !editor.keepLower))
                }.frame(minHeight: 44)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(editor.busy)
    }
}

@MainActor
struct EditorObjectList: View {
    let model: Workspace
    var selected: (() -> Void)? = nil
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        List {
            if let project = model.project, !project.objects.isEmpty {
                ForEach(project.objects.indices, id: \.self) { index in
                    let object = project.objects[index]
                    Section {
                        row(object.name, selection: Selection(object: index), icon: "cube")
                        if object.instances.count > 1 {
                            ForEach(object.instances.indices, id: \.self) { instance in
                                row(tr("Instanz \(instance + 1)"), selection: Selection(object: index, instance: instance),
                                    icon: "square.on.square")
                            }
                        }
                        if object.volumes.count > 1 {
                            ForEach(object.volumes.indices, id: \.self) { part in
                                row(object.volumes[part].name, detail: object.volumes[part].kind.flatMap { $0 == .part ? nil : $0.title },
                                    selection: Selection(object: index, instance: instanceIndex(object, plate: project.currentPlate), volume: part),
                                    icon: object.volumes[part].kind?.symbol ?? "puzzlepiece")
                            }
                        }
                    }
                }
            } else {
                Text(tr("Keine Objekte vorhanden")).foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped).listSectionSpacing(.compact).listColors()
        .disabled(!model.editingAvailable || model.editor.transform != nil || model.editor.gizmo != .none)
    }

    private func instanceIndex(_ object: Project.Object, plate: Int) -> Int {
        object.instances.firstIndex { $0.plate == plate } ?? 0
    }

    private func row(_ name: String, detail: String? = nil, selection: Selection, icon: String) -> some View {
        let active = model.project?.selection.contains { item in
            item == selection || (selection.inst < 0 && selection.vol < 0 && selection.obj == item.obj)
        } == true
        return Button {
            Task {
                guard let project = model.project, project.objects.indices.contains(selection.obj) else { return }
                model.editor.problem = nil
                await model.selectEditorItem(selection)
                if model.editor.problem == nil { selected?() }
            }
        } label: {
            HStack {
                Image(systemName: icon).foregroundStyle(Palette(scheme: scheme).accent).frame(width: 26).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name.isEmpty ? tr("Ohne Namen") : name).foregroundStyle(Palette(scheme: scheme).ink)
                    if let detail { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                }
                Spacer()
                if active { Image(systemName: "checkmark") }
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

@MainActor
struct EditorPlateList: View {
    let model: Workspace
    @Environment(\.colorScheme) private var scheme
    @State private var renameIndex: Int?
    @State private var name = ""
    @State private var deleteIndex: Int?

    var body: some View {
        List {
            if let project = model.project {
                ForEach(project.plates.indices, id: \.self) { index in
                    let plate = project.plates[index]
                    let active = project.currentPlate == index
                    let colors = Palette(scheme: scheme)
                    let name = plate.name.isEmpty ? tr("Platte \(index + 1)") : plate.name
                    HStack {
                        Button {
                            Task { await model.editProject(changed: false) { try await $0.selectPlate(index) } }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: active ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(active ? colors.accent : colors.secondary)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(name).fontWeight(active ? .semibold : .regular).foregroundStyle(colors.ink)
                                    Text(status(project, index)).font(.footnote).foregroundStyle(colors.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                                if plate.locked {
                                    Image(systemName: "lock.fill").foregroundStyle(colors.secondary)
                                        .accessibilityLabel(tr("Gesperrt"))
                                }
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                        Menu {
                            Button(tr("Umbenennen")) { self.name = plate.name; renameIndex = index }
                            Button(plate.locked ? tr("Platte entsperren") : tr("Platte sperren")) {
                                Task { await model.updatePlate(index, locked: !plate.locked) }
                            }
                            Button(tr("Löschen"), role: .destructive) { deleteIndex = index }
                                .disabled(project.plates.count <= 1)
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel(tr("Plattenaktionen") + ", " + name)
                    }
                    .listRowBackground(active ? colors.soft : colors.surface)
                }
                Button { Task { await model.editProject { try await $0.addPlate() } } } label: {
                    Label(tr("Platte anlegen"), systemImage: "plus").frame(minHeight: 44)
                }
            }
        }
        .disabled(!model.editingAvailable)
        .alert(tr("Platte umbenennen"), isPresented: Binding(get: { renameIndex != nil }, set: { if !$0 { renameIndex = nil } })) {
            TextField("Name", text: $name)
            Button(tr("Abbrechen"), role: .cancel) { renameIndex = nil }
            Button(tr("Speichern")) {
                let index = renameIndex
                renameIndex = nil
                let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                // Re-check emptiness because iOS 17 alerts do not reliably enforce .disabled on actions.
                guard let index, !title.isEmpty, let project = model.project, project.plates.indices.contains(index) else { return }
                Task { await model.updatePlate(index, name: title) }
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog(tr("Platte löschen?"), isPresented: Binding(
            get: { deleteIndex != nil }, set: { if !$0 { deleteIndex = nil } }
        ), titleVisibility: .visible) {
            Button(tr("Platte und ihre Instanzen löschen"), role: .destructive) {
                let index = deleteIndex
                deleteIndex = nil
                guard let index, let project = model.project, project.plates.count > 1,
                      project.plates.indices.contains(index) else { return }
                Task { await model.editProject { try await $0.deletePlate(index) } }
            }
        }
    }

    private func status(_ project: Project, _ index: Int) -> String {
        let plate = project.plates[index]
        let count = plate.count == 1 ? tr("1 Instanz") : tr("\(plate.count) Instanzen")
        let detail: String
        if plate.outside {
            detail = tr("Außerhalb der Druckfläche")
        } else if model.slicing {
            detail = index == project.currentPlate ? tr("Slicen …") : ""
        } else if model.editor.slices.hasToolpaths(on: index, in: project) {
            detail = tr("Vorschau bereit")
        } else if plate.count == 0 {
            return tr("Leer")
        } else {
            detail = tr("Noch zu slicen")
        }
        return [plate.count == 0 ? "" : count, detail].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
#endif
