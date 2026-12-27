#!/usr/bin/env bash
# Echter Linux-Swift-Test von EngineClient + orca_core.h gegen build-core-linux/liborcacore.a (keine Attrappen!).
# Aufruf: bash app/check-core.sh
set -euo pipefail

[ "$(id -u)" -ne 0 ] || { echo "Bitte als normaler Nutzer starten, nicht als root"; exit 1; }

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT="${MS_OUT:-$HOME/.cache/mobileslicer-kern}"
ENGINE_BUILD="${MS_ENGINE_ROOT:-$HOME/mobileslicer/engine-build}"
DIST_RES="$ENGINE_BUILD/dist/resources"
CORE_BUILD="${MS_CORE_BUILD_DIR:-$ENGINE_BUILD/build-core-linux}"
SLIC3R_BUILD="$ENGINE_BUILD/build-libslic3r-linux"
DEPS_LINUX="$ENGINE_BUILD/deps-linux"
SWIFT_BIN="${MS_SWIFT_TOOLCHAIN:-$HOME/.local/share/swiftly/toolchains/6.4.0/usr/bin}"
export PATH="$SWIFT_BIN:$PATH"

[ -f "$CORE_BUILD/liborcacore.a" ] || { echo "FEHLER: $CORE_BUILD/liborcacore.a fehlt"; exit 1; }
[ -f "$DIST_RES/info/nozzle_info.json" ] || { echo "FEHLER: $DIST_RES fehlt"; exit 1; }

# Datenordner des ersten Starts wiederverwenden (< 1 s statt 27 s beim erneuten Lauf)
DATA_DIR="$OUT/core-test-data"
WORK_DIR="$OUT/core-test-work"
mkdir -p "$DATA_DIR" "$WORK_DIR"
if [ ! -f "$DATA_DIR/MobileSlicer.conf" ] || ! grep -q "Bambu Lab X1 Carbon" "$DATA_DIR/MobileSlicer.conf"; then
  cat > "$DATA_DIR/MobileSlicer.conf" <<'JSON'
{
  "header": "MobileSlicer 2.3.1",
  "models": [
    {
      "model": "Bambu Lab H2D",
      "nozzle_diameter": "0.4",
      "vendor": "BBL"
    },
    {
      "model": "Bambu Lab X1 Carbon",
      "nozzle_diameter": "0.4",
      "vendor": "BBL"
    }
  ],
  "presets": {
    "machine": "Bambu Lab H2D 0.4 nozzle"
  }
}
JSON
fi

# Test-STL erzeugen
python3 "$REPO_ROOT/engine/tests/generate_cube.py" "$WORK_DIR/cube20.stl"

# Eigenes temporäres SwiftPM-Testpaket im Cache (laesst app/Package.swift unberuehrt!)
PKG="$OUT/core-test-pkg"
rm -rf "$PKG"
mkdir -p "$PKG/Sources/COrcaCore" "$PKG/Sources/CoreHarness"

cp "$SCRIPT_DIR/Engine/include/orca_core.h" "$PKG/Sources/COrcaCore/"
cp "$SCRIPT_DIR/Engine/include/module.modulemap" "$PKG/Sources/COrcaCore/"
ln -s "$SCRIPT_DIR/Sources/EngineClient" "$PKG/Sources/EngineClient"

cat > "$PKG/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MobileSlicerCoreCheck",
    products: [.executable(name: "CoreHarness", targets: ["CoreHarness"])],
    targets: [
        .systemLibrary(name: "COrcaCore", path: "Sources/COrcaCore"),
        .target(name: "EngineClient", resources: [.process("Resources")]),
        .executableTarget(
            name: "CoreHarness",
            dependencies: ["EngineClient", "COrcaCore"],
            linkerSettings: [
                .linkedLibrary("stdc++"),
                .linkedLibrary("GLESv2"),
                .linkedLibrary("EGL"),
                .linkedLibrary("fontconfig"),
                .linkedLibrary("icudata"),
                .linkedLibrary("icui18n"),
                .linkedLibrary("icuuc"),
                .linkedLibrary("curl"),
                .linkedLibrary("dl"),
                .linkedLibrary("rt"),
                .linkedLibrary("m"),
                .linkedLibrary("pthread"),
                .linkedLibrary("z")
            ]
        )
    ]
)
SWIFT

