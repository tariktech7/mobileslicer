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
