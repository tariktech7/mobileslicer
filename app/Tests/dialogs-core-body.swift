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

        // The app keeps projects by itself: nothing may get lost, be renamed or ask questions.
        tracker.asksSeen = []
        let library = ProjectLibrary(folder: FileManager.default.temporaryDirectory.appendingPathComponent("projekte-\(UUID().uuidString)"))
        // A wide plate on a thin post, so that the slicer has something to warn about.
        func box(_ x: ClosedRange<Double>, _ y: ClosedRange<Double>, _ z: ClosedRange<Double>) -> String {
            let c = [x.lowerBound, x.upperBound], d = [y.lowerBound, y.upperBound], e = [z.lowerBound, z.upperBound]
            func v(_ i: Int) -> String { "vertex \(c[i & 1]) \(d[i >> 1 & 1]) \(e[i >> 2])" }
            return [[0,2,1],[1,2,3],[4,5,6],[5,7,6],[0,1,4],[1,5,4],[2,6,3],[3,6,7],[0,4,2],[2,4,6],[1,3,5],[3,7,5]]
                .map { "facet normal 0 0 0\nouter loop\n" + $0.map(v).joined(separator: "\n") + "\nendloop\nendfacet\n" }.joined()
        }
        let table = FileManager.default.temporaryDirectory.appendingPathComponent("tisch.stl")
        try ("solid t\n" + box(0...50, 0...50, 20...24) + box(20...30, 20...30, 0...20) + "endsolid t\n").write(to: table, atomically: true, encoding: .utf8)
        _ = try await engine.open(table)
        _ = try await engine.duplicateSelection()
        try await change("4")
        let before = try await engine.project()
        let entry = SavedProject(id: UUID(), name: "Mein Tisch", printer: nil, plates: before.plates.count)
        try await library.store(entry) { file, picture in
            try await engine.saveCopy(to: file)
            guard try await engine.writePicture(of: file, to: picture) else { fail("Kein Bild im Projekt") }
        }
        guard try Data(contentsOf: library.picture(entry.id)).prefix(4) == Data([0x89, 0x50, 0x4E, 0x47]) else { fail("Bild ist kein PNG") }
        guard try await engine.project().project == before.project else { fail("Sichern benennt das Projekt um") }
        try await library.store(entry) { file, _ in try await engine.saveCopy(to: file, pictures: false) }
        guard try await engine.project().dirty else { fail("Gilt schon vor der Bestätigung als gesichert") }
        _ = try await engine.markSaved()
        _ = try await engine.open(stlURL)
        guard try await engine.project().objects.count == 1 else { fail("Anderes Projekt nicht geöffnet") }
        // The app saves every project before it opens the next one.
        try await engine.saveCopy(to: table.deletingLastPathComponent().appendingPathComponent("anderes.3mf"))
        _ = try await engine.markSaved()
        let back = try await engine.open(library.file(entry.id), name: "Mein Tisch.3mf")
        guard back.objects.count == before.objects.count, back.objects.map(\.name) == before.objects.map(\.name), back.project == "Mein Tisch",
              "\(String(describing: try await engine.settings(.process).values["wall_loops"]))".contains("4") else { fail("Zurückgeholt: \(tracker.asksSeen) \(String(describing: back.canceled)) \(back.project) \(back.objects.map(\.name))") }
        guard tracker.asksSeen.isEmpty else { fail("Fragt beim Wechseln: \(tracker.asksSeen)") }
        step("OK    Automatisch gesichert, gewechselt und mit Einstellungen zurückgeholt, ohne Rückfrage")

        // The hint about overhangs has to come with the answer whether supports help, and must be gone with supports.
        func hints(support: String) async throws -> [Bool] {
            _ = try await engine.set(.process, key: "enable_support", value: .scalar(support))
            tracker.reset()
            guard try await engine.slice(plate: 0) == .started, tracker.doneSem.wait(timeout: .now() + 50) == .success,
                  tracker.errors.isEmpty else { fail("Tisch slicen: \(tracker.errors)") }
            step("       Stützen \(support): \(tracker.warnings) \(tracker.lastResult?.warnings ?? [])")
            return tracker.warnings.filter { !$0.text.isEmpty }.map(\.needsSupport)
        }
        guard try await hints(support: "0").contains(true) else { fail("Kein Hinweis auf Stützen") }
        guard try await !hints(support: "1").contains(true) else { fail("Hinweis trotz Stützen") }
        step("OK    Hinweis auf fehlende Stützen, mit Stützen verschwindet er")
        try? library.delete(entry.id)
        try? FileManager.default.removeItem(at: table)
