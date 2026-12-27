#if os(iOS)
import Foundation
import EngineClient

#if MS_WITH_ORCA_CORE
import COrcaCore
import UIKit

/// Lebenslanger Host-Kontext fuer C-Callbacks aus dem Orca-Kern.
/// Wird beim `orca_init` einmalig als `context`-Zeiger uebergeben.
private final class OrcaHostBox: @unchecked Sendable {
    let host: EngineHost
    let logger: @Sendable (String) -> Void

    init(host: EngineHost, logger: @escaping @Sendable (String) -> Void) {
        self.host = host
        self.logger = logger
    }
}

private func orcaTakeOwnedString(_ ptr: UnsafeMutablePointer<CChar>?) throws -> Data {
    guard let ptr else { throw EngineError.invalidResponse }
    // The core allocates its JSON with malloc. Keep that buffer until decoding
    // finishes instead of copying a large project through a second Swift string.
    return Data(bytesNoCopy: ptr, count: strlen(ptr), deallocator: .custom { bytes, _ in
        orca_string_free(bytes.assumingMemoryBound(to: CChar.self))
    })
}

private func orcaDuplicateMalloc(_ data: Data) -> UnsafeMutablePointer<CChar>? {
    let count = data.count
    guard let mem = malloc(count + 1)?.assumingMemoryBound(to: CChar.self) else { return nil }
    data.withUnsafeBytes { raw in
        if let base = raw.baseAddress, count > 0 {
            memcpy(mem, base, count)
        }
    }
    mem[count] = 0
    return mem
}

/// Echte EngineTransport-Implementierung gegen `orca_core.h`.
/// Alle Aufrufe laufen ueber den eigenen EngineThread von `EngineClient`.
/// C-Callbacks sind explizit `nonisolated`, damit sie unter Swift 6 nie fälschlich auf `MainActor` laufen.
public nonisolated final class OrcaCoreTransport: EngineTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var retainedHost: Unmanaged<OrcaHostBox>?
    private let logger: @Sendable (String) -> Void

    private static let eventCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void = { ctx, kindPtr, dataPtr in
        guard let ctx, let kindPtr else { return }
        let box = Unmanaged<OrcaHostBox>.fromOpaque(ctx).takeUnretainedValue()
        let kind = String(cString: kindPtr)
        let jsonData = dataPtr.map { Data(bytes: $0, count: strlen($0)) } ?? Data("{}".utf8)
        do {
            try box.host.receive(kind: kind, json: jsonData)
        } catch {
            box.logger("Unbehandeltes Engine-Event '\(kind)': \(error.localizedDescription)")
        }
    }

    private static let askCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? = { ctx, reqPtr in
        guard let ctx, let reqPtr else { return nil }
        let box = Unmanaged<OrcaHostBox>.fromOpaque(ctx).takeUnretainedValue()
        let reqData = Data(bytes: reqPtr, count: strlen(reqPtr))
        do {
            let reply = try box.host.answer(json: reqData)
            return orcaDuplicateMalloc(reply)
        } catch {
            box.logger("Fehler bei Engine-Rueckfrage: \(error.localizedDescription)")
            return orcaDuplicateMalloc(Data("{}".utf8))
        }
    }

    private static let logCallback: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void = { ctx, msgPtr in
        guard let ctx, let msgPtr else { return }
        let box = Unmanaged<OrcaHostBox>.fromOpaque(ctx).takeUnretainedValue()
        box.logger(String(cString: msgPtr))
    }

    public init(logger: @escaping @Sendable (String) -> Void = { NSLog("[OrcaCore] %@", $0) }) {
        self.logger = logger
    }

    public func initialize(resources: String, data: String, language: String, host: EngineHost) throws -> Data {
        let box = OrcaHostBox(host: host, logger: logger)
        let unmanaged = Unmanaged.passRetained(box)
        lock.lock()
        // Einmaliger prozessweiter Kern: Host bleibt fuer die Laufzeit erhalten.
        if let old = retainedHost { old.release() }
        retainedHost = unmanaged
        lock.unlock()

        var cHost = orca_host(
            context: unmanaged.toOpaque(),
            event: Self.eventCallback,
            ask: Self.askCallback,
            log: Self.logCallback
        )
        let raw = resources.withCString { rPtr in
            data.withCString { dPtr in
                language.withCString { lPtr in
                    orca_init(&cHost, rPtr, dPtr, lPtr)
                }
            }
        }
        return try orcaTakeOwnedString(raw)
    }

    public func call(_ command: String, arguments: Data) throws -> Data {
        let argString = String(data: arguments, encoding: .utf8) ?? "{}"
        let raw = command.withCString { cPtr in
            argString.withCString { aPtr in
                orca_call(cPtr, aPtr)
            }
        }
        return try orcaTakeOwnedString(raw)
    }

    public static func pure(_ command: String, arguments: Data = Data("{}".utf8)) throws -> Data {
        let argString = String(data: arguments, encoding: .utf8) ?? "{}"
        let raw = command.withCString { cPtr in
            argString.withCString { aPtr in
                orca_pure(cPtr, aPtr)
            }
        }
        return try orcaTakeOwnedString(raw)
    }

    public static func translate(_ text: String, context: String? = nil) -> String {
        let raw: UnsafeMutablePointer<CChar>? = text.withCString { tPtr in
            if let context {
                return context.withCString { cPtr in orca_tr(tPtr, cPtr) }
            }
            return orca_tr(tPtr, nil)
        }
        guard let raw else { return text }
        defer { orca_string_free(raw) }
        return String(cString: raw)
    }
}

