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
                tool("Bewegen", "arrow.up.and.down.and.arrow.left.and.right") { await model.beginTransform(.move) }
                tool("Drehen", "rotate.right") { await model.beginTransform(.rotate) }
                tool("Skalieren", "arrow.up.left.and.arrow.down.right") { await model.beginTransform(.scale) }
                tool("Ablegen", "square.on.square") { await model.openEditorGizmo(.lay) }
                tool("Schneiden", "scissors") { await model.openEditorGizmo(.cut) }
                Menu {
                    ForEach(PaintKind.allCases) { kind in
                        Button { Task { await model.openPainter(kind) } } label: { Label(kind.title, systemImage: kind.symbol) }
                    }
                } label: { toolLabel("Malen", "paintbrush") }.accessibilityLabel("Malen")
            } else {
                entry("Hinzufügen", "plus") { model.choosing = true }
                tool("Anordnen", "square.grid.2x2") {
                    let plate = model.project?.currentPlate ?? 0
                    await model.editProject { try await $0.arrange(plate: plate) }
                }
                tool("Ausrichten", "rotate.right") { await model.editProject { try await $0.orient() } }
                entry("Platten", "square.stack") { model.editor.panel = .plates }
                entry("Objekte", "list.bullet") { model.editor.panel = .objects }
            }
            entry("Mehr", "ellipsis") { model.editor.panel = .more }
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
                            tool("Bewegen", "arrow.up.and.down.and.arrow.left.and.right") { await model.beginTransform(.move) }
                            tool("Drehen", "rotate.right") { await model.beginTransform(.rotate) }
                            tool("Skalieren", "arrow.up.left.and.arrow.down.right") { await model.beginTransform(.scale) }
                            entry("Mehr", "ellipsis") { model.editor.panel = .more }
                        } else {
                            entry("Hinzufügen", "plus") { model.choosing = true }
                            entry("Platten", "square.stack") { model.editor.panel = .plates }
                            entry("Objekte", "list.bullet") { model.editor.panel = .objects }
                            entry("Mehr", "ellipsis") { model.editor.panel = .more }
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
            Image(systemName: symbol).font(.system(size: 17))
            if !vertical { Text(title).font(.system(size: 13)).lineLimit(1) }
        }
        .padding(.horizontal, vertical ? 0 : 4)
        .frame(minWidth: 44, minHeight: 48)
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
                let name: String = switch draft.tool { case .move: "Bewegen"; case .rotate: "Drehen"; case .scale: "Skalieren" }
                let unit: String = switch draft.tool { case .move: "mm"; case .rotate: "°"; case .scale: "%" }
                Text(name).font(.headline)
                Picker("Achse", selection: Binding(get: { draft.axis }, set: { editor.transform?.axis = $0 })) {
                    ForEach(TransformAxis.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).frame(minHeight: 44)
                TextField("Wert in \(unit)", text: Binding(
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
                    .frame(minHeight: 44).accessibilityLabel("Achse \(draft.axis.title) in \(unit)")
                if draft.tool == .scale {
                    Toggle("Proportionen sperren", isOn: Binding(get: { draft.locked }, set: { editor.transform?.locked = $0 }))
                        .frame(minHeight: 44)
                }
                HStack {
                    Button("Abbrechen") { fieldFocused = false; editor.transform = nil; editor.problem = nil }
                    Spacer()
                    Button("Fertig") { fieldFocused = false; Task { await model.finishTransform() } }.buttonStyle(.borderedProminent)
                }.frame(minHeight: 44)
            } else if let kind = editor.paintKind, let state = editor.paint {
                PaintInspector(model: model, kind: kind, state: state)
            } else if editor.gizmo == .lay {
                Text("Fläche zum Ablegen antippen").font(.headline)
                Button("Abbrechen") { Task { await model.closeEditorGizmo() } }.frame(minHeight: 44)
            } else if editor.gizmo == .cut {
                Text("Schneiden").font(.headline)
                TextField("Schnitthöhe in mm", text: $editor.cutHeight).textFieldStyle(.roundedBorder)
                    .keyboardType(.numbersAndPunctuation).focused($fieldFocused).submitLabel(.done)
                    .onSubmit { fieldFocused = false }
                    .frame(minHeight: 44)
                if let min = editor.cutPlane?.minZ, let max = editor.cutPlane?.maxZ {
                    Text("\(min.formatted()) bis \(max.formatted()) mm").font(.footnote)
                }
                Toggle("Oben behalten", isOn: $editor.keepUpper).frame(minHeight: 44)
                Toggle("Unten behalten", isOn: $editor.keepLower).frame(minHeight: 44)
                Toggle("Als Teile behalten", isOn: $editor.cutAsParts).frame(minHeight: 44)
                HStack {
                    Button("Abbrechen") { fieldFocused = false; Task { await model.closeEditorGizmo() } }
                    Spacer()
                    Button("Schneiden") { fieldFocused = false; Task { await model.finishCut() } }.buttonStyle(.borderedProminent)
                        .disabled(editor.cutPlane?.valid != true || (!editor.keepUpper && !editor.keepLower))
                }.frame(minHeight: 44)
            }
        }
        .padding(12)
        .disabled(editor.busy)
    }
}

