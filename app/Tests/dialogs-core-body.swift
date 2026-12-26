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