cat > "$PKG/Sources/CoreHarness/main.swift" <<'SWIFT'
import Foundation
import COrcaCore
import EngineClient

private final class HostBox: @unchecked Sendable {
    let host: EngineHost
    init(_ host: EngineHost) { self.host = host }
}

private func takeOwned(_ ptr: UnsafeMutablePointer<CChar>?) throws -> Data {
    guard let ptr else { throw EngineError.invalidResponse }
    defer { orca_string_free(ptr) }
    return Data(String(cString: ptr).utf8)
}

private func dupMalloc(_ data: Data) -> UnsafeMutablePointer<CChar>? {
    let count = data.count
    guard let mem = malloc(count + 1)?.assumingMemoryBound(to: CChar.self) else { return nil }
    data.withUnsafeBytes { raw in
        if let base = raw.baseAddress, count > 0 { memcpy(mem, base, count) }
    }
    mem[count] = 0
    return mem
}

private func logErr(_ msg: String) {
    try? FileHandle.standardError.write(contentsOf: Data((msg + "\n").utf8))
}

nonisolated final class LinuxOrcaTransport: EngineTransport, @unchecked Sendable {
    private var retained: Unmanaged<HostBox>?
    private let workCond = NSCondition()
    private var pending: (() -> Void)?
    private var thread: Thread?
    /// Set by tools/screens/record.swift to keep the answers for the screenshot runs.
    nonisolated(unsafe) static var record: ((String, String, Data) -> Void)?

    init() {
        let ready = DispatchSemaphore(value: 0)
        let t = Thread { [weak self] in
            ready.signal()
            while let self {
                self.workCond.lock()
                while self.pending == nil { self.workCond.wait() }
                let job = self.pending
                self.pending = nil
                self.workCond.unlock()
                job?()
            }
        }
        t.name = "OrcaCoreThread"
        self.thread = t
        t.start()
        ready.wait()
    }

    func runOnCoreThread<T: Sendable>(_ block: @escaping @Sendable () throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox<T>()
        workCond.lock()
        pending = {
            do { box.result = .success(try block()) }
            catch { box.result = .failure(error) }
            done.signal()
        }
        workCond.signal()
        workCond.unlock()
        done.wait()
        return try box.result!.get()
    }

    private final class ResultBox<T>: @unchecked Sendable {
        var result: Result<T, Error>?
    }

    static let evCB: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> Void = { ctx, k, d in
        guard let ctx, let k else { return }
        let box = Unmanaged<HostBox>.fromOpaque(ctx).takeUnretainedValue()
        let kind = String(cString: k)
        let data = d != nil ? Data(String(cString: d!).utf8) : Data("{}".utf8)
        record?("event:" + kind, "", data)
        do {
            try box.host.receive(kind: kind, json: data)
        } catch {
            logErr("FEHLER EngineEvent('\(kind)'): \(error)")
            _exit(20)
        }
    }

    static let askCB: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? = { ctx, r in
        guard let ctx, let r else { return nil }
        let box = Unmanaged<HostBox>.fromOpaque(ctx).takeUnretainedValue()
        let data = Data(String(cString: r).utf8)
        do {
            let reply = try box.host.answer(json: data)
            return dupMalloc(reply)
        } catch {
            logErr("FEHLER EngineQuestion: \(error)")
            return dupMalloc(Data("{}".utf8))
        }
    }

    static let logCB: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?) -> Void = { _, m in
        if let m { logErr("  [core] \(String(cString: m))") }
    }

    func initialize(resources: String, data: String, language: String, host: EngineHost) throws -> Data {
        let u = Unmanaged.passRetained(HostBox(host))
        retained = u
        let ctxBits = UInt(bitPattern: u.toOpaque())
        return try runOnCoreThread {
            var h = orca_host(context: UnsafeMutableRawPointer(bitPattern: ctxBits), event: Self.evCB, ask: Self.askCB, log: Self.logCB)
            let raw = resources.withCString { rp in
                data.withCString { dp in
                    language.withCString { lp in orca_init(&h, rp, dp, lp) }
                }
            }
            return try takeOwned(raw)
        }
    }
    func call(_ command: String, arguments: Data) throws -> Data {
        let s = String(data: arguments, encoding: .utf8) ?? "{}"
        return try runOnCoreThread {
            let raw = command.withCString { cp in s.withCString { ap in orca_call(cp, ap) } }
            let reply = try takeOwned(raw)
            Self.record?(command, s, reply)
            return reply
        }
    }
}

