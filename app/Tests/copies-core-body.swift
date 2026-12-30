        // Copies, plates and saving. Inserted by app/check-editor.sh with MS_BODY=copies-core-body.swift.
        var failures: [String] = []
        func check(_ ok: Bool, _ name: String) { step((ok ? "OK    " : "FEHLT ") + name); if !ok { failures.append(name) } }
        func attempt(_ name: String, _ body: () async throws -> Bool) async {
            do { check(try await body(), name) } catch { check(false, "\(name): \(error)") }
        }
        func raw(_ command: String, _ arguments: [String: Any] = [:]) throws -> [String: Any] {
            let data = try transport.call(command, arguments: try JSONSerialization.data(withJSONObject: arguments))
            let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            return answer["ok"] as? [String: Any] ?? answer
        }
        func near(_ a: [Double], _ b: [Double]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 0.01 } }
        func minus(_ a: [Double], _ b: [Double]) -> [Double] { zip(a, b).map { $0 - $1 } }
        func places(_ project: Project, _ object: Int) -> [[Double]] { project.objects[object].instances.map(\.offset) }
        /// "Save before continuing?" is answered with no.
        func dontSave(_ question: EngineQuestion) -> [String: JSONValue]? {
            if case .message(let message) = question, message.buttons.count > 1 { return ["id": .integer(message.buttons[1].id)] }
            return nil
        }
        tracker.answer = dontSave
        let place = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: place) }

        /// One object with two instances, the second one 40 mm to the right.
        func two() async throws -> Project {
            _ = try await engine.open(stlURL)
            _ = try await engine.select([Selection(object: 0)])
            _ = try raw("objects.instances", ["delta": 1])
            let first = try await engine.transform(object: 0).offset
            return try await engine.setTransform(object: 0, instance: 1, offset: SIMD3(first[0] + 40, first[1], first[2]))
        }
        /// The same with the second instance on a second plate.
        func twoPlates() async throws -> Project {
            _ = try await two()
            let copy = try await engine.duplicatePlate(0)   // tells where the second plate lies
            let step = minus(places(copy, 1)[0], places(copy, 0)[0])
            _ = try await engine.undo()
            _ = try await engine.addPlate()
            let first = try await engine.transform(object: 0).offset
            return try await engine.setTransform(object: 0, instance: 1, offset: SIMD3(first[0] + step[0], first[1] + step[1], first[2]))
        }

        await attempt("Stückzahl 12 ergibt 11 Kopien und genau einen Rückgängig-Schritt") {
            _ = try await engine.open(stlURL)
            let before = try await engine.select([Selection(object: 0)])
            let batch = try await engine.duplicateSelection(total: 12, in: before)
            let back = try await engine.undo()
            let again = try await engine.redo()
            return batch.objects.count == 12 && batch.selection.count == 11 && !batch.copiesNeedReview(from: before)
                && back.objects == before.objects && again.objects == batch.objects
        }
        await attempt("Kopien lassen fremde Platten in Ruhe und beachten die Sperre") {
            _ = try await twoPlates()
            _ = try await engine.selectPlate(0)
            let all = try await engine.select([Selection(object: 0)])
            guard all.duplicationProblem != nil else { return false }
            _ = try await engine.select([Selection(object: 0, instance: 0)])
            let locked = try await engine.updatePlate(0, locked: true)
            guard locked.duplicationProblem != nil else { return false }
            do { _ = try await engine.duplicateSelection(total: 5, in: locked); return false }
            catch EngineError.core { }
            let one = try await engine.updatePlate(0, locked: false)
            guard one.duplicationProblem == nil else { return false }
            let after = try await engine.duplicateSelection(total: 5, in: one)
            return after.objects.count == 5 && after.objects[0] == one.objects[0] &&
                after.objects.dropFirst().allSatisfy { $0.instances.map(\.plate) == [0] }
        }
        await attempt("Duplizieren behält den Abstand der Instanzen") {
            let before = try await two()
            _ = try await engine.select([Selection(object: 0)])
            let after = try await engine.duplicateSelection()
            guard after.objects.count == 2 else { return false }
            let old = places(before, 0), new = places(after, 1)
            step("       alt=\(old) neu=\(new)")
            return new.count == 2 && near(minus(new[1], new[0]), minus(old[1], old[0])) && !near(new[0], old[0]) && near(places(after, 0)[1], old[1])
        }
        await attempt("Duplizieren einer Instanz kopiert nur diese") {
            _ = try await two()
            _ = try await engine.select([Selection(object: 0, instance: 1)])
            let after = try await engine.duplicateSelection()
            return after.objects.count == 2 && after.objects[1].instances.count == 1 && after.objects[0].instances.count == 2
        }
        await attempt("Duplizieren eines Teils bleibt im Objekt") {
            _ = try await engine.open(stlURL)
            _ = try await engine.select([Selection(object: 0, instance: 0, volume: 0)])
            let after = try await engine.duplicateSelection(copies: 2)
            step("       objekte=\(after.objects.count) teile=\(after.objects[0].volumes.count) auswahl=\(after.selection.count)")
            return after.objects.count == 1 && after.objects[0].volumes.count == 3 && after.selection.count == 2
        }
        await attempt("Zahlen für das ganze Objekt bewegen und drehen alle Instanzen gleich") {
            let before = places(try await two(), 0)
            let target = Selection(object: 0, instance: 0)
            let moved = places(try await engine.applyTransform(target, tool: .move, values: SIMD3(before[0][0] + 5, before[0][1] - 7, before[0][2]), whole: true), 0)
            _ = try await engine.applyTransform(target, tool: .rotate, values: SIMD3(0, 0, 90), whole: true)
            let turned = try await engine.transform(object: 0, instance: 1).rotation
            _ = try await engine.applyTransform(target, tool: .rotate, values: SIMD3(0, 0, 0))
            let kept = try await engine.transform(object: 0, instance: 1).rotation
            step("       versetzt=\(minus(moved[1], before[1])) gedreht=\(turned) einzeln=\(kept)")
            return near(minus(moved[1], before[1]), [5, -7, 0]) && abs(turned[2] - 90) < 0.1 && abs(kept[2] - 90) < 0.1
        }
        await attempt("Eine Instanz zu skalieren verschiebt die andere nicht") {
            let before = places(try await two(), 0)
            let after = try await engine.applyTransform(Selection(object: 0, instance: 1), tool: .scale, values: SIMD3(2, 2, 2))
            let low = try await engine.transform(object: 0, instance: 1).bboxMin
            step("       erste=\(places(after, 0)[0]) unten=\(low)")
            return near(places(after, 0)[0], before[0]) && abs(low[2]) < 0.01
        }
        await attempt("Platte löschen lässt Instanzen auf anderen Platten stehen, Rückgängig holt sie zurück") {
            let before = try await twoPlates()
            guard before.objects[0].instances.map(\.plate) == [0, 1] else { step("       \(before.objects[0].instances)"); return false }
            let after = try await engine.deletePlate(1)
            let back = try await engine.undo()
            return after.objects.count == 1 && after.objects[0].instances.count == 1 && after.plates.count == 1
                && back.plates.count == 2 && back.objects[0].instances.map(\.plate) == [0, 1]
        }
        await attempt("Erste Platte löschen rückt die zweite nach") {
            _ = try await twoPlates()
            let after = try await engine.deletePlate(0)
            return after.plates.count == 1 && after.objects.count == 1 && after.objects[0].instances.map(\.plate) == [0]
        }
        await attempt("Platte duplizieren nimmt nur mit, was darauf liegt") {
            _ = try await twoPlates()
            let after = try await engine.duplicatePlate(0)
            return after.objects.count == 2 && after.objects[1].instances.count == 1 && after.plates.count == 3
        }
        await attempt("Anordnen einer Platte lässt die andere in Ruhe, auch Ausgeschaltetes") {
            _ = try await twoPlates()
            _ = try raw("object.printable", ["obj": 0, "inst": 1, "printable": false])
            let before = try await engine.project()
            let after = try await engine.arrange(plate: 0)
            step("       vorher=\(before.objects[0].instances) nachher=\(after.objects[0].instances)")
            return !before.objects[0].instances[1].printable && near(places(before, 0)[1], places(after, 0)[1])
        }
        await attempt("Ausrichten ohne Auswahl nimmt nur die aktuelle Platte") {
            _ = try await twoPlates()
            for k in 0...1 { _ = try await engine.setTransform(object: 0, instance: k, rotation: SIMD3(35, 0, 0)) }
            _ = try await engine.selectPlate(0)
            _ = try await engine.select([])
            let before = [try await engine.transform(object: 0, instance: 0).rotation, try await engine.transform(object: 0, instance: 1).rotation]
            _ = try await engine.orient()
            let after = [try await engine.transform(object: 0, instance: 0).rotation, try await engine.transform(object: 0, instance: 1).rotation]
            step("       vorher=\(before) nachher=\(after)")
            return !near(before[0], after[0]) && near(before[1], after[1])
        }
        await attempt("Gesichert ist erst, was am Platz liegt") {
            func dirty() throws -> Bool { try raw("project.state")["dirty"] as? Bool ?? false }
            _ = try await two()
            let file = place.appendingPathComponent("a.3mf")
            let saved = try raw("project.save", ["path": file.path, "keep_dirty": true])
            let still = try dirty()
            _ = try raw("project.mark_saved")
            let clean = try dirty()
            _ = try raw("project.save", ["path": file.path, "keep_dirty": true])
            _ = try await engine.setTransform(object: 0, instance: 1, scale: SIMD3(2, 2, 2))
            _ = try raw("project.mark_saved")
            let changed = try dirty()
            step("       antwort=\(saved.keys.sorted().prefix(3)) offen=\(still) sauber=\(clean) danach geändert=\(changed)")
            return still && !clean && changed
        }
        #if os(Linux)
        // /dev/full takes nothing, like a full disk: the project must stay open and unsaved.
        await attempt("Voller Speicher beim Sichern vor dem Schließen bricht ab") {
            _ = try await two()
            var asked = 0
            tracker.answer = { question in
                switch question {
                case .message(let message) where message.buttons.count > 1: return ["id": .integer(message.buttons[0].id)]
                case .saveProject: asked += 1; return ["fd": .integer(Int(open("/dev/full", O_WRONLY)))]
                default: return nil
                }
            }
            defer { tracker.answer = dontSave }
            _ = try? raw("project.new")
            let now = try raw("project.state")
            step("       gefragt=\(asked) objekte=\((now["objects"] as? [Any])?.count ?? -1) offen=\(now["dirty"] ?? "?")")
            return asked == 1 && (now["objects"] as? [Any])?.count == 1 && now["dirty"] as? Bool == true
        }
        #endif
        guard failures.isEmpty else { fail("Kopien: \(failures.joined(separator: ", "))") }
