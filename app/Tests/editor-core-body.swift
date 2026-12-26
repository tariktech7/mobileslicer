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
