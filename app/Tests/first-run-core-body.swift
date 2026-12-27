        // First start like on the device: empty data folder, no printer. Inserted by app/check-first-run.sh.
        func timed(_ name: String, since: Date) { step(String(format: "      %@: %.1f s", name, Date().timeIntervalSince(since))) }
        let before = try await engine.presets()
        step("Vorher: \(before.printer.name) | Modell \(before.printer.printerModel ?? "-")")
        guard engine.info.firstRun else { fail("Kein erster Start") }

        _ = try await engine.open(stlURL)
        tracker.reset()
        let state0 = try? await engine.slice(plate: 0)
        if state0 == .started { _ = tracker.doneSem.wait(timeout: .now() + 60) }
        step("      Slicen ohne Drucker: \(tracker.errors.first ?? "\(String(describing: state0))")")
        guard !tracker.errors.isEmpty || state0 != .started else { fail("Ohne Drucker sollte der Fehler vom Gerät auftreten") }

        try await engine.setDarkMode(true)
        step("OK    Dunkelmodus angenommen")
        var t = Date()
        let models = try await engine.printerModels()
        timed("Modelle laden", since: t)
        guard models.contains(where: { $0.model == "Bambu Lab H2D" }), !models.contains(where: \.installed) else { fail("Modelle: \(models)") }
        for name in ["094", "093", "00M", "03W", "01P", "01S", "22E", "039", "030"].compactMap({ BambuModel.name(serial: $0 + "X") }) {
            guard models.contains(where: { $0.model == name }) else { fail("Unbekanntes Modell: \(name)") }
        }
        t = Date()
        let ready = try await engine.setUpPrinter(model: "Bambu Lab H2D", nozzle: 0.4)
        timed("H2D einrichten", since: t)
        step("Nachher: \(ready.printer.name) | \(ready.print.name) | \(ready.filaments.map(\.name)) | Düsen \(ready.extruders)")
        guard ready.printer.name == "Bambu Lab H2D 0.4 nozzle", ready.extruders == 2, ready.print.compatible,
              ready.filaments.allSatisfy(\.compatible) else { fail("H2D falsch eingerichtet") }
        let filaments = try await engine.listPresets(.filament)
        step("Filamentprofile: \(filaments.count), Bambu: \(filaments.filter { $0.name.hasPrefix("Bambu ") }.count)")
        for need in ["Bambu PETG HF @BBL H2D", "Bambu PLA Basic @BBL H2D", "Bambu TPU 95A HF @BBL H2D"] {
            guard filaments.contains(where: { $0.name.hasPrefix(need) }) else { fail("Filament fehlt: \(need)") }
        }
        let kept = try await engine.project()
        guard kept.objects.count == 1 else { fail("Modell ging beim Einrichten verloren") }
        tracker.reset()
        _ = try await engine.slice(plate: 0)
        guard tracker.doneSem.wait(timeout: .now() + 60) == .success, tracker.errors.isEmpty, tracker.lastResult != nil else {
            fail("Slicen nach dem Einrichten: \(tracker.errors)")
        }
        step("OK    Slicen mit H2D")
        t = Date()
        let second = try await engine.setUpPrinter(model: "Bambu Lab X1 Carbon", nozzle: 0.6)
        timed("Zweiter Drucker", since: t)
        guard second.printer.name == "Bambu Lab X1 Carbon 0.6 nozzle" else { fail("X1C: \(second.printer.name)") }
        let both = try await engine.printerModels().filter(\.installed).map(\.model).sorted()
        guard both == ["Bambu Lab H2D", "Bambu Lab X1 Carbon"] else { fail("Installiert: \(both)") }
        t = Date()
        let back = try await engine.setUpPrinter(model: "Bambu Lab H2D")
        timed("Zurück zum H2D", since: t)
        guard back.printer.name == "Bambu Lab H2D 0.4 nozzle" else { fail("Zurück: \(back.printer.name)") }
        // Other makers: their profiles are named differently and they need plain G-code.
        let everyone = try await engine.printerModels()
        step("Modelle: \(everyone.count) von \(Set(everyone.map(\.maker)).count) Herstellern, zuerst \(everyone[0].maker)")
        guard everyone.count > 400, everyone[0].maker == "Bambu Lab" else { fail("Hersteller fehlen") }
        let names = (ProcessInfo.processInfo.environment["MS_PRINTERS"] ?? "Prusa MK4S HF|Creality K1|Snapmaker U1|Voron 2.4 300").split(separator: "|").map(String.init)
        for name in names {
            guard everyone.contains(where: { $0.model == name }) else { fail("Modell fehlt: \(name), ähnlich: \(everyone.filter { $0.model.contains(name.prefix(5)) }.map(\.model))") }
            t = Date()
            let other = try await engine.setUpPrinter(model: name)
            guard other.printer.printerModel == name, other.print.compatible, try await engine.printerIsSetUp() else { fail("\(name): \(other.printer.name), \(other.print.name)") }
            tracker.reset()
            _ = try await engine.slice(plate: 0)
            guard tracker.doneSem.wait(timeout: .now() + 60) == .success, tracker.errors.isEmpty else { fail("\(name) slicen: \(tracker.errors)") }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).gcode")
            try await engine.export(.gcode(plate: 0), to: file)
            let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
            try FileManager.default.removeItem(at: file)
            let moves = text.components(separatedBy: "\nG1 ").count
            step("      \(name): \(other.printer.name) | \(other.print.name) | \(other.filaments.map(\.name)) | \(moves) Bewegungen")
            guard moves > 500 else { fail("\(name): kein G-Code") }
            // Tool changers: two parts with the first and the last tool must bring both tools into the G-code.
            if other.extruders >= 3 {
                // Objects are addressed by their place in the list.
                _ = try await engine.select([.init(object: 0)])
                let doubled = try await engine.duplicateSelection()
                guard doubled.objects.count == 2 else { fail("Verdoppeln: \(doubled.objects.count)") }
                _ = try await engine.assignFilament(other.extruders, to: .init(object: 1))
                _ = try await engine.arrange(plate: 0)
                tracker.reset()
                _ = try await engine.slice(plate: 0)
                guard tracker.doneSem.wait(timeout: .now() + 60) == .success, tracker.errors.isEmpty else { fail("\(name) mit zwei Werkzeugen: \(tracker.errors)") }
                try await engine.export(.gcode(plate: 0), to: file)
                let lines = Set(try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map { $0.split(separator: " ").first.map(String.init) ?? "" })
                try FileManager.default.removeItem(at: file)
                let tools = lines.filter { $0.range(of: "^T[0-9]+$", options: .regularExpression) != nil }.sorted()
                step("      \(name): \(other.extruders) Werkzeuge, im G-Code \(tools)")
                guard tools.contains("T0"), tools.contains("T\(other.extruders - 1)") else { fail("\(name): Werkzeuge fehlen") }
                _ = try await engine.select([.init(object: 1)])
                _ = try await engine.deleteSelection()
            }
            timed("Einrichten, slicen, exportieren", since: t)
        }