@MainActor
struct EditorObjectList: View {
    let model: Workspace
    var selected: (() -> Void)? = nil

    var body: some View {
        List {
            if let project = model.project, !project.objects.isEmpty {
                ForEach(project.objects.indices, id: \.self) { index in
                    let object = project.objects[index]
                    Section {
                        row(object.name, selection: Selection(object: index), icon: "cube")
                        if object.instances.count > 1 {
                            ForEach(object.instances.indices, id: \.self) { instance in
                                row("Instanz \(instance + 1)", selection: Selection(object: index, instance: instance),
                                    icon: "square.on.square")
                            }
                        }
                        if object.volumes.count > 1 {
                            ForEach(object.volumes.indices, id: \.self) { part in
                                row(object.volumes[part].name,
                                    selection: Selection(object: index, instance: instanceIndex(object, plate: project.currentPlate), volume: part),
                                    icon: "puzzlepiece")
                            }
                        }
                    }
                }
            } else {
                Text("Keine Objekte vorhanden").foregroundStyle(.secondary)
            }
        }
        .listStyle(.insetGrouped)
        .disabled(!model.editingAvailable || model.editor.transform != nil || model.editor.gizmo != .none)
    }

    private func instanceIndex(_ object: Project.Object, plate: Int) -> Int {
        object.instances.firstIndex { $0.plate == plate } ?? 0
    }

    private func row(_ name: String, selection: Selection, icon: String) -> some View {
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
                Label(name.isEmpty ? "Ohne Namen" : name, systemImage: icon)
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
    @State private var renameIndex: Int?
    @State private var name = ""
    @State private var deleteIndex: Int?

    var body: some View {
        List {
            if let project = model.project {
                ForEach(project.plates.indices, id: \.self) { index in
                    let plate = project.plates[index]
                    HStack {
                        Button {
                            Task { await model.editProject(changed: false) { try await $0.selectPlate(index) } }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(plate.name.isEmpty ? "Platte \(index + 1)" : plate.name)
                                Text("\(plate.count) Instanzen").font(.footnote).foregroundStyle(.secondary)
                            }.frame(minHeight: 44)
                        }.buttonStyle(.plain)
                        Spacer()
                        if project.currentPlate == index { Image(systemName: "checkmark").accessibilityLabel("Aktive Platte") }
                        Menu {
                            Button("Umbenennen") { name = plate.name; renameIndex = index }
                            Button("Löschen", role: .destructive) { deleteIndex = index }
                                .disabled(project.plates.count <= 1)
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel("Plattenaktionen")
                    }
                }
                Button { Task { await model.editProject { try await $0.addPlate() } } } label: {
                    Label("Platte anlegen", systemImage: "plus").frame(minHeight: 44)
                }
            }
        }
        .disabled(!model.editingAvailable)
        .alert("Platte umbenennen", isPresented: Binding(get: { renameIndex != nil }, set: { if !$0 { renameIndex = nil } })) {
            TextField("Name", text: $name)
            Button("Abbrechen", role: .cancel) { renameIndex = nil }
            Button("Speichern") {
                let index = renameIndex
                renameIndex = nil
                let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
                // Re-check emptiness because iOS 17 alerts do not reliably enforce .disabled on actions.
                guard let index, !title.isEmpty, let project = model.project, project.plates.indices.contains(index) else { return }
                Task { await model.editProject(changed: false) { try await $0.updatePlate(index, name: title) } }
            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("Platte löschen?", isPresented: Binding(
            get: { deleteIndex != nil }, set: { if !$0 { deleteIndex = nil } }
        ), titleVisibility: .visible) {
            Button("Platte und ihre Instanzen löschen", role: .destructive) {
                let index = deleteIndex
                deleteIndex = nil
                guard let index, let project = model.project, project.plates.count > 1,
                      project.plates.indices.contains(index) else { return }
                Task { await model.editProject { try await $0.deletePlate(index) } }
            }
        }
    }
}
#endif
