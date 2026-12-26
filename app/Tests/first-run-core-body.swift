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
