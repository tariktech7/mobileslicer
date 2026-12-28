#if os(iOS)
import SwiftUI
import EngineClient

@Observable @MainActor
final class EditorState {
    struct TransformDraft: Equatable {
        let tool: TransformTool
        let target: Selection
        let initial: [Double]
        var fields: [String]
        var axis = TransformAxis.x
        var editedAxis = TransformAxis.x
        var locked = true
        /// Size in millimetres. Only known while nothing is turned, otherwise the axes do not match.
        var size: [Double]?
        var millimetres = false
        /// The numbers as shown first. Only changed ones are applied, so that rounding never moves anything.
        var shown: [String] = []
        /// Finished drags on the handles, taken back by „Abbrechen“.
        var drags = 0
    }

    var busy = false
    var transform: TransformDraft?
    var gizmo = EditingGizmo.none
    var cutPlane: CutPlane?
    var cutHeight = ""
    var keepUpper = true { didSet { if !keepUpper { cutAsParts = false } } }
    var keepLower = true { didSet { if !keepLower { cutAsParts = false } } }
    var cutAsParts = false
    var paint: PaintState?
    var paintKind: PaintKind?
    var preview: ToolpathPreview?
    var viewportCommand: ViewportCommand?
    let commandGate = ViewportCommandGate()
    var slices = PlateSlices()
    var problem: String?
    var panel: EditorSheet?
    /// The next chosen file becomes this kind of part of the selected object.
    var partImport: PartKind?
}

enum EditorSheet: String, Identifiable {
    case add, objects, plates, more, filaments, legend, colorView, calibration
    var id: String { rawValue }
}

@MainActor
extension Workspace {
    var shownHints: [SliceHint] {
        hasToolpaths ? sliceHints.filter { $0.plate == project?.currentPlate } : []
    }

    var hasToolpaths: Bool {
        guard !slicing, !loading, let project else { return false }
        return editor.slices.hasToolpaths(in: project)
    }

    func invalidateEditorPreview() {
        if slicing { changedWhileSlicing = true }
        projectEdited()
        sliceHints = []
        lastSlice = nil
        editor.preview = nil
        editor.slices.invalidate()
    }

    var editingAvailable: Bool {
        engine != nil && project != nil && !editor.busy && !slicing && !loading && !writingPrinterSettings && !checkingPrinter
    }

    /// The object is selected with all its instances, not one of them.
    var editsWholeObject: Bool { project?.selection.first.map { $0.inst < 0 && $0.vol < 0 } ?? false }

    var editTarget: Selection? {
        guard let project, project.selection.count == 1, let selected = project.selection.first,
              project.objects.indices.contains(selected.obj) else { return nil }
        let object = project.objects[selected.obj]
        let index = selected.inst >= 0 ? selected.inst :
            object.instances.firstIndex { $0.plate == project.currentPlate } ?? 0
        guard object.instances.indices.contains(index) else { return nil }
        return Selection(object: selected.obj, instance: index, volume: selected.vol)
    }

    @discardableResult
    func editProject(changed: Bool = true, _ action: @MainActor (EngineClient) async throws -> Project) async -> Bool {
        guard editingAvailable, let engine else { return false }
        editor.busy = true
        editor.problem = nil
        defer { editor.busy = false }
        do {
            let result = try await action(engine)
            guard result.canceled != true else { return false }
            acceptEdit(result, changed: changed)
            return true
        } catch { editor.problem = error.localizedDescription; return false }
    }

    func acceptEdit(_ result: Project, changed: Bool) {
        if changed {
            invalidateEditorPreview()
        } else if project?.currentPlate != result.currentPlate {
            lastSlice = nil
            editor.preview = nil
        }
        // Parts are numbered, so the settings of a single part could now point to another one.
        let names: (Project?) -> [[String]] = { $0?.objects.map { [$0.name] + $0.volumes.map { ($0.type ?? "") + $0.name } } ?? [] }
        let changedParts = names(project) != names(result)
        project = result
        if changedParts, settings.scope != nil { settings.projectChanged() }
        renderToken &+= 1
    }

