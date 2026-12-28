        // Nothing gets lost and nothing outdated is printed. Inserted by app/check-editor.sh with MS_BODY=safety-core-body.swift.
        var failures: [String] = []
        func check(_ ok: Bool, _ name: String) { step((ok ? "OK    " : "FEHLT ") + name); if !ok { failures.append(name) } }
        func attempt(_ name: String, _ body: () async throws -> Bool) async {
            do { check(try await body(), name) } catch { check(false, "\(name): \(error)") }
        }
        func raw(_ command: String, _ arguments: String) throws -> [String: Any] {
            let data = try transport.call(command, arguments: Data(arguments.utf8))
            let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
            return answer["ok"] as? [String: Any] ?? answer
        }
        /// "Save before continuing?" is answered with no, otherwise Orca stops before it opens anything.
        var colourQuestions = 0
        func answer(_ question: EngineQuestion) -> [String: JSONValue]? {
            switch question {
            case .other("texture_import", _): colourQuestions += 1; return ["action": .string("cancel")]
            case .message(let message) where message.buttons.count > 1: return ["id": .integer(message.buttons[1].id)]
            default: return nil
            }
        }
        tracker.answer = answer
        func sliceOnly(_ plate: Int) async throws {
            tracker.reset()
            guard try await engine.slice(plate: plate) == .started, tracker.doneSem.wait(timeout: .now() + 45) == .success,
                  tracker.errors.isEmpty else { fail("Slicen von Platte \(plate): \(tracker.errors)") }
        }
        let place = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: place) }
        func names(_ project: Project) -> [String] { project.objects.map(\.name) }

        // A coloured cube asks what to do with the colours, the broken file cannot be read at all.
        let corners = [[0, 0, 0], [20, 0, 0], [20, 20, 0], [0, 20, 0], [0, 0, 20], [20, 0, 20], [20, 20, 20], [0, 20, 20]]
        let sides = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]]
        let lines = corners.enumerated().map { "v \($1[0]) \($1[1]) \($1[2])" + ($0 < 4 ? " 1 0 0" : " 0 0 1") }
            + sides.flatMap { ["f \($0[0] + 1) \($0[1] + 1) \($0[2] + 1)", "f \($0[0] + 1) \($0[2] + 1) \($0[3] + 1)"] }
        let coloured = place.appendingPathComponent("bunt.obj"), broken = place.appendingPathComponent("kaputt.3mf")
        try Data(lines.joined(separator: "\n").utf8).write(to: coloured)
        try Data("not a zip file".utf8).write(to: broken)

        _ = try await engine.open(stlURL)
        let twoPlates = try await engine.addPlate()
        _ = try await engine.updatePlate(twoPlates.plates.count - 1, name: "Zweite")
        for (name, file) in [("Abbruch im Farbdialog", coloured), ("Unlesbare 3MF", broken)] {
            await attempt("\(name) lässt das offene Projekt stehen") {
                let before = try await engine.project()
                colourQuestions = 0
                let after = try await engine.open(file), now = try await engine.project()
                step("       gefragt=\(colourQuestions) canceled=\(after.canceled ?? false) objekte=\(names(now)) platten=\(now.plates.map(\.name))")
                return after.canceled == true && colourQuestions == (file == coloured ? 1 : 0) && names(now) == names(before) && !now.objects.isEmpty
                    && now.plates.map(\.name) == before.plates.map(\.name) && now.canUndo == before.canUndo
            }
        }
        await attempt("Danach öffnet ein gutes Modell ganz normal") {
            let project = try await engine.open(stlURL)
            return project.canceled != true && project.objects.count == 1 && project.plates.count == 1
        }

        await attempt("Ein leeres Projekt lässt sich sichern und wieder öffnen") {
            let file = place.appendingPathComponent("leer.3mf")
            _ = try await engine.open(stlURL)
            _ = try await engine.select([Selection(object: 0, instance: 0)])
            _ = try await engine.deleteSelection()
            try await engine.saveCopy(to: file)
            _ = try await engine.open(stlURL)
            let empty = try await engine.open(file)
            return empty.canceled != true && empty.objects.isEmpty
        }

        // Pauses belong to their project.
        let layers = "[0.2,0.4,0.6,0.8,1.0]"
        func ticks() throws -> Int { (try raw("ticks.get", "{\"plate\":0,\"layers\":\(layers),\"layer\":2}")["ticks"] as? [Any])?.count ?? -1 }
        await attempt("Pause bleibt nicht im nächsten Projekt") {
            _ = try raw("ticks.change", "{\"plate\":0,\"layers\":\(layers),\"layer\":2,\"what\":\"pause\"}")
            let set = try ticks()
            _ = try await engine.discardProject()
            _ = try await engine.importModels([stlURL])
            let left = try ticks()
            step("       vorher=\(set) danach=\(left)")
            return set == 1 && left == 0
        }

        // Two plates with two filaments each, the prime tower of the second one is moved.
        _ = try await engine.open(stlURL)
        if try await engine.presets().filaments.count < 2 { _ = try await engine.addFilament() }
        _ = try await engine.importModels([stlURL])
        _ = try await engine.assignFilament(2, to: Selection(object: 1, instance: 0))
        _ = try await engine.arrange(plate: 0)
        _ = try await engine.duplicatePlate(0)
        /// Mean place of the prime tower in the G-code of a plate.
        func tower(_ plate: Int) async throws -> SIMD2<Double> {
            let file = place.appendingPathComponent("p\(plate).gcode")
            try await engine.export(.gcode(plate: plate), to: file)
            var inside = false, sum = SIMD2(0.0, 0.0), count = 0.0
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                if line.hasPrefix("; FEATURE:") || line.hasPrefix(";TYPE:") { inside = line.contains("Prime tower") || line.contains("Wipe tower") }
                guard inside, line.hasPrefix("G1 ") else { continue }
                var x: Double?, y: Double?, extrudes = false
                for word in line.split(separator: " ") {
                    if word.hasPrefix("X") { x = Double(word.dropFirst()) }
                    if word.hasPrefix("Y") { y = Double(word.dropFirst()) }
                    if word.hasPrefix("E"), let e = Double(word.dropFirst()), e > 0 { extrudes = true }
                }
                if extrudes, let x, let y { sum += SIMD2(x, y); count += 1 }
            }
            guard count > 0 else { fail("Kein Spülturm im G-Code von Platte \(plate)") }
            return sum / count
        }
        await attempt("Spülturm auf Platte 2 steht dort, wo er hingeschoben wurde") {
            try await sliceOnly(1)
            let before = try await tower(1)
            _ = try raw("wipe_tower.move", "{\"plate\":1,\"delta\":[-30,-25,0]}")
            try await sliceOnly(1)
            let moved = try await tower(1) - before
            step("       verschoben um \(moved)")
            return abs(moved.x + 30) < 2 && abs(moved.y + 25) < 2
        }
        await attempt("Rückgängig stellt den Spülturm zurück") {
            let moved = try await tower(1)
            _ = try await engine.undo()
            try await sliceOnly(1)
            let back = try await tower(1) - moved
            step("       zurück um \(back)")
            return abs(back.x - 30) < 2 && abs(back.y - 25) < 2
        }

        await attempt("Geändertes Profil macht alle Platten veraltet, neu geslict gilt nur eine") {
            try await sliceOnly(0)
            try await sliceOnly(1)
            let both = try await engine.project().plates.map(\.sliced)
            _ = try await engine.set(.process, key: "wall_loops", value: .scalar("4"))
            let none = try await engine.project().plates.map(\.sliced)
            try await sliceOnly(1)
            let one = try await engine.project().plates.map(\.sliced)
            step("       beide=\(both) geändert=\(none) neu=\(one)")
            return both == [true, true] && none == [false, false] && one == [false, true]
        }

        // The temperature tower writes its temperature into the filament profile.
        func temperature() async throws -> String { String(describing: try await engine.settings(.filament).values["nozzle_temperature"]) }
        await attempt("Kalibrierung hinterlässt keine Testtemperatur") {
            let before = try await temperature()
            let run = try await engine.runCalibration(.temperature, values: ["filament_type": .integer(0), "start": .string("235"), "end": .string("195"), "step": .string("5")])
            let during = try await temperature()
            _ = try await engine.discardProject()
            let after = try await temperature()
            step("       angenommen=\(run.accepted) vorher=\(before) Test=\(during) danach=\(after)")
            return run.accepted && during != before && after == before
        }
        guard failures.isEmpty else { fail("Sicherheit: \(failures.joined(separator: ", "))") }
