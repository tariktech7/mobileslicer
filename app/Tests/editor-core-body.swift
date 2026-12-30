        // Editor commands against the real core. Inserted into the harness by app/check-editor.sh.
        var failures: [String] = []
        func check(_ ok: Bool, _ name: String) { step((ok ? "OK    " : "FEHLT ") + name); if !ok { failures.append(name) } }
        func attempt(_ name: String, _ body: () async throws -> Bool) async {
            do { check(try await body(), name) } catch { check(false, "\(name): \(error)") }
        }
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.01 }
        let opened = try await engine.open(stlURL)
        check(opened.objects.count == 1, "STL geladen")
        let item = Selection(object: 0, instance: 0)
        _ = try await engine.select([item])
        await attempt("Bewegen") {
            let t = try await engine.absoluteTransform(item)
            _ = try await engine.applyTransform(item, tool: .move, values: SIMD3(t.offset[0] + 10, t.offset[1], t.offset[2]))
            return near(try await engine.absoluteTransform(item).offset[0], t.offset[0] + 10)
        }
        await attempt("Skalieren") {
            _ = try await engine.applyTransform(item, tool: .scale, values: SIMD3(2, 1, 1))
            let t = try await engine.absoluteTransform(item)
            step("       scale=\(t.scale) size=\(t.size)")
            return near(t.scale[0], 2) && near(t.size[0], 40)
        }
        await attempt("Rückgängig und Wiederholen") {
            let undone = try await engine.undo()
            let a = try await engine.absoluteTransform(item).scale[0]
            _ = try await engine.redo()
            let b = try await engine.absoluteTransform(item).scale[0]
            return undone.canRedo && near(a, 1) && near(b, 2)
        }
        await attempt("Drehen in Grad") {
            _ = try await engine.applyTransform(item, tool: .rotate, values: SIMD3(0, 0, 90))
            let t = try await engine.absoluteTransform(item)
            step("       rotation=\(t.rotation) size=\(t.size)")
            return near(t.rotation[2], 90)
        }
        await attempt("Spiegeln") {
            let before = try await engine.absoluteTransform(item).mirror[0]
            _ = try await engine.mirror(item, axis: .x)
            return near(try await engine.absoluteTransform(item).mirror[0], -before)
        }
        await attempt("Duplizieren und Löschen") {
            _ = try await engine.select([item])
            let two = try await engine.duplicateSelection()
            step("       objekte=\(two.objects.count) instanzen=\(two.objects.map(\.instances.count)) auswahl=\(two.selection.count)")
            let one = try await engine.deleteSelection()
            return two.objects.reduce(0) { $0 + $1.instances.count } == 2 && one.objects.reduce(0) { $0 + $1.instances.count } == 1
        }
        await attempt("Mehrfachimport und Anordnen") {
            let more = try await engine.importModels([stlURL, stlURL])
            _ = try await engine.arrange(plate: 0)
            step("       objekte=\(more.objects.count) teile=\(more.objects.map(\.volumes.count)) rückfragen=\(tracker.asksSeen)")
            return more.objects.reduce(0) { $0 + $1.volumes.count } == 3
        }
        await attempt("Ausrichten") { _ = try await engine.orient(); return true }
        await attempt("Platten anlegen, benennen, löschen") {
            let added = try await engine.addPlate()
            let named = try await engine.updatePlate(added.plates.count - 1, name: "Zweite")
            let back = try await engine.deletePlate(added.plates.count - 1)
            _ = try await engine.selectPlate(0)
            return added.plates.count == 2 && named.plates.last?.name == "Zweite" && back.plates.count == 1
        }
        await attempt("Schneiden") {
            _ = try await engine.select([Selection(object: 1, instance: 0)])
            try await engine.setGizmo(.cut)
            let plane = try await engine.cutPlane()
            step("       ebene=\(plane)")
            let count = try await engine.project().objects.count
            guard plane.valid, let low = plane.minZ, let high = plane.maxZ else { return false }
            let result = try await engine.cut(height: (low + high) / 2, upper: true, lower: true, asParts: false)
            try await engine.setGizmo(.none)
            return result.objects.count == count + 1
        }
        await attempt("Auf Fläche legen") {
            _ = try await engine.select([item])
            try await engine.setGizmo(.lay)
            let face = try ViewportPick(json: #"{"hit":true,"obj":0,"inst":0,"vol":0,"plate":0,"flatten":{"obj":0,"inst":0,"normal":[1,0,0]}}"#).face!
            _ = try await engine.layOnFace(face)
            try await engine.setGizmo(.none)
            return true
        }
        await attempt("Filamentplatz, Farbe, Profil und Zuweisung") {
            let n = try await engine.presets().filaments.count
            let added = try await engine.addFilament()
            let colored = try await engine.setFilamentColor("#FF0000", slot: added.filaments.count - 1)
            _ = try await engine.selectPreset(.filament, name: "Bambu PLA Basic @BBL H2D", slot: added.filaments.count - 1)
            let assigned = try await engine.assignFilament(added.filaments.count, to: item)
            step("       filamente=\(colored.filaments.map(\.color)) extruder=\(assigned.objects[0].extruder)")
            return added.filaments.count == n + 1 && colored.filaments.last?.color.uppercased().hasPrefix("#FF0000") == true
                && assigned.objects[0].extruder == added.filaments.count
        }
        await attempt("Slicen nach allen Änderungen") {
            _ = try await engine.arrange(plate: 0)
            tracker.reset()
            guard try await engine.slice(plate: 0) == .started,
                  tracker.doneSem.wait(timeout: .now() + 50) == .success else { return false }
            step("       fehler=\(tracker.errors) gewicht=\(tracker.lastResult?.weight ?? 0)")
            return tracker.errors.isEmpty && (tracker.lastResult?.weight ?? 0) > 0
        }
        // Shapes: as an object, as a negative part, as a modifier. The weight shows whether the slicer uses them.
        func weight() async throws -> Double {
            tracker.reset()
            guard try await engine.slice(plate: 0) == .started,
                  tracker.doneSem.wait(timeout: .now() + 50) == .success, tracker.errors.isEmpty else { fail("Slicen: \(tracker.errors)") }
            return tracker.lastResult?.weight ?? 0
        }
        /// Makes the part 10 mm large and puts it in the middle of the 20 mm cube.
        func center(_ part: Selection) async throws {
            let size = try await engine.absoluteTransform(part)
            let percent = try TransformTool.percentages(["10", "10", "10"], size: size.size, scale: size.scale.map { $0 * 100 })
            let values = try TransformTool.scale.values(percent, initial: size.scale.map { $0 * 100 }, axis: .x, locked: false)
            _ = try await engine.applyTransform(part, tool: .scale, values: values)
            let body = try await engine.absoluteTransform(Selection(object: 0, instance: 0, volume: 0))
            _ = try await engine.applyTransform(part, tool: .move, values: SIMD3(body.offset[0], body.offset[1], body.offset[2]))
            let now = try await engine.absoluteTransform(part)
            guard now.size.allSatisfy({ near($0, 10) }) else { fail("Größe in mm: \(now.size)") }
        }
        for shape in PrimitiveShape.allCases {
            await attempt("Form als Objekt: \(shape.rawValue)") {
                _ = try await engine.discardProject()
                let added = try await engine.addShape(shape)
                return added.objects.count == 1 && added.objects[0].facets > 0 && added.selection.first?.obj == 0
            }
        }
        await attempt("Negativteil, Modifikator und andere Arten") {
            _ = try await engine.discardProject()
            _ = try await engine.open(stlURL)
            // Full infill: otherwise the walls around the hole weigh more than the infill they replace.
            _ = try await engine.set(.process, key: "sparse_infill_density", value: .scalar("100%"))
            let solid = try await weight()
            var state = try await engine.addShape(.cube, as: .negative, to: item)
            guard state.objects[0].volumes.count == 2, state.objects[0].volumes[1].kind == .negative,
                  state.selection.count == 1, state.selection[0].vol == 1 else { step("       \(state.selection) \(state.objects)"); return false }
            let part = Selection(object: 0, instance: 0, volume: 1)
            try await center(part)
            let hollow = try await weight()
            for kind in PartKind.allCases {
                state = try await engine.changeKind(of: part, to: kind)
                guard state.objects[0].volumes[1].kind == kind else { step("       \(kind): \(state.objects[0].volumes)"); return false }
            }
            _ = try await engine.changeKind(of: part, to: .modifier)
            _ = try await engine.reset(.process, key: "sparse_infill_density")
            let light = try await weight()
            _ = try await engine.setObjectSetting(Selection(object: 0, volume: 1), key: "sparse_infill_density", value: .scalar("100%"))
            let dense = try await weight()
            step("       voll=\(solid) negativ=\(hollow) leicht=\(light) modifikator=\(dense)")
            _ = try await engine.select([part])
            let deleted = try await engine.deleteSelection()
            return hollow < solid - 0.1 && dense > light + 0.1 && deleted.objects[0].volumes.count == 1
        }
        await attempt("Erstes Teil nachträglich zum Negativteil machen") {
            _ = try await engine.discardProject()
            _ = try await engine.open(stlURL)
            let added = try await engine.addShape(.cylinder, as: .part, to: item)
            let part = Selection(object: 0, instance: 0, volume: 1)
            let body = try await engine.absoluteTransform(Selection(object: 0, instance: 0, volume: 0))
            _ = try await engine.applyTransform(part, tool: .move, values: SIMD3(body.offset[0], body.offset[1], body.offset[2]))
            let both = try await weight()
            _ = try await engine.changeKind(of: Selection(object: 0, instance: 0, volume: 0), to: .negative)
            let cut = try await weight()
            step("       teile=\(added.objects[0].volumes.count) zusammen=\(both) ausgeschnitten=\(cut)")
            return cut < both - 0.1
        }
        await attempt("Eigene Datei als Negativteil") {
            _ = try await engine.discardProject()
            _ = try await engine.open(stlURL)
            let loaded = try await engine.addPart(stlURL, as: .negative, to: item)
            return loaded.objects.count == 1 && loaded.objects[0].volumes.last?.kind == .negative
        }
        // Painting: open every painter, change the brush, dab once in the middle of the view, erase again.
        orca_gl_resize(800, 800)
        for kind in PaintKind.allCases {
            await attempt("Malen: \(kind.rawValue)") {
                _ = try await engine.discardProject()
                _ = try await engine.open(stlURL)
                _ = try await engine.select([item])
                try await engine.setGizmo(kind.gizmo)
                let state = try await engine.paintState()
                guard state.kind == kind.rawValue, state.object == 0 else { step("       \(state)"); return false }
                for tool in kind.tools {
                    guard try await engine.setPaint(.tool(tool)).tool == tool.rawValue else { return false }
                }
                _ = try await engine.setPaint(.tool(.circle))
                guard near(try await engine.setPaint(.radius(3)).radius, 3) else { return false }
                orca_vp_view("top")
                orca_vp_zoom_to("bed")
                let hit = orca_vp_paint_tap(400, 400)
                let painted = try await engine.project()
                _ = try await engine.erasePaint()
                try await engine.setGizmo(.none)
                step("       getroffen=\(hit) rückgängig=\(painted.undoName)")
                return hit && painted.canUndo
            }
        }
        await attempt("Höhenbereiche bearbeiten, als 3MF öffnen und rückgängig machen") {
            _ = try await engine.discardProject()
            _ = try await engine.addShape(.cube)
            let empty = try await engine.heightRanges(for: 0)
            guard empty.layers.ranges.isEmpty else { return false }
            let one = try await engine.updateHeightRanges(empty.layers, change: .append).layers
            guard let first = one.ranges.first, first.min == 0, first.max == 2 else { return false }
            let two = try await engine.updateHeightRanges(one, change: .append).layers
            guard two.ranges.count == 2, let last = two.ranges.last, last.min == 2, last.max == 4 else { return false }
            let bounds = try await engine.updateHeightRanges(two, change: .bounds(last, min: 3, max: 5)).layers
            guard let moved = bounds.ranges.last, moved.min == 3, moved.max == 5 else { return false }
            let fine = try await engine.updateHeightRanges(bounds, change: .layerHeight(moved, 0.16)).layers
            guard let changed = fine.ranges.last, near(changed.layerHeight, 0.16) else { return false }
            let denied = try await engine.updateHeightRanges(fine, change: .layerHeight(changed, 5))
            guard denied.notice != nil, denied.layers == fine else { return false }
            _ = try await engine.save(to: projURL)
            _ = try await engine.discardProject()
            _ = try await engine.open(projURL)
            let reopened = try await engine.heightRanges(for: 0).layers
            guard reopened.ranges.count == 2, let saved = reopened.ranges.last,
                  saved.min == 3, saved.max == 5, near(saved.layerHeight, 0.16) else { return false }
            guard try await weight() > 0 else { return false }
            let gcode = projURL.deletingPathExtension().appendingPathExtension("gcode")
            try await engine.export(.gcode(plate: 0), to: gcode)
            let marker = "; Z_HEIGHT:"
            let layers = try String(contentsOf: gcode, encoding: .utf8).split(whereSeparator: \.isNewline)
                .filter { $0.hasPrefix(marker) }
                .compactMap { Double($0.dropFirst(marker.count).trimmingCharacters(in: .whitespaces)) }
            let fineSteps = zip(layers, layers.dropFirst()).filter { $0 >= 3 && $1 <= 5 && near($1 - $0, 0.16) }
            step("       Schichten=\(layers.count) davon 0,16 mm zwischen 3 und 5 mm=\(fineSteps.count)")
            guard fineSteps.count >= 8 else { return false }
            let removed = try await engine.updateHeightRanges(reopened, change: .remove(saved))
            guard removed.layers.ranges.count == 1, removed.project.canUndo else { return false }
            _ = try await engine.undo()
            return try await engine.heightRanges(for: 0).layers == reopened
        }
        for kind in CalibrationKind.allCases {
            await attempt("Kalibrierung: \(kind.rawValue)") {
                let form = try await engine.calibrationForm(kind)
                let update = try await engine.updateCalibration(kind, values: form.initialValues)
                let result = try await engine.runCalibration(kind, values: update.values)
                step("       \(form.title): felder=\(form.fields.count) angenommen=\(result.accepted) objekte=\(result.project.objects.count)")
                return result.accepted && !result.project.objects.isEmpty
            }
        }
        await attempt("Kalibrierung slicen") {
            let form = try await engine.calibrationForm(.temperature)
            _ = try await engine.runCalibration(.temperature, values: form.initialValues)
            tracker.reset()
            guard try await engine.slice(plate: 0) == .started,
                  tracker.doneSem.wait(timeout: .now() + 60) == .success else { return false }
            step("       fehler=\(tracker.errors) gewicht=\(tracker.lastResult?.weight ?? 0)")
            return tracker.errors.isEmpty && (tracker.lastResult?.weight ?? 0) > 0
        }
        if !failures.isEmpty { fail("Editor: \(failures)") }