@_silgen_name("ms_ios_gl_set_background")
private func ms_ios_gl_set_background(_ paused: Int32)

// Thumbnail rendering can outlive a viewport. Never queue its wake-up behind
// a view job waiting for the core, which may itself be waiting for a thumbnail.
@MainActor
private enum ThumbnailLifecycle {
    static let observe: Void = {
        let queue = DispatchQueue(label: "MobileSlicer.thumbnails.lifecycle")
        let center = NotificationCenter.default
        let paused = UIApplication.shared.applicationState != .active
        queue.async { OrcaViewportBridge.setBackground(paused) }
        // The native core and these two observers live for the process lifetime.
        _ = center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
            queue.async { OrcaViewportBridge.setBackground(true) }
        }
        _ = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            queue.async { OrcaViewportBridge.setBackground(false) }
        }
    }()
}

/// Dünne Swift-Brücke fuer OpenGL-ES-3- und Viewport-Aufrufe aus `orca_core.h`.
public enum OrcaViewportBridge {
    public static let isAvailable = true

    public static func setBackground(_ paused: Bool) { ms_ios_gl_set_background(paused ? 1 : 0) }
    public static func glCreated() { orca_gl_created() }
    public static func glResize(width: Int32, height: Int32) { orca_gl_resize(width, height) }
    @discardableResult
    public static func glDraw() -> Bool { orca_gl_draw() }

    public static func orbit(dx: Double, dy: Double) { orca_vp_orbit(dx, dy) }
    public static func pan(dx: Double, dy: Double) { orca_vp_pan(dx, dy) }
    public static func zoom(factor: Double, x: Double, y: Double) { orca_vp_zoom(factor, x, y) }

    public static func pick(x: Double, y: Double) -> String? {
        guard let ptr = orca_vp_pick(x, y) else { return nil }
        defer { orca_string_free(ptr) }
        return String(cString: ptr)
    }

    public static func dragStart(x: Double, y: Double) -> Bool { orca_vp_drag_start(x, y) }
    public static func dragMove(x: Double, y: Double) { orca_vp_drag_move(x, y) }
    /// What the finger is changing right now. nil without a handle.
    public static func dragValue() -> HandleDrag? {
        var value = 0.0
        return HandleDrag(code: Int(orca_vp_drag_value(&value)), value: value)
    }
    public static func paintTap(x: Double, y: Double) -> Bool { orca_vp_paint_tap(x, y) }