    func updatePlate(_ index: Int, name: String? = nil, locked: Bool? = nil) async {
        guard project?.plates.indices.contains(index) == true else { return }
        if await editProject(changed: false, { try await $0.updatePlate(index, name: name, locked: locked) }) {
            projectEdited()
        }
    }

    func selectEditorItem(_ item: Selection?) async {
        guard editor.transform == nil, editor.gizmo == .none else { return }
        await editProject(changed: false) { try await $0.select(item.map { [$0] } ?? []) }
    }

    func pickEditorItem(_ json: String?) async {
        guard area == .edit, editingAvailable, let json, editor.transform == nil else { return }
        do {
            let hit = try ViewportPick(json: json)
            if let face = hit.face, editor.gizmo == .lay {
                if await editProject({ try await $0.layOnFace(face) }) { await closeEditorGizmo() }
            } else if editor.gizmo == .none {
                if let plate = hit.plate, plate >= 0, project?.currentPlate != plate {
                    await editProject(changed: false) { engine in
                        _ = try await engine.selectPlate(plate)
                        return try await engine.select(hit.selection(in: project).map { [$0] } ?? [])
                    }
                } else {
                    await selectEditorItem(hit.selection(in: project))
                }
            }
        } catch { editor.problem = error.localizedDescription }
    }

    func refreshAfterViewportDrag(_ json: String?) async {
        if editor.paintKind != nil, let engine {
            // A finished stroke. The core reports no object for it.
            do { acceptEdit(try await engine.project(), changed: true) }
            catch { editor.problem = error.localizedDescription }
            return
        }
        guard let json, let engine, area == .edit else { return }
        do {
            if editor.gizmo == .cut {
                editor.cutPlane = try await engine.cutPlane()
                if let z = editor.cutPlane?.z { editor.cutHeight = Self.editNumber(z) }
                renderToken &+= 1
            } else if !json.isEmpty {
                guard !editor.busy else { return }
                editor.busy = true
                defer { editor.busy = false }
                guard let moved = try await engine.commitDrag(json) else { return }
                acceptEdit(moved, changed: true)
                if let draft = editor.transform {
                    var fresh = try await transformDraft(draft.tool, target: draft.target, engine: engine, millimetres: draft.millimetres)
                    fresh.axis = draft.axis
                    fresh.editedAxis = draft.axis
                    fresh.locked = draft.locked
                    fresh.drags = draft.drags + 1
                    editor.transform = fresh
                }
            }
        } catch {
            editor.problem = error.localizedDescription
            renderToken &+= 1
        }
    }

    func beginTransform(_ tool: TransformTool) async {
        guard editingAvailable, let engine, let target = editTarget else { return }
        editor.busy = true
        editor.problem = nil
        defer { editor.busy = false }
        do {
            // Handles to drag right on the object. The numbers below stay for exact values.
            let draft = try await transformDraft(tool, target: target, engine: engine, millimetres: nil)
            try await engine.setGizmo(tool.gizmo)
            editor.gizmo = tool.gizmo
            editor.transform = draft
            renderToken &+= 1
        } catch { editor.problem = error.localizedDescription }
    }

    private func transformDraft(_ tool: TransformTool, target: Selection, engine: EngineClient,
                                millimetres: Bool?) async throws -> EditorState.TransformDraft {
        let current = try await engine.absoluteTransform(target)
        let values = tool.initial(current)
        guard values.count == 3 else { throw EngineError.invalidResponse }
        var draft = EditorState.TransformDraft(tool: tool, target: target, initial: values, fields: values.map(Self.editNumber))
        if tool == .scale, current.size.count == 3, current.size.allSatisfy({ $0 > 0 }) {
            let whole = target.vol < 0 ? current
                : try await engine.absoluteTransform(Selection(object: target.obj, instance: target.inst))
            if (current.rotation + whole.rotation).allSatisfy({ abs($0) < 0.01 }) { draft.size = current.size }
            // A shape is made to a size, a finished model is enlarged.
            if millimetres ?? (target.vol >= 0), let size = draft.size { draft.millimetres = true; draft.fields = size.map(Self.editNumber) }
        }
        draft.shown = draft.fields
        return draft
    }

