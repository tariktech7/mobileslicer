        // How long the 3D view takes for a large model, and whether it can be seen from below. Inserted by app/check-speed.sh.
        // INCLUDE gl-core-helper.swift
        _ = try await engine.setUpPrinter(model: "Bambu Lab H2D", nozzle: 0.4)   // with its real plate
        // Speed with a large model: marking it as selected must not cost much more than drawing it.
        do {
            let rings = 500, parts = 500   // 500,000 triangles
            var stl = Data(count: 80)
            withUnsafeBytes(of: UInt32(rings * parts * 2).littleEndian) { stl.append(contentsOf: $0) }
            func point(_ ring: Int, _ part: Int) -> [Float] {
                let a = Double.pi * Double(ring) / Double(rings), b = 2 * Double.pi * Double(part % parts) / Double(parts)
                return [Float(30 * sin(a) * cos(b)), Float(30 * sin(a) * sin(b)), Float(30 - 30 * cos(a))]
            }
            for ring in 0..<rings {
                for part in 0..<parts {
                    let a = point(ring, part), b = point(ring + 1, part), c = point(ring + 1, part + 1), d = point(ring, part + 1)
                    for corners in [[a, b, c], [a, c, d]] {
                        ([0, 0, 0] + corners.flatMap { $0 } as [Float]).withUnsafeBytes { stl.append(contentsOf: $0) }
                        stl.append(contentsOf: [0, 0])
                    }
                }
            }
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("kugel-\(UUID().uuidString).stl")
            try stl.write(to: file)
            _ = try await engine.discardProject()
            let opened = try await engine.importModels([file])
            try? FileManager.default.removeItem(at: file)
            gl.renew()
            orca_vp_ui_scale(2)
            orca_vp_preview(false, 0); orca_vp_view("iso"); orca_vp_zoom_to("all")
            /// Middle time of a frame in ms, until the picture is really finished.
            func speed() -> Double {
                gl.use()
                var times: [Double] = []
                for _ in 0..<9 {
                    orca_vp_orbit(3, 0)
                    let began = Date()
                    _ = orca_gl_draw()
                    gl.fn(gl.gles, "glFinish", (@convention(c) () -> Void).self)()
                    times.append(Date().timeIntervalSince(began) * 1000)
                }
                return times.sorted()[4]
            }
            _ = try await engine.select([]); _ = speed()
            let plain = speed()
            _ = try await engine.select([Selection(object: 0, instance: 0)])
            let selected = speed()
            _ = gl.shot("18-grosses-modell")
            step(String(format: "ZEIT großes Modell (%d Dreiecke): %.0f ms, ausgewählt %.0f ms", opened.objects.first?.facets ?? 0, plain, selected))
            guard selected < plain * 2.5 else { fail("Der Auswahlrahmen bremst große Modelle") }
            // From below the plate is out of the way, as in Orca: the model covers as much of the picture as from above.
            func model(_ view: String, orbit: Double, _ name: String) -> Int {
                orca_vp_view(view); orca_vp_zoom_to("selection"); orca_vp_zoom(0.4, 450, 450); orca_vp_orbit(100, orbit)
                let px = gl.shot(name)
                return stride(from: 0, to: px.count, by: 4).count { Int(px[$0 + 1]) > Int(px[$0]) + 25 && Int(px[$0 + 2]) > Int(px[$0]) + 15 }
            }
            let above = model("front", orbit: 130, "19-von-oben"), below = model("front", orbit: -130, "20-von-unten")
            step("Modell im Bild: von oben \(above), von unten \(below) Bildpunkte")
            guard above > 5000, Double(below) > Double(above) * 0.8 else { fail("Die Platte verdeckt das Modell von unten") }
        }