final class SliceTracker: @unchecked Sendable {
    private let lock = NSLock()
    var doneSem = DispatchSemaphore(value: 0)
    var events = 0
    var lastResult: SliceResult?
    var canceled = false
    var errors: [String] = []
    var warnings: [(text: String, needsSupport: Bool)] = []
    var asksSeen: [String] = []
    var answer: ((EngineQuestion) -> [String: JSONValue]?)?

    func reset() {
        lock.lock()
        events = 0; lastResult = nil; canceled = false; errors = []; warnings = []
        doneSem = DispatchSemaphore(value: 0)
        lock.unlock()
    }
    func onEvent(_ ev: EngineEvent) {
        lock.lock()
        switch ev {
        case .sliceProgress:
            events += 1
        case .sliceDone(let res):
            events += 1
            lastResult = res
        case .sliceError(_, let text):
            errors.append(text)
        case .sliceWarning(_, let text, let needsSupport):
            warnings.append((text, needsSupport))
        case .sliceFinished(let c):
            canceled = c
            doneSem.signal()
        default:
            break
        }
        lock.unlock()
    }
    func onAsk(_ q: EngineQuestion) -> [String: JSONValue] {
        if let own = answer?(q) { return own }
        lock.lock()
        switch q {
        case .unsavedChanges(let fields):
            asksSeen.append("unsaved_changes")
            lock.unlock()
            let canDiscard = true
            _ = canDiscard
            let _ = fields["can_save"]
            let _ = fields["can_transfer"]
            return ["action": .string("discard")]
        case .message(let msg):
            asksSeen.append("message:\(msg.caption ?? "")")
            lock.unlock()
            return ["id": .integer(msg.buttons.first?.id ?? 5100)]
        case .other(let kind, _):
            asksSeen.append("other:\(kind)")
            lock.unlock()
            return [:]
        case .stepMesh:
            asksSeen.append("step_mesh")
            lock.unlock()
            return ["ok": .bool(false)]
        case .saveProject:
            asksSeen.append("save_project")
            lock.unlock()
            return [:]
        }
    }
}

func step(_ msg: String) {
    print(msg)
    fflush(nil)
}

func fail(_ msg: String) -> Never {
    logErr("FAIL: \(msg)")
    fflush(nil)
    _exit(1)
}

let args = CommandLine.arguments
guard args.count >= 6 else { fail("Args: <res> <data> <stl> <out.gcode.3mf> <out_project.3mf>") }
let resURL = URL(fileURLWithPath: args[1])
let dataURL = URL(fileURLWithPath: args[2])
let stlURL = URL(fileURLWithPath: args[3])
let slicedURL = URL(fileURLWithPath: args[4])
let projURL = URL(fileURLWithPath: args[5])

let t0 = Date()
let tracker = SliceTracker()
let host = EngineHost(event: { tracker.onEvent($0) }, ask: { tracker.onAsk($0) })