    /// Closes the tool. Drags are already part of the project, so canceling takes them back.
    func cancelTransform() async {
        guard let draft = editor.transform, !editor.busy else { return }
        editor.transform = nil
        editor.problem = nil
        for _ in 0..<draft.drags { await editProject { try await $0.undo() } }
        await closeEditorGizmo()
        await selectEditorItem(draft.target)
    }

    func setScaleUnit(millimetres: Bool) {
        guard var draft = editor.transform, draft.millimetres != millimetres, let size = draft.size else { return }
        let baseline = (millimetres ? size : draft.initial).map(Self.editNumber)
        do {
            if draft.fields == draft.shown {
                draft.fields = baseline
            } else {
                let lockedAxis = draft.locked ? draft.editedAxis : nil
                let converted: [String]
                if millimetres {
                    converted = try TransformTool.millimetres(draft.fields, size: size, scale: draft.initial, lockedAxis: lockedAxis)
                } else {
                    converted = try TransformTool.percentages(draft.fields, size: size, scale: draft.initial, lockedAxis: lockedAxis)
                }
                draft.fields = converted.indices.map { index in
                    if !draft.locked && draft.fields[index] == draft.shown[index] { return baseline[index] }
                    return Double(converted[index]).map(Self.editNumber) ?? converted[index]
                }
            }
            draft.millimetres = millimetres
            draft.shown = baseline
            editor.transform = draft
            editor.problem = nil
        } catch { editor.problem = tr("Gib eine gültige Zahl ein. Skalierungen müssen größer als null sein.") }
    }

    /// Adds one of Orca's shapes, as an object of its own or as a part of the selected object.
    func addShape(_ shape: PrimitiveShape, as kind: PartKind?) async {
        if let kind {
            guard let target = editTarget else { return }
            if await editProject({ try await $0.addShape(shape, as: kind, to: target) }) { editor.panel = nil }
        } else if await editProject({ try await $0.addShape(shape) }) {
            editor.panel = nil
        }
    }

    /// Closes the open sheet first, because iOS shows only one at a time.
    func chooseFile(as kind: PartKind?) async {
        editor.panel = nil
        await dialogs.untilNoSheet()
        editor.partImport = kind
        choosing = true
    }

    func importPart(_ url: URL, as kind: PartKind) async {
        guard ModelFormat(file: url) != nil else {
            problem = EngineError.invalidFile.errorDescription
            return
        }
        guard await readyForFile(), let target = editTarget else { return }
        do {
            let file = try await Self.localCopy(of: url)
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            await editProject { try await $0.addPart(file, as: kind, to: target) }
        } catch { problem = tr("Die Datei konnte nicht gelesen werden: \(error.localizedDescription)") }
    }

    func finishTransform() async {
        guard let draft = editor.transform, draft.target == editTarget else {
            editor.problem = tr("Die Objektauswahl hat sich geändert.")
            return
        }
        guard draft.fields != draft.shown else {
            editor.transform = nil
            await closeEditorGizmo()
            return
        }
        do {
            var fields = draft.fields
            if draft.millimetres, let size = draft.size {
                fields = try TransformTool.percentages(fields, size: size, scale: draft.initial)
            }
            if draft.tool == .scale, !draft.locked {
                // Untouched axes still have their original precision, even if the display was rounded.
                for index in fields.indices where draft.fields[index] == draft.shown[index] {
                    fields[index] = String(draft.initial[index])
                }
            }
            let whole = editsWholeObject
            let values = try draft.tool.values(fields, initial: draft.initial, axis: draft.editedAxis, locked: draft.locked)
            if await editProject({ try await $0.applyTransform(draft.target, tool: draft.tool, values: values, whole: whole) }) {
                editor.transform = nil
                await closeEditorGizmo()
            }
        } catch { editor.problem = tr("Gib eine gültige Zahl ein. Skalierungen müssen größer als null sein.") }
    }