    @discardableResult
    public static func dragEnd() -> String? {
        guard let ptr = orca_vp_drag_end() else { return nil }
        defer { orca_string_free(ptr) }
        return String(cString: ptr)
    }

    public static func setView(_ name: String) {
        name.withCString { orca_vp_view($0) }
    }

    public static func zoomTo(_ what: String) {
        what.withCString { orca_vp_zoom_to($0) }
    }

    public static func setPreview(on: Bool, plate: Int32) {
        orca_vp_preview(on, plate)
    }

    public static func setPreviewOptions(json: String) {
        json.withCString { orca_preview_set($0) }
    }

    public static func setUIScale(_ scale: Float) {
        orca_vp_ui_scale(scale)
    }

    public static func overlayJSON() -> String? {
        guard let ptr = orca_vp_overlay() else { return nil }
        defer { orca_string_free(ptr) }
        return String(cString: ptr)
    }
}

#else

/// Platzhalter, solange MobileSlicerApp ohne gelinkte Kern-Archive gebaut wird (z. B. `app/check.sh`).
public enum OrcaViewportBridge {
    #if MS_SCREENS
    public static let isAvailable = true
    #else
    public static let isAvailable = false
    #endif

    public static func setBackground(_ paused: Bool) {}
    public static func glCreated() {}
    public static func glResize(width: Int32, height: Int32) {}
    @discardableResult
    public static func glDraw() -> Bool { false }
    public static func orbit(dx: Double, dy: Double) {}
    public static func pan(dx: Double, dy: Double) {}
    public static func zoom(factor: Double, x: Double, y: Double) {}
    public static func pick(x: Double, y: Double) -> String? { nil }
    public static func dragStart(x: Double, y: Double) -> Bool { false }
    public static func dragMove(x: Double, y: Double) {}
    public static func dragValue() -> HandleDrag? { nil }
    public static func paintTap(x: Double, y: Double) -> Bool { false }
    @discardableResult
    public static func dragEnd() -> String? { nil }
    public static func setView(_ name: String) {}
    public static func zoomTo(_ what: String) {}
    public static func setPreview(on: Bool, plate: Int32) {}
    public static func setPreviewOptions(json: String) {}
    public static func setUIScale(_ scale: Float) {}
    public static func overlayJSON() -> String? { nil }
}

#endif

/// Zentrale Erzeugung des echten Transports, wenn der Kern eingelinkt ist.
public enum OrcaCoreFactory {
    public static var isCoreLinked: Bool {
        #if MS_WITH_ORCA_CORE
        return true
        #else
        return false
        #endif
    }

    public static func makeTransport(logger: @escaping @Sendable (String) -> Void = { NSLog("[OrcaCore] %@", $0) }) -> (any EngineTransport)? {
        #if MS_WITH_ORCA_CORE
        Task { @MainActor in _ = ThumbnailLifecycle.observe }
        return OrcaCoreTransport(logger: logger)
        #elseif MS_SCREENS
        return ReplayTransport()
        #else
        return nil
        #endif
    }

    /// Sucht die gebuendelten Ressourcen im App-Bundle (`resources/`).
    public static func bundledResourcesURL() -> URL? {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("OrcaResources", isDirectory: true),
           FileManager.default.fileExists(atPath: url.appendingPathComponent("info/nozzle_info.json").path) {
            return url
        }
        return nil
    }

    /// Schreibbarer Datenordner in Application Support (`MobileSlicer/OrcaData`).
    public static func dataDirectoryURL() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let dir = base.appendingPathComponent("MobileSlicer/OrcaData", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Prüft, ob Profile bereits installiert sind (erster Start vs. Folgestart).
    public static func isFirstRun(dataURL: URL) -> Bool {
        let conf = dataURL.appendingPathComponent("MobileSlicer.conf")
        return !FileManager.default.fileExists(atPath: conf.path)
    }
}
#endif