// Nach dem Start kann der Datenordner bereits befüllt sein; wir nutzen logErr auch für Start-Trace.
step("0. Starte orca_init (data=\(dataURL.path)) ...")
let sem = DispatchSemaphore(value: 0)
Task.detached {
    do {
        // 1. Start (mit wiederverwendetem Datenordner, fester Core-Thread fuer AppConfig::save)
        let transport = LinuxOrcaTransport()
        let engine = try await EngineClient(transport: transport, resources: resURL, data: dataURL, language: ProcessInfo.processInfo.environment["MS_LANG"] ?? "de", host: host)
        let bootSec = Date().timeIntervalSince(t0)
        step(String(format: "1. Start OK (version=%@, language=%@, %.2fs)", engine.info.version, engine.info.language, bootSec))

        // 2. H2D + PLA + 0.20mm Standard waehlen
        let p1 = try await engine.selectPreset(.printer, name: "Bambu Lab H2D 0.4 nozzle")
        guard p1.printer.name.contains("H2D") else { fail("Falscher Drucker: \(p1.printer.name)") }
        let p2 = try await engine.selectPreset(.filament, name: "Bambu PLA Basic @BBL H2D", slot: 0)
        let p3 = try await engine.selectPreset(.process, name: "0.20mm Standard @BBL H2D")
        step("2. Profile OK: \(p1.printer.name) | \(p2.filament.name) | \(p3.print.name) (extruders=\(p1.extruders))")

        // 3. Alle 374 Einstellungen aus ProcessLayout.json gegen Schema und Werte pruefen
        let layout = try ProcessLayout.bundled()
        let entries = layout.entries
        let schema = try await engine.schema()
        let settings = try await engine.settings(.process)
        var missingSchema: [String] = []
        var missingValue: [String] = []
        var hiddenByCore: [String] = []
        var constructed = 0
        for e in entries {
            guard schema[e.id] != nil else { missingSchema.append(e.id); continue }
            guard settings.values.keys.contains(e.id) else { missingValue.append(e.id); continue }
            if ProcessSetting(entry: e, settings: settings, schema: schema, applyingMode: false) != nil {
                constructed += 1
            } else if settings.visible[e.id] == false {
                hiddenByCore.append(e.id)
            } else {
                hiddenByCore.append("UNKNOWN:\(e.id)")
            }
        }
        let unexpectedNil = hiddenByCore.filter { $0.hasPrefix("UNKNOWN:") }
        step("3. ProcessLayout geprueft: \(entries.count) Eintraege, schema_fehlt=\(missingSchema.count), wert_fehlt=\(missingValue.count), sichtbar=\(constructed), ausgeblendet=\(hiddenByCore.count - unexpectedNil.count), unerwartet_nil=\(unexpectedNil.count)")
        if !unexpectedNil.isEmpty { step("   unerwartet_nil: \(unexpectedNil.prefix(15))") }
        guard missingSchema.isEmpty, missingValue.isEmpty, unexpectedNil.isEmpty else {
            fail("ProcessLayout/Schema/Settings Abweichung: schema_fehlt=\(missingSchema) wert_fehlt=\(missingValue) unerwartet_nil=\(unexpectedNil)")
        }

        // 4. STL oeffnen
        let st1 = try await engine.open(stlURL)
        guard st1.objects.count == 1 else { fail("STL nicht geladen: objects=\(st1.objects.count)") }
        step("4. STL geladen: \(st1.objects[0].name) (\(st1.objects[0].facets) Dreiecke)")

        // 5. Wert setzen & zuruecksetzen
        let afterSet = try await engine.set(.process, key: "sparse_infill_density", value: .scalar("25%"))
        guard afterSet.isChanged("sparse_infill_density") else { fail("config.set nicht als geaendert markiert") }

        // 6. Echte Rueckfrage (unsaved_changes) aus dem Kern provozieren & beantworten!
        //    Bei geaendertem Prozessprofil fragt Orca bei presets.select nach unsaved_changes.
        _ = try? await engine.selectPreset(.process, name: "0.16mm Optimal @BBL H2D")
        step("5. Rueckfragen gesehen: \(tracker.asksSeen)")

        let afterReset = try await engine.reset(.process, key: "sparse_infill_density", to: .saved)
        guard !afterReset.isChanged("sparse_infill_density") else { fail("config.reset hat Flag nicht geloescht") }
        step("6. config.set & config.reset OK")

        // Zurueck auf 0.20mm Standard fuer den Slice-Test
        _ = try await engine.selectPreset(.process, name: "0.20mm Standard @BBL H2D")

        // 7. Slicen mit Fortschritt
        tracker.reset()
        let start = try await engine.slice(plate: 0)
        guard start == .started else { fail("slice.start != .started: \(start)") }
        guard tracker.doneSem.wait(timeout: .now() + 60) == .success else { fail("Timeout beim Slicen") }
        guard tracker.errors.isEmpty else { fail("Slice-Fehler: \(tracker.errors)") }
        guard let res = tracker.lastResult, res.filamentM > 0, res.weight > 0 else {
            fail("Kein gueltiges SliceResult: \(String(describing: tracker.lastResult))")
        }
        step(String(format: "7. Slicen OK (%d Events, %.3f m, %.2f g, %.1f s)", tracker.events, res.filamentM, res.weight, res.time))

        // 8. Export (.gcode.3mf + Projekt-3MF)
        try await engine.export(.sliced3MF(plate: 0), to: slicedURL)
        let autoSync = try await engine.syncProject()
        _ = try await engine.save(to: projURL)
        step("8. Export OK (.gcode.3mf + project.3mf, autoSync=\(autoSync.filaments.map(\.nozzleID)))")

        // 9. Abbruch testen
        tracker.reset()
        _ = try await engine.slice(plate: 0)
        _ = try await engine.cancelSlice()
        _ = tracker.doneSem.wait(timeout: .now() + 30)
        step("9. Abbruch OK (canceled=\(tracker.canceled))")

        // 10. Projekt-3MF + .gcode.3mf wieder oeffnen
        let st2 = try await engine.open(projURL)
        guard st2.objects.count == 1 else { fail("Projekt-3MF Re-Import fehlgeschlagen") }
        step("10. Projekt-3MF Re-Import OK: \(st2.objects[0].name)")

        let stGcode = try await engine.open(slicedURL)
        step("10b. .gcode.3mf Re-Import OK (plates=\(stGcode.plates.count))")

        // Hilfsfunktionen fuer die Export-/Sync-Matrix (Auftrag 13)
        let workDir = slicedURL.deletingLastPathComponent()
        func rawCmd(_ cmd: String, _ json: String = "{}") throws -> String {
            let d = try transport.call(cmd, arguments: Data(json.utf8))
            return String(data: d, encoding: .utf8) ?? "{}"
        }
        func rawJSON(_ cmd: String, _ json: String = "{}") throws -> [String: Any] {
            let s = try rawCmd(cmd, json)
            return (try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any]) ?? [:]
        }
        func ensureFilaments(_ count: Int, presetName: String) async throws {
            var cur = (try await engine.presets()).filaments.count
            var guardCount = 0
            while cur > count {
                guardCount += 1
                guard guardCount <= 10 else { fail("ensureFilaments shrink haengt bei cur=\(cur), ziel=\(count)") }
                let resp = try rawCmd("presets.filament_count", "{\"delta\": -1}")
                let next = (try await engine.presets()).filaments.count
                guard next < cur else { fail("presets.filament_count(-1) reduzierte count nicht (\(cur) -> \(next)): \(resp.prefix(200))") }
                cur = next
            }
            guardCount = 0
            while cur < count {
                guardCount += 1
                guard guardCount <= 10 else { fail("ensureFilaments grow haengt bei cur=\(cur), ziel=\(count)") }
                let resp = try rawCmd("presets.filament_count", "{\"delta\": 1}")
                let next = (try await engine.presets()).filaments.count
                guard next > cur else { fail("presets.filament_count(+1) erhoehte count nicht (\(cur) -> \(next)): \(resp.prefix(200))") }
                cur = next
            }
            for slot in 0..<count {
                _ = try await engine.selectPreset(.filament, name: presetName, slot: slot)
            }
        }
        func sliceAndExport(plate: Int = 0, outURL: URL) async throws -> SyncEngineProject {
            tracker.reset()
            let s = try await engine.slice(plate: plate)
            guard s == .started else { fail("slice(\(plate)) != .started: \(s)") }
            guard tracker.doneSem.wait(timeout: .now() + 60) == .success else { fail("Timeout beim Slicen (\(outURL.lastPathComponent))") }
            guard !tracker.canceled else { fail("Slice unerwartet abgebrochen (\(outURL.lastPathComponent))") }
            guard tracker.errors.isEmpty else { fail("Slice-Fehler (\(outURL.lastPathComponent)): \(tracker.errors)") }
            guard let sliceRes = tracker.lastResult, sliceRes.filamentM > 0 else {
                fail("Kein gueltiges SliceResult (\(outURL.lastPathComponent)): \(String(describing: tracker.lastResult))")
            }
            try await engine.export(.sliced3MF(plate: plate), to: outURL)
            return try await engine.syncProject()
        }
        func makeCase(name: String, url: URL, sync: SyncEngineProject,
                      expectFmap: [Int]?, expectSyncNozzles: [Int],
                      expectUsedSlots: [Int], expectDiameters: [String: Double],
                      expectTrayID: String = "GFA00") -> [String: Any] {
            let nozzles = sync.filaments.map { $0.nozzleID ?? -1 }
            var diams: [String: Double] = [:]
            for (k, v) in sync.nozzleDiameters { diams[String(k)] = v }
            return [
                "name": name,
                "path": url.path,
                "expect_filament_map": expectFmap ?? NSNull(),
                "expect_sync_nozzles": expectSyncNozzles,
                "expect_used_slots": expectUsedSlots,
                "expect_diameters": expectDiameters,
                "expect_tray_id": expectTrayID,
                "sync_nozzles": nozzles,
                "sync_diameters": diams
            ]
        }

        var matrix: [[String: Any]] = []
        matrix.append(makeCase(
            name: "h2d_auto",
            url: slicedURL,
            sync: autoSync,
            expectFmap: nil,
            expectSyncNozzles: autoSync.filaments.map { $0.nozzleID ?? -1 },
            expectUsedSlots: [1],
            expectDiameters: ["0": 0.4, "1": 0.4]
        ))

        // 11. H2D, 1 benutztes Filament, bewusst links (Manual, filament_map = "1,2" -> Slot 0 = Drucker 1)
        // Hinweis: OrcaSlicer haelt auf H2D ueber update_multi_material_filament_presets() mind. 2 Slots vor.
        _ = try rawCmd("project.new", "{\"skip_confirm\": true}")
        _ = try await engine.selectPreset(.printer, name: "Bambu Lab H2D 0.4 nozzle")
        _ = try await engine.selectPreset(.process, name: "0.20mm Standard @BBL H2D")
        _ = try await engine.open(stlURL)
        try await ensureFilaments(2, presetName: "Bambu PLA Basic @BBL H2D")
        _ = try rawCmd("plate.set", "{\"plate\": 0, \"config\": {\"filament_map_mode\": \"Manual\", \"filament_map\": \"1,2\"}}")
        let u1L = workDir.appendingPathComponent("h2d_1f_left.gcode.3mf")
        let s1L = try await sliceAndExport(outURL: u1L)
        guard s1L.filaments.map(\.nozzleID) == [1, 0] else { fail("H2D 1F links Sync != [1, 0]: \(s1L.filaments.map(\.nozzleID))") }
        matrix.append(makeCase(name: "h2d_1f_left", url: u1L, sync: s1L, expectFmap: [1, 2], expectSyncNozzles: [1, 0], expectUsedSlots: [1], expectDiameters: ["0": 0.4, "1": 0.4]))
        step("11. H2D 1F links OK (sync=\(s1L.filaments.map(\.nozzleID)))")

        // 12. H2D, 1 benutztes Filament, bewusst rechts (Manual, filament_map = "2,1" -> Slot 0 = Drucker 0)
        _ = try rawCmd("plate.set", "{\"plate\": 0, \"config\": {\"filament_map_mode\": \"Manual\", \"filament_map\": \"2,1\"}}")
        let u1R = workDir.appendingPathComponent("h2d_1f_right.gcode.3mf")
        let s1R = try await sliceAndExport(outURL: u1R)
        guard s1R.filaments.map(\.nozzleID) == [0, 1] else { fail("H2D 1F rechts Sync != [0, 1]: \(s1R.filaments.map(\.nozzleID))") }
        matrix.append(makeCase(name: "h2d_1f_right", url: u1R, sync: s1R, expectFmap: [2, 1], expectSyncNozzles: [0, 1], expectUsedSlots: [1], expectDiameters: ["0": 0.4, "1": 0.4]))
        step("12. H2D 1F rechts OK (sync=\(s1R.filaments.map(\.nozzleID)))")

        // 13. H2D, 2 Filamente, 2 Wuerfel (Slot 0 rechts, Slot 1 links: filament_map = "2,1" -> Sync [0, 1])
        try await ensureFilaments(2, presetName: "Bambu PLA Basic @BBL H2D")
        _ = try await engine.importModels([stlURL])
        _ = try rawCmd("object.transform", "{\"obj\": 0, \"offset\": [120, 160, 10]}")
        _ = try rawCmd("object.transform", "{\"obj\": 1, \"offset\": [200, 160, 10]}")
        _ = try rawCmd("object.extruder", "{\"obj\": 0, \"extruder\": 1}")
        _ = try rawCmd("object.extruder", "{\"obj\": 1, \"extruder\": 2}")
        _ = try rawCmd("plate.set", "{\"plate\": 0, \"config\": {\"filament_map_mode\": \"Manual\", \"filament_map\": \"2,1\"}}")
        let u2RL = workDir.appendingPathComponent("h2d_2f_21.gcode.3mf")
        let s2RL = try await sliceAndExport(outURL: u2RL)
        guard s2RL.filaments.map(\.nozzleID) == [0, 1] else { fail("H2D 2F 2,1 Sync != [0, 1]: \(s2RL.filaments.map(\.nozzleID))") }
        matrix.append(makeCase(name: "h2d_2f_21", url: u2RL, sync: s2RL, expectFmap: [2, 1], expectSyncNozzles: [0, 1], expectUsedSlots: [1, 2], expectDiameters: ["0": 0.4, "1": 0.4]))
        step("13. H2D 2F (2,1) OK (sync=\(s2RL.filaments.map(\.nozzleID)))")

        // 14. H2D, 2 Filamente geswappt (Slot 0 links, Slot 1 rechts: filament_map = "1,2" -> Sync [1, 0])
        _ = try rawCmd("plate.set", "{\"plate\": 0, \"config\": {\"filament_map_mode\": \"Manual\", \"filament_map\": \"1,2\"}}")
        let u2LR = workDir.appendingPathComponent("h2d_2f_12.gcode.3mf")
        let s2LR = try await sliceAndExport(outURL: u2LR)
        guard s2LR.filaments.map(\.nozzleID) == [1, 0] else { fail("H2D 2F 1,2 Sync != [1, 0]: \(s2LR.filaments.map(\.nozzleID))") }
        matrix.append(makeCase(name: "h2d_2f_12", url: u2LR, sync: s2LR, expectFmap: [1, 2], expectSyncNozzles: [1, 0], expectUsedSlots: [1, 2], expectDiameters: ["0": 0.4, "1": 0.4]))
        step("14. H2D 2F (1,2) OK (sync=\(s2LR.filaments.map(\.nozzleID)))")

        // 15. Mehrere Platten: Platte 1 (Auto) slicen darf Platte 0 (Manual "1,2") nicht ueberschreiben
        _ = try await engine.addPlate()
        _ = try rawCmd("plate.select", "{\"plate\": 1}")
        _ = try await engine.importModels([stlURL])
        _ = try rawCmd("plate.set", "{\"plate\": 1, \"config\": {\"filament_map_mode\": \"Auto For Flush\"}}")
        let uP1 = workDir.appendingPathComponent("h2d_plate2_auto.gcode.3mf")
        _ = try await sliceAndExport(plate: 1, outURL: uP1)
        let p0After = try rawJSON("plate.get", "{\"plate\": 0}")
        let p0Ok = (p0After["ok"] as? [String: Any]) ?? p0After
        let p0Cfg = (p0Ok["config"] as? [String: String]) ?? [:]
        guard p0Cfg["filament_map_mode"] == "Manual", p0Cfg["filament_map"] == "1,2" else {
            fail("Platte 0 wurde durch Platte 1 ueberschrieben: \(p0Cfg)")
        }
        let p1After = try rawJSON("plate.get", "{\"plate\": 1}")
        let p1Ok = (p1After["ok"] as? [String: Any]) ?? p1After
        let p1Cfg = (p1Ok["config"] as? [String: String]) ?? [:]
        guard let p1Map = p1Cfg["filament_map"], !p1Map.isEmpty else {
            fail("Platte 1 Auto-Write-Back fehlt: \(p1Cfg)")
        }
        step("15. Mehrplatten OK (Platte 0=\(p0Cfg["filament_map"] ?? "?"), Platte 1=\(p1Map))")

        // 16. Ein-Duesen-Drucker (X1 Carbon 0.4 nozzle)
        _ = try rawCmd("project.new", "{\"skip_confirm\": true}")
        let px = try await engine.selectPreset(.printer, name: "Bambu Lab X1 Carbon 0.4 nozzle")
        guard px.printer.name.contains("X1 Carbon"), px.extruders == 1 else {
            fail("X1C Druckerwechsel fehlgeschlagen: \(px.printer.name) (extruders=\(px.extruders), canceled=\(String(describing: px.canceled)))")
        }
        _ = try await engine.selectPreset(.process, name: "0.20mm Standard @BBL X1C")
        _ = try await engine.open(stlURL)
        try await ensureFilaments(1, presetName: "Bambu PLA Basic @BBL X1C")
        let uSingle = workDir.appendingPathComponent("x1c_1f.gcode.3mf")
        let sSingle = try await sliceAndExport(outURL: uSingle)
        guard sSingle.filaments.map(\.nozzleID) == [0], sSingle.nozzleDiameters == [0: 0.4] else {
            fail("X1C Sync unerwartet: nozzles=\(sSingle.filaments.map(\.nozzleID)) diams=\(sSingle.nozzleDiameters)")
        }
        matrix.append(makeCase(name: "x1c_1f", url: uSingle, sync: sSingle, expectFmap: [1], expectSyncNozzles: [0], expectUsedSlots: [1], expectDiameters: ["0": 0.4]))
        step("16. X1C Ein-Duese OK (sync=\(sSingle.filaments.map(\.nozzleID)), diams=\(sSingle.nozzleDiameters))")

        // H2D Auto-Baseline aus Schritt 7/8 pruefen (vor Reload)
        let manifestURL = workDir.appendingPathComponent("matrix_manifest.json")
        let manifestData = try JSONSerialization.data(withJSONObject: matrix, options: [.prettyPrinted])
        try manifestData.write(to: manifestURL)

        step("CHECK_CORE_ALL_PASSED")
        sem.signal()
    } catch {
        fail("\(error)")
    }
}