    func openEditorGizmo(_ gizmo: EditingGizmo) async {
        guard editingAvailable, let engine, editTarget != nil else { return }
        editor.busy = true
        editor.problem = nil
        defer { editor.busy = false; renderToken &+= 1 }
        do {
            try await engine.setGizmo(gizmo)
            editor.gizmo = gizmo
            if gizmo == .cut {
                editor.keepUpper = true
                editor.keepLower = true
                editor.cutAsParts = false
                let plane = try await engine.cutPlane()
                guard plane.valid, let z = plane.z else { throw EngineError.core(tr("Kein schneidbares Objekt ausgewählt.")) }
                editor.cutPlane = plane
                editor.cutHeight = Self.editNumber(z)
            }
        } catch {
            if (try? await engine.setGizmo(.none)) != nil { editor.gizmo = .none }
            editor.problem = error.localizedDescription
        }
    }

    func closeEditorGizmo() async {
        guard !editor.busy, editor.gizmo != .none, let engine else { return }
        editor.busy = true
        defer { editor.busy = false; renderToken &+= 1 }
        do {
            try await engine.setGizmo(.none)
            editor.gizmo = .none
            editor.cutPlane = nil
            editor.paint = nil
            editor.paintKind = nil
        } catch { editor.problem = error.localizedDescription }
    }

    func finishCut() async {
        guard let z = Double(editor.cutHeight.replacingOccurrences(of: ",", with: ".")), z.isFinite,
              let plane = editor.cutPlane, let minimum = plane.minZ, let maximum = plane.maxZ,
              minimum < z, z < maximum else {
            editor.problem = tr("Gib eine Schnitthöhe zwischen Unter- und Oberkante ein.")
            return
        }
        let options = (editor.keepUpper, editor.keepLower, editor.keepUpper && editor.keepLower && editor.cutAsParts)
        if await editProject({ try await $0.cut(height: z, upper: options.0, lower: options.1, asParts: options.2) }) {
            await closeEditorGizmo()
        }
    }

    func importAdditionalModels(_ urls: [URL]) async {
        guard urls.allSatisfy({ ModelFormat(file: $0) != nil }) else {
            problem = EngineError.invalidFile.errorDescription
            return
        }
        guard await readyForFile() else { return }
        var copies: [URL] = []
        defer { copies.forEach { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        do {
            for url in urls { copies.append(try await Self.localCopy(of: url)) }
        } catch {
            problem = tr("Die Datei konnte nicht gelesen werden: \(error.localizedDescription)")
            return
        }
        let files = copies
        if await editProject({ try await $0.importModels(files) }) {
            area = .edit
        } else if editor.problem == nil {
            problem = tr("Das Hinzufügen wurde abgebrochen.")
        }
    }

    /// Asks for a name, then writes the project as 3MF and hands it to the share sheet.
    func saveProject() async {
        guard editingAvailable else { return }
        await dialogs.untilNoSheet()
        namingFile = .project
    }

    func saveProject(named name: String) async {
        guard editingAvailable, let engine else { return }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".3mf")
        if await editProject(changed: false, { try await $0.save(to: file) }), engine === self.engine {
            shareURL = file
            await dialogs.untilNoSheet()
            showShare = true
        }
    }

    static func editNumber(_ value: Double) -> String {
        // As short as possible: 115.4 instead of 115.4000.
        value.formatted(.number.locale(AppLanguage.current.locale).grouping(.never).precision(.fractionLength(0...4)))
    }
}
#endif
