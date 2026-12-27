        // Draws the 3D view like the app does and saves pictures. Inserted by app/check-preview.sh.
        final class GL: @unchecked Sendable {
            typealias P = UnsafeMutableRawPointer
            let egl = dlopen("libEGL.so.1", RTLD_NOW), gles = dlopen("libGLESv2.so.2", RTLD_NOW)
            let display: P
            var config: P?
            var context: P?, surface: P?
            let size: Int32 = 900
            func fn<T>(_ lib: P?, _ name: String, _ type: T.Type) -> T { unsafeBitCast(dlsym(lib, name)!, to: type) }
            init() {
                display = fnStatic(egl, "eglGetDisplay", (@convention(c) (P?) -> P?).self)(nil)!
                _ = fn(egl, "eglInitialize", (@convention(c) (P, P?, P?) -> UInt32).self)(display, nil, nil)
                _ = fn(egl, "eglBindAPI", (@convention(c) (UInt32) -> UInt32).self)(0x30A0)
                var count: Int32 = 0
                let wanted: [Int32] = [0x3033, 1, 0x3040, 0x40, 0x3024, 8, 0x3023, 8, 0x3022, 8, 0x3021, 8, 0x3025, 24, 0x3026, 8, 0x3038]
                _ = fn(egl, "eglChooseConfig", (@convention(c) (P, UnsafePointer<Int32>, UnsafeMutablePointer<P?>, Int32, UnsafeMutablePointer<Int32>) -> UInt32).self)(display, wanted, &config, 1, &count)
            }
            /// A fresh context, as when SwiftUI replaces the view.
            func renew() {
                context = fn(egl, "eglCreateContext", (@convention(c) (P, P?, P?, UnsafePointer<Int32>) -> P?).self)(display, config, nil, [0x3098, 3, 0x30FB, 0, 0x3038])
                surface = fn(egl, "eglCreatePbufferSurface", (@convention(c) (P, P?, UnsafePointer<Int32>) -> P?).self)(display, config, [0x3057, size, 0x3056, size, 0x3038])
                use(); orca_gl_created(); orca_gl_resize(size, size)
            }
            func use() { _ = fn(egl, "eglMakeCurrent", (@convention(c) (P, P?, P?, P?) -> UInt32).self)(display, surface, surface, context) }
            func shot(_ name: String) -> [UInt8] {
                use()
                for _ in 0..<4 { _ = orca_gl_draw() }
                var px = [UInt8](repeating: 0, count: Int(size * size) * 4)
                fn(gles, "glReadPixels", (@convention(c) (Int32, Int32, Int32, Int32, UInt32, UInt32, P) -> Void).self)(0, 0, size, size, 0x1908, 0x1401, &px)
                let version = fn(gles, "glGetString", (@convention(c) (UInt32) -> UnsafePointer<CChar>?).self)(0x1F02).map { String(cString: $0) } ?? "kein Kontext"
                step("BILD \(name): \(version) glError=\(fn(gles, "glGetError", (@convention(c) () -> UInt32).self)())")
                try? Data(px).write(to: URL(fileURLWithPath: "\(ProcessInfo.processInfo.environment["MS_SHOTS"] ?? "/tmp")/\(name).rgba"))
                return px
            }
        }
        func fnStatic<T>(_ lib: UnsafeMutableRawPointer?, _ name: String, _ type: T.Type) -> T { unsafeBitCast(dlsym(lib, name)!, to: type) }
        let gl = GL()
        guard try await !engine.printerIsSetUp() else { fail("Platzhalter-Drucker gilt als eingerichtet") }
        if let file = ProcessInfo.processInfo.environment["MS_FILES"]?.split(separator: "|").first {
            // Like the app: open a copy and delete it. The project brings its own printer profile.
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent("kopie-\(UUID().uuidString).3mf")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: String(file)), to: copy)
            _ = try await engine.open(copy)
            try FileManager.default.removeItem(at: copy)
            step("Projektdrucker: \(try await engine.presets().printer.name)")
            guard try await !engine.printerIsSetUp() else { fail("Nicht eingerichteter Projektdrucker wurde nicht erkannt") }
        }
        _ = try await engine.setUpPrinter(model: "Bambu Lab H2D", nozzle: 0.4)
        guard try await engine.printerIsSetUp() else { fail("H2D gilt als nicht eingerichtet") }
        if ProcessInfo.processInfo.environment["MS_FILES"] == nil {
            _ = try await engine.open(stlURL)
            _ = try await engine.addPlate(); _ = try await engine.addPlate(); _ = try await engine.selectPlate(0)
        }
        gl.renew(); orca_vp_preview(false, 0); orca_vp_zoom_to("bed"); _ = gl.shot("1-bearbeiten")
        // The selection must be visible: outline in blue, on blue filament in orange.
        func outline(_ px: [UInt8], blue: Bool) -> Int {
            var n = 0
            for i in stride(from: 0, to: px.count, by: 4) {
                let low = blue ? px[i] : px[i + 2], high = blue ? px[i + 2] : px[i], green = px[i + 1]
                if low < 20, high > 240, green > 109, green < 141 { n += 1 }
            }
            return n
        }
        orca_vp_ui_scale(2)
        _ = try await engine.select([]); orca_vp_zoom_to("all")
        let plain = outline(gl.shot("5-nicht-gewaehlt"), blue: true)
        _ = try await engine.select([Selection(object: 0)])
        let marked = outline(gl.shot("6-gewaehlt"), blue: true)
        if ProcessInfo.processInfo.environment["MS_FILES"] == nil {
            _ = try await engine.addShape(.cylinder, as: .negative, to: Selection(object: 0, instance: 0))
            orca_vp_zoom_to("all")
            let part = outline(gl.shot("7-negativteil"), blue: true)
            _ = try await engine.undo()
            _ = try await engine.setFilamentColor("#0060FF", slot: 0)
            _ = try await engine.select([Selection(object: 0)])
            let orange = outline(gl.shot("8-blaues-filament"), blue: false)
            step("Bildpunkte Umriss: ohne \(plain), Objekt \(marked), Negativteil \(part), blaues Filament \(orange)")
            // Drag like a finger does and write the result into the project.
            func drag(from: (Double, Double), by: (Double, Double)) async throws -> Bool {
                guard orca_vp_drag_start(from.0, from.1) else { return false }
                for part in 1...4 { orca_vp_drag_move(from.0 + by.0 * Double(part) / 4, from.1 + by.1 * Double(part) / 4) }
                guard let text = orca_vp_drag_end() else { return false }
                defer { orca_string_free(text) }
                return try await engine.commitDrag(String(cString: text)) != nil
            }
            /// The middle of a handle, found by its colour. glReadPixels starts at the bottom.
            func handle(_ px: [UInt8], _ match: (Int, Int, Int) -> Bool) -> (Double, Double)? {
                var x = 0, y = 0, n = 0
                for i in stride(from: 0, to: px.count, by: 4) where match(Int(px[i]), Int(px[i + 1]), Int(px[i + 2])) {
                    x += i / 4 % 900; y += 899 - i / 4 / 900; n += 1
                }
                return n > 60 ? (Double(x) / Double(n), Double(y) / Double(n)) : nil
            }
            let cube = Selection(object: 0, instance: 0)
            orca_vp_view("iso"); orca_vp_zoom_to("bed")
            _ = gl.shot("9-platte")
            let before = try await engine.absoluteTransform(cube)
            var middle: (Double, Double)?
            search: for y in stride(from: 40.0, to: 860, by: 6) {
                for x in stride(from: 40.0, to: 860, by: 6) where orca_vp_drag_start(x, y) {
                    if let text = orca_vp_drag_end() { orca_string_free(text) }
                    middle = (x, y); break search
                }
            }
            guard let middle, try await drag(from: middle, by: (60, 0)) else { fail("Objekt lässt sich nicht ziehen") }
            let after = try await engine.absoluteTransform(cube)
            step("Mit dem Finger verschoben: \(before.offset) -> \(after.offset)")
            guard after.offset[0] > before.offset[0] + 5 else { fail("Verschieben kommt nicht im Projekt an") }

            _ = try await engine.undo(); _ = try await engine.select([cube])
            orca_vp_view("iso"); orca_vp_zoom_to("selection"); orca_vp_zoom(0.45, 450, 450)
            try await engine.setGizmo(.scale)
            var picture = gl.shot("10-skalieren")
            // Z is the topmost arrow, blue. The cubes for all axes are cyan.
            func blue(_ r: Int, _ g: Int, _ b: Int) -> Bool { b > 110 && r < 90 && g < 125 && b > g + 60 }
            guard let z = handle(picture, blue) else { fail("Z-Pfeil fehlt") }
            let small = try await engine.absoluteTransform(cube)
            step("Griff Z bei \(z)")
            guard try await drag(from: z, by: (0, -80)) else { fail("Z-Pfeil lässt sich nicht ziehen") }
            let tall = try await engine.absoluteTransform(cube)
            step("Z gezogen: \(small.size) -> \(tall.size)")
            guard tall.size[2] > small.size[2] + 1, abs(tall.size[0] - small.size[0]) < 0.01, abs(tall.bboxMin[2]) < 0.01 else { fail("Z-Pfeil skaliert falsch") }
            _ = try await engine.undo(); _ = try await engine.select([cube]); try await engine.setGizmo(.scale)
            picture = gl.shot("11-skalieren-gleich")
            var cyan: (Double, Double)?
            for i in stride(from: 0, to: picture.count, by: 4) {
                let r = Int(picture[i]), g = Int(picture[i + 1]), b = Int(picture[i + 2])
                guard r < 40, g > 120, abs(g - b) < 12 else { continue }
                cyan = (Double(i / 4 % 900), Double(899 - i / 4 / 900) - 6); break   // the lowest one, nearest to the viewer
            }
            guard let cyan, try await drag(from: cyan, by: (0, 60)) else { fail("Griff für alle Achsen fehlt") }
            let even = try await engine.absoluteTransform(cube)
            step("Gleichmäßig gezogen: \(even.size) bei \(cyan)")
            let ratios: [Double] = (0..<3).map { even.size[$0] / small.size[$0] }
            guard ratios[0] > 1.02, abs(ratios[1] - ratios[0]) < 0.001, abs(ratios[2] - ratios[0]) < 0.001 else { fail("Nicht gleichmäßig") }
            // Rings: seen from above only the Z ring is a circle. Turn along it and note where it holds.
            _ = try await engine.undo(); _ = try await engine.select([cube])
            orca_vp_view("top"); orca_vp_zoom_to("selection"); orca_vp_zoom(0.4, 450, 450)
            try await engine.setGizmo(.rotate)
            picture = gl.shot("12-drehen")
            var left = 900, right = 0, top = 900, bottom = 0
            for i in stride(from: 0, to: picture.count, by: 4) {
                let r = Int(picture[i]), g = Int(picture[i + 1]), b = Int(picture[i + 2])
                guard r < 90, b > 180, b > g + 60 else { continue }
                let x = i / 4 % 900, y = 899 - i / 4 / 900
                guard (200..<665).contains(x), (200..<700).contains(y) else { continue }   // not the view cube, not the handle
                left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
            }
            let radius = Double(bottom - top) / 2, cx = Double(left) + radius, cy = Double(top) + radius
            step("Ring Z: Mitte \(cx) \(cy), Radius \(radius)")
            // Outside of the ring, where the desktop does not snap at all.
            func at(_ degrees: Double, _ r: Double) -> (Double, Double) { (cx + r * cos(degrees * .pi / 180), cy - r * sin(degrees * .pi / 180)) }
            let start = at(200, radius)
            guard radius > 60, orca_vp_drag_start(start.0, start.1) else { fail("Ring lässt sich nicht greifen") }
            var seen: [Int: Double] = [:]
            for turn in stride(from: 0, through: 94, by: 1) {
                let p = at(200 + Double(turn), radius * 1.5)
                orca_vp_drag_move(p.0, p.1)
                var value = 0.0
                guard orca_vp_drag_value(&value) == 6 else { fail("Kein Wert beim Drehen") }
                seen[turn] = value
            }
            _ = gl.shot("13-drehen-90")
            step("Drehen: 60 -> \(seen[60]!), 82 -> \(seen[82]!), 87 -> \(seen[87]!), 94 -> \(seen[94]!)")
            guard abs(seen[60]! - 60) < 3, seen[82]! < 89.9, abs(seen[87]! - 90) < 1e-6, abs(seen[94]! - 90) < 1e-6 else { fail("Rastet nicht bei 90 Grad ein") }
            guard let text = orca_vp_drag_end() else { fail("Drehen ohne Ergebnis") }
            let turned = String(cString: text); orca_string_free(text)
            guard try await engine.commitDrag(turned) != nil else { fail("Drehen kommt nicht im Projekt an") }
            let quarter = try await engine.absoluteTransform(cube)
            step("Gedreht: \(quarter.rotation), Größe \(quarter.size)")
            guard abs(abs(quarter.rotation[2]) - 90) < 0.01 else { fail("Drehung falsch") }
            try await engine.setGizmo(.move)
            orca_vp_view("iso"); _ = gl.shot("14-verschieben")
            try await engine.setGizmo(.none)
            _ = try await engine.undo()
            guard plain < 20, marked > 400, part > 400, orange > 400 else { fail("Auswahl ist nicht sichtbar") }
        }
        let ownModel = ProcessInfo.processInfo.environment["MS_FILES"] == nil
        if ownModel {
            // Two objects in two colours, the way a multicolour print looks.
            _ = try await engine.select([Selection(object: 0)])
            _ = try await engine.duplicateSelection()
            let presets = try await engine.addFilament()
            _ = try await engine.setFilamentColor("#0060FF", slot: 0)
            _ = try await engine.setFilamentColor("#00C040", slot: presets.filaments.count - 1)
            let count = try await engine.project().objects.count
            _ = try await engine.assignFilament(presets.filaments.count, to: Selection(object: count - 1, instance: 0))
            _ = try await engine.arrange(plate: 0)
        }
        _ = try await engine.select([])
        tracker.reset()
        _ = try await engine.slice(plate: 0)
        _ = tracker.doneSem.wait(timeout: .now() + 45)
        let cur = try await engine.project()
        step("BILD Platte \(cur.currentPlate) geslict \(cur.plates.map(\.sliced)) Fehler \(tracker.errors)")
        gl.renew(); orca_vp_preview(true, Int32(cur.currentPlate)); orca_vp_zoom_to("bed")
        orca_vp_zoom_to("plate")
        _ = gl.shot("2-loading")
        // While moving only the shell is drawn, 250 ms later everything. Both must look alike.
        func timed(_ name: String) -> [UInt8] {
            let began = Date()
            let picture = gl.shot(name)
            step(String(format: "ZEIT %@: %.0f ms je Bild", name, Date().timeIntervalSince(began) * 250))
            return picture
        }
        func differing(_ a: [UInt8], _ b: [UInt8]) -> Int {
            stride(from: 0, to: a.count, by: 4).filter { i in (0..<3).contains { abs(Int(a[i + $0]) - Int(b[i + $0])) > 24 } }.count
        }
        orca_vp_orbit(1, 0)
        let moving = timed("2-bewegt")
        usleep(300_000)
        let sliced = timed("2-vorschau")
        step("Bildpunkte bewegt gegen Ruhe: \(differing(moving, sliced))")
        if ownModel {
            // The preview starts in the filament colours, the line types are one choice away and stay chosen.
            func count(_ px: [UInt8], _ match: (Int, Int, Int) -> Bool) -> Int {
                stride(from: 0, to: px.count, by: 4).filter { match(Int(px[$0]), Int(px[$0 + 1]), Int(px[$0 + 2])) }.count
            }
            func blue(_ r: Int, _ g: Int, _ b: Int) -> Bool { b > 100 && b > r + 60 && b > g + 40 }
            func green(_ r: Int, _ g: Int, _ b: Int) -> Bool { g > 90 && g > r + 60 && g > b + 40 }
            func orange(_ r: Int, _ g: Int, _ b: Int) -> Bool { r > 140 && r > g + 50 && g > b + 15 }
            "{\"view_type\":1}".withCString { orca_preview_set($0) }
            _ = orca_gl_draw(); usleep(300_000)
            let lines = gl.shot("2-linientyp")
            step("Filamentfarben: blau \(count(sliced, blue)), grün \(count(sliced, green)), orange \(count(sliced, orange)); Linientyp: blau \(count(lines, blue)), orange \(count(lines, orange))")
            guard count(sliced, blue) > 500, count(sliced, green) > 500, count(sliced, orange) < 200, count(lines, orange) > 500 else { fail("Farben der Vorschau") }
            /// Number of clearly different colours, brightness aside. The bed is grey and does not count.
            func hues(_ px: [UInt8]) -> Int {
                var found: [Int: Int] = [:]
                for i in stride(from: 0, to: px.count, by: 4) {
                    let (r, g, b) = (Double(px[i]), Double(px[i + 1]), Double(px[i + 2]))
                    let high = max(r, g, b), spread = high - min(r, g, b)
                    guard spread > 60 else { continue }
                    let hue = high == r ? (g - b) / spread : high == g ? 2 + (b - r) / spread : 4 + (r - g) / spread
                    found[Int((hue * 2).rounded()), default: 0] += 1
                }
                return found.values.filter { $0 > 100 }.count
            }
            // Every view: what it draws and what its legend says.
            final class Last: @unchecked Sendable { var data = Data() }
            let last = Last()
            let recording = LinuxOrcaTransport.record
            LinuxOrcaTransport.record = { kind, args, data in
                if kind == "event:preview" { last.data = data }
                recording?(kind, args, data)
            }
            for id in 1..<16 where id != 13 {
                "{\"view_type\":\(id)}".withCString { orca_preview_set($0) }
                _ = orca_gl_draw(); usleep(300_000)
                let picture = gl.shot("v\(id)")
                let info = try ToolpathPreview.decode(last.data)
                let name = info.legend?.viewTypes.first { $0.id == id }?.name ?? "-"
                let scale = (info.legend?.scale?.rows ?? []).map { $0.cols.first ?? "" }
                guard info.viewType == id, name != "-", id == 2 || differing(sliced, picture) > 500 else { fail("Ansicht \(id)") }
                guard id <= 2 || !scale.isEmpty, !scale.contains(where: { $0.contains("inf") || $0.contains("nan") }) else { fail("Skala der Ansicht \(id): \(scale)") }
                // The start G-code purges high above the bed and heats for minutes, neither belongs on the scale.
                if id == 5 { guard let top = Double(scale[0]), top < 1 else { fail("Schichthöhe bis \(scale[0])") } }
                if id == 9 { guard hues(picture) > 2 else { fail("Schichtdauer einfarbig") } }
                if id == 2 { guard info.legend?.viewTypes.contains(where: { $0.id == 13 || $0.id == 0 }) == false else { fail("Ansichten ohne Inhalt: \(info.legend?.viewTypes.map(\.id) ?? [])") } }
                step("ANSICHT \(id) \(name) [\(info.viewType ?? -1)] anders als Filament: \(differing(sliced, picture)) | \(scale.joined(separator: "; "))")
            }
            LinuxOrcaTransport.record = recording
            "{\"view_type\":2}".withCString { orca_preview_set($0) }
            _ = orca_gl_draw(); usleep(300_000)
        }
        // A dragged layer slider: many positions between two frames
        let began = Date()
        for frame in 1...10 {
            for n in 0..<6 { "{\"layer_range\":[0,\(frame * 5 + n)]}".withCString { orca_preview_set($0) } }
            _ = orca_gl_draw()
        }
        step(String(format: "ZEIT Schichtregler: %.0f ms je Bild", Date().timeIntervalSince(began) * 100))
        usleep(300_000)
        _ = gl.shot("4-schicht")
        "{\"layer_range\":[0,100000]}".withCString { orca_preview_set($0) }
        _ = orca_gl_draw(); usleep(300_000)
        orca_vp_preview(true, Int32(cur.plates.count - 1))
        let unsliced = gl.shot("3-ohne-druckwege")
        // Same camera, once with and once without a sliced plate: the toolpaths are the difference.
        let changed = differing(sliced, unsliced)
        step("Bildpunkte mit Druckwegen: \(changed)")
        guard changed > 500 else { fail("Vorschau zeigt keine Druckwege") }