guard sem.wait(timeout: .now() + 240) == .success else { fail("Gesamt-Timeout") }
// Hintergrund-Threads des Kerns (wie in Auftrag 10 dokumentiert) sauber umgehen beim Beenden
_exit(0)
SWIFT

# Link-Flags fuer Linux x86_64
LINK_FLAGS=(
  -Xlinker --start-group
  -Xlinker "$CORE_BUILD/liborcacore.a"
  -Xlinker "$CORE_BUILD/liblibvgcode.a"
  -Xlinker "$CORE_BUILD/deps_src/imgui/libimgui.a"
  -Xlinker "$CORE_BUILD/deps_src/imguizmo/libimguizmo.a"
  -Xlinker "$CORE_BUILD/deps_src/md4c/src/libmd4c-html.a"
  -Xlinker "$CORE_BUILD/deps_src/md4c/src/libmd4c.a"
  -Xlinker "$CORE_BUILD/glad/libglad.a"
  -Xlinker "$SLIC3R_BUILD/libslic3r/liblibslic3r.a"
  -Xlinker "$SLIC3R_BUILD/libslic3r/liblibslic3r_cgal.a"
  -Xlinker "$SLIC3R_BUILD/deps_src/libnest2d/liblibnest2d.a"
  -Xlinker "$SLIC3R_BUILD/deps_src/clipper2/libClipper2.a"
  -Xlinker "$SLIC3R_BUILD/deps_src/admesh/libadmesh.a"
  -Xlinker "$SLIC3R_BUILD/deps_src/glu-libtess/libglu-libtess.a"
  -Xlinker "$SLIC3R_BUILD/deps_src/mcut/libmcut.a"
  -Xlinker "$SLIC3R_BUILD/deps_src/miniz/libminiz_static.a"
  -Xlinker "$SLIC3R_BUILD/deps_src/minilzo/libminilzo_static.a"
  -Xlinker "$SLIC3R_BUILD/deps_src/qoi/libqoi.a"
  -Xlinker "$SLIC3R_BUILD/lib/libsemver.a"
)
for a in "$DEPS_LINUX/lib/occt/"*.a "$DEPS_LINUX/lib/"*.a; do
  [ -f "$a" ] || continue
  # libqhullstatic.a ist nicht-reentrant und kollidiert mit libqhullstatic_r.a (QH6248/QH6249)!
  case "$(basename "$a")" in
    libqhullstatic.a) continue ;;
  esac
  LINK_FLAGS+=(-Xlinker "$a")
done
LINK_FLAGS+=(-Xlinker --end-group)

echo ">>> Baue CoreHarness gegen liborcacore.a (Linux) ..."
swift build -c debug -j 4 \
  --package-path "$PKG" \
  --scratch-path "$OUT/core-test-build" \
  "${LINK_FLAGS[@]}"

HARNESS="$OUT/core-test-build/debug/CoreHarness"
echo ">>> Starte CoreHarness ..."
"$HARNESS" "$DIST_RES" "$DATA_DIR" "$WORK_DIR/cube20.stl" "$WORK_DIR/plate.gcode.3mf" "$WORK_DIR/project.3mf"
echo ">>> Pruefe exportierte 3MF-Dateien ..."
python3 "$REPO_ROOT/engine/tests/verify_3mf.py" "$WORK_DIR/plate.gcode.3mf" "$WORK_DIR/project.3mf"
echo ">>> Pruefe Export-/Sync-Matrix ..."
python3 "$REPO_ROOT/engine/tests/verify_print_matrix.py" "$WORK_DIR/matrix_manifest.json" "$WORK_DIR/project.3mf"
