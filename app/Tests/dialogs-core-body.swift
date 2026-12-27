        // Answers of the app's dialogs against the real core. Inserted by app/check-editor.sh (MS_BODY).
        let standard = "0.20mm Standard @BBL H2D", own = standard + " - Angepasst"
        func change(_ loops: String) async throws { _ = try await engine.set(.process, key: "wall_loops", value: .scalar(loops)) }
        func loops() async throws -> String { "\(String(describing: try await engine.settings(.process).values["wall_loops"]))" }
        func choose(_ reply: [String: JSONValue]) {
            tracker.answer = { if case .unsavedChanges = $0 { reply } else { nil } }
        }
        let original = try await loops()
        try await change("7")
        let changed = try await loops()
        guard changed != original else { fail("Einstellung nicht geändert") }

        choose(["action": .string("cancel")])
        guard try await engine.selectPreset(.process, name: "0.16mm Balanced Quality @BBL H2D").canceled == true,
              try await loops() == changed else { fail("Abbrechen verwirft Änderungen") }
        step("OK    Abbrechen lässt alles, wie es war")

        choose(["action": .string("transfer")])
        let moved = try await engine.selectPreset(.process, name: "0.16mm Balanced Quality @BBL H2D")
        guard moved.print.name.hasPrefix("0.16mm"), try await loops() == changed else { fail("Mitnehmen: \(moved.print.name)") }
        step("OK    Änderungen mitnehmen")

        choose(["action": .string("discard")])
        let plain = try await engine.selectPreset(.process, name: standard)
        guard plain.print.name == standard, try await loops() == original else { fail("Verwerfen: \(plain.print.name)") }
        step("OK    Verwerfen")

        try await change("7")
        choose(["action": .string("save"), "name": .string(own), "to_project": .bool(false)])
        _ = try await engine.selectPreset(.process, name: "0.16mm Balanced Quality @BBL H2D")
        let names = try await engine.listPresets(.process).map(\.name)
        guard names.contains(own) else { fail("Eigenes Profil fehlt: \(names)") }
        _ = try await engine.selectPreset(.process, name: own)
        guard try await loops() == changed else { fail("Eigenes Profil ohne Änderung: \(try await loops())") }
        _ = try await engine.selectPreset(.process, name: standard)
        guard try await loops() == original else { fail("Orca-Profil wurde verändert") }
        step("OK    Als eigenes Profil speichern, Orca-Profil unverändert")

        // An own profile, saved by the user, must slice every file the same way.
        choose(["action": .string("discard")])
        let mine = "0,2 mm stabil"
        guard try await engine.checkPresetName(.process, name: mine).level == .ok,
              try await engine.checkPresetName(.process, name: standard).level == .error,
              try await engine.checkPresetName(.process, name: "a/b").level == .error else { fail("Namensprüfung") }
        try await change("5")
        guard try await !engine.settings(.process).dirty.isEmpty else { fail("Änderung nicht gemeldet") }
        let saved = try await engine.savePreset(.process, name: mine)
        guard saved.print.name == mine, saved.print.own, try await engine.settings(.process).dirty.isEmpty else { fail("Speichern: \(saved.print)") }
        guard try await engine.checkPresetName(.process, name: own).level == .warning else { fail("Überschreiben ohne Warnung") }
        try await change("6")
        _ = try await engine.savePreset(.process, name: mine)
        let six = try await loops()
        let files = FileManager.default.enumerator(at: dataURL, includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.lastPathComponent } ?? []
        guard files.contains(mine + ".json") else { fail("Profil liegt nicht auf der Platte") }
        // A project that brings its own settings, then the own profile on top.
        _ = try await engine.selectPreset(.process, name: standard)
        _ = try await engine.open(stlURL)
        try await change("2")
        let foreign = FileManager.default.temporaryDirectory.appendingPathComponent("fremd-\(UUID().uuidString).3mf")
        _ = try await engine.save(to: foreign)
        _ = try await engine.selectPreset(.process, name: mine)
        _ = try await engine.open(foreign)
        let brought = try await loops()
        let listed = try await engine.listPresets(.process).filter(\.own).map(\.name)
        tracker.asksSeen = []
        let picked = try await engine.selectPreset(.process, name: mine)
        guard brought != six, listed.contains(mine), picked.print.name == mine, try await loops() == six,
              try await engine.settings(.process).dirty.isEmpty else { fail("Eigenes Profil nach 3MF: \(brought) \(listed) \(picked.print.name)") }
        try? FileManager.default.removeItem(at: foreign)
        _ = try await engine.open(stlURL)
        guard try await loops() == six else { fail("Eigenes Profil gilt nicht für die nächste STL") }
        let after = try await engine.deleteSelectedPreset(.process)
        guard after.print.name != mine, try await !engine.listPresets(.process).contains(where: { $0.name == mine }) else { fail("Löschen: \(after.print.name)") }
        step("OK    Eigenes Profil speichern, für 3MF und STL nutzen, löschen (danach \(after.print.name))")

        // "Save before continuing": the app hands over an open file.
        _ = try await engine.open(stlURL)
        _ = try await engine.duplicateSelection()
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("sichern-\(UUID().uuidString).3mf")
        tracker.answer = { question in
            switch question {
            case .message(let message): ["id": .integer(message.buttons.first?.id ?? 0)]
            case .saveProject: ["fd": .integer(Int(Glibc.open(file.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)))]
            default: nil
            }
        }
        let empty = try await engine.newProject()
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        guard empty.canceled != true, empty.objects.isEmpty, size > 1000 else { fail("Sichern: \(size) Bytes, \(empty.objects.count) Objekte") }
        tracker.answer = nil
        guard try await !engine.open(file).objects.isEmpty else { fail("Gesichertes Projekt ist leer") }
        try? FileManager.default.removeItem(at: file)
        step("OK    Vorher sichern, \(size) Bytes, wieder geöffnet")
