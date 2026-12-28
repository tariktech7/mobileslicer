import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import PrinterKit

private struct Reply: Sendable {
    let route: String
    let response: String
    let status: Int
    let contains: [String]
    let headers: [String: String]
    let query: [String: String]
    let excludes: [String]

    init(_ route: String, _ response: String = "{}", _ status: Int = 200, contains: [String] = [],
         headers: [String: String] = [:], query: [String: String] = [:], excludes: [String] = []) {
        self.route = route
        self.response = response
        self.status = status
        self.contains = contains
        self.headers = headers
        self.query = query
        self.excludes = excludes
    }
}

private actor ScriptedHost: HostTransport {
    var replies: [Reply]
    private(set) var waitingForReply = false
    init(_ replies: [Reply]) { self.replies = replies }

    func finished() { XCTAssertTrue(replies.isEmpty, "Missing request for \(replies.first?.route ?? "")") }

    private func take(_ route: String, request: URLRequest? = nil, bytes: Data = Data()) throws -> Reply {
        guard !replies.isEmpty else {
            XCTFail("Unexpected request for \(route)")
            throw PrinterConnectionError.invalidResponse
        }
        let step = replies.removeFirst()
        XCTAssertEqual(route, step.route)
        let text = String(decoding: bytes, as: UTF8.self)
        for part in step.contains { XCTAssertTrue(text.contains(part), "Missing field at \(route)") }
        for part in step.excludes { XCTAssertFalse(text.contains(part), "Unexpected field at \(route)") }
        if let request, let url = request.url {
            XCTAssertEqual(url.host, "printer.invalid")
            for (key, value) in step.headers { XCTAssertTrue(request.value(forHTTPHeaderField: key) == value) }
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            for (key, value) in step.query { XCTAssertTrue(items.contains(URLQueryItem(name: key, value: value))) }
        }
        return step
    }

    func http(_ request: URLRequest, body: HostBody?) async throws -> (Data, Int) {
        let data = try body.map { try Data(contentsOf: $0.file) } ?? request.httpBody ?? Data()
        let route = (request.httpMethod ?? "") + " " + (request.url?.path ?? "")
        let step = try take(route, request: request, bytes: data)
        if route.hasPrefix("PUT /api/v1/files/") {
            XCTAssertNil(request.value(forHTTPHeaderField: "Print-After-Upload"))
        }
        if step.status == -1 { throw URLError(.timedOut) }
        if step.status == -2 {
            waitingForReply = true
            try await Task.sleep(for: .seconds(5))
        }
        return (Data(step.response.utf8), step.status)
    }

    func socket(_ request: URLRequest, message: Data, reply: HostSocket) async throws -> Data {
        let step = try take("WS \(request.url?.port ?? 0)", request: request, bytes: message)
        if case .crealityPrint = reply { return Data() }
        let bytes = Data(step.response.utf8)
        guard try reply.accepts(bytes) else { throw PrinterConnectionError.invalidResponse }
        return bytes
    }

    func console(host: String, port: UInt16, frames: [HostFrame]) async throws {
        XCTAssertEqual(host, "printer.invalid")
        for frame in frames {
            switch frame {
            case .command(let command):
                let step = try take("TCP \(port) " + command)
                if step.status == 403 { throw PrinterConnectionError.invalidAccessCode }
                if step.status != 200 { throw PrinterConnectionError.commandRejected }
            case .file(let url, let size, _):
                let data = try Data(contentsOf: url)
                XCTAssertEqual(Int64(data.count), size)
                _ = try take("TCP file", bytes: data)
            }
        }
    }
}

final class PrinterHostsTests: XCTestCase, @unchecked Sendable {
    private let version = Reply("GET /api/version", #"{"api":"2","text":"PrusaLink","capabilities":{"upload-by-put":true}}"#,
                                headers: ["X-Api-Key": "invented-key"])
    private let status = Reply("GET /api/v1/status",
                               #"{"printer":{"state":"PRINTING","temp_nozzle":202,"target_bed":60},"job":{"id":12,"progress":37,"time_remaining":150}}"#)
    private let idle = Reply("GET /api/v1/status", #"{"printer":{"state":"IDLE"}}"#)
    private let free = Reply("GET /printer/list", #"{"data":[{"slug":"bench","job":"none","online":1}]}"#)
    private let storage = Reply("GET /api/v1/storage", #"{"storage_list":[{"path":"/sd","ro":true},{"path":"/usb","free_space":"1024"}]}"#)
    private let info = Reply("GET /printer/info", #"{"software":"Repetier-Server"}"#, headers: ["X-Api-Key": "invented-key"])
    private let printers = Reply("GET /printer/list", #"{"data":[{"slug":"bench","job":"sample","online":1,"done":35}]}"#)
    private let state = Reply("GET /printer/api/bench", #"{"bench":{"extruder":[{"tempRead":198,"tempSet":200}],"heatedBed":{"tempRead":58}}}"#,
                              query: ["a": "stateList"])
    private let astro = Reply("GET /api/version", #"{"api":"1","text":"AstroBox"}"#, headers: ["X-Api-Key": "invented-key"])
    private let flash = Reply("POST /detail", #"{"code":0}"#, contains: ["serialNumber", "checkCode"])
    private let variant = Reply("GET /api/v1/system/variant", #""Ultimaker S5""#)
    private let verify = Reply("GET /api/v1/auth/verify", #""ok""#)
    private let check = Reply("GET /api/v1/auth/check/invented-user", #"{"message":"authorized"}"#)

    private func setup(_ kind: PrinterHostKind, _ steps: [Reply], model: String = "", user: String = "") throws
        -> (HostConnection, ScriptedHost) {
        let wire = ScriptedHost(steps)
        let client = HostClient(kind: kind, base: try XCTUnwrap(kind.address("printer.invalid")), user: user,
                                key: kind.key == .none ? "" : "invented-key", model: model, wire: wire)
        XCTAssertFalse(String(reflecting: client).contains("invented-key"))
        return (HostConnection(client, pollInterval: .seconds(300)), wire)
    }

    private func fixture(_ name: String = "part.gcode", content: String = "G1 X1\n") throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let url = folder.appendingPathComponent(name)
        try Data(content.utf8).write(to: url)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        return url
    }

    private func fails(_ expected: PrinterConnectionError, _ operation: () async throws -> Void) async {
        do { try await operation(); XCTFail("Expected failure") }
        catch {
            XCTAssertEqual(error as? PrinterConnectionError, expected)
            XCTAssertFalse(String(reflecting: error).contains("invented-key"))
        }
    }

    private func snapshot(_ printer: HostConnection) async throws -> PrinterSnapshot {
        var stream = await printer.states().makeAsyncIterator()
        let next = await stream.next()
        return try XCTUnwrap(next)
    }

    func testFactoryAndCredentials() throws {
        for kind in PrinterHostKind.allCases {
            XCTAssertNil(kind.address("ftp://printer.invalid"))
            XCTAssertNil(kind.address("http://user" + "@printer.invalid"))
            let connection = try PrinterHosts.connection(kind, address: "printer.invalid",
                user: kind.user == .none ? "" : "invented-user",
                key: kind.key == .none ? "" : "invented-key", model: nil)
            XCTAssertFalse(String(reflecting: connection).contains("invented-key"))
            XCTAssertThrowsError(try PrinterHosts.connection(kind, address: "printer.invalid", user: "", key: "x\r\nbad", model: nil))
        }
        XCTAssertEqual(PrinterHostKind.moonraker.address("printer.invalid")?.port, 7125)
        XCTAssertEqual(PrinterHostKind.repetier.address("printer.invalid")?.port, 3344)
        XCTAssertTrue(PrinterHostKind.repetier.reportsStatus)
        XCTAssertFalse(PrinterHostKind.elegooLink.canStart(model: "ELEGOO Centauri Carbon 2 "))
        XCTAssertFalse(PrinterHostKind.flashAir.canStart(model: nil))
        XCTAssertThrowsError(try PrinterHosts.connection(.flashforge, address: "printer.invalid", user: "", key: "invented-key", model: nil))
        XCTAssertThrowsError(try PrinterHosts.connection(.elegooLink, address: "printer.invalid", user: "", key: "", model: "Elegoo Centauri Carbon 2"))
    }

    func testEveryNewHostRejectsUnauthorizedResponseAndRedirects() async throws {
        let probes: [(PrinterHostKind, String)] = [
            (.prusaLink, "GET /api/version"), (.duet, "GET /rr_connect"), (.creality, "GET /info"),
            (.elegooLink, "GET /system/info"), (.flashforge, "POST /detail"), (.repetier, "GET /printer/info"),
            (.mks, "TCP 8080 M105"), (.esp3d, "GET /command"), (.astroBox, "GET /api/version"),
            (.ultiMaker, "GET /api/v1/system/variant"), (.flashAir, "GET /command.cgi")
        ]
        for (kind, route) in probes {
            for code in [403, 302] where kind != .mks || code == 403 {
                let (printer, wire) = try setup(kind, [Reply(route, "invented-key", code)],
                                                 model: "Elegoo Centauri Carbon 2", user: "invented-user")
                await fails(code == 403 ? .invalidAccessCode : .httpStatus(302)) { try await printer.connect() }
                let s = try await snapshot(printer)
                XCTAssertTrue(s.controls.isEmpty)
                await wire.finished()
            }
        }
    }

    func testPrusaStorageAndCommands() async throws {
        let (p, wire) = try setup(.prusaLink, [
            version, status, storage,
            Reply("PUT /api/v1/files/usb/part.gcode", "", 201, contains: ["G1 X1"],
                  headers: ["Content-Type": "text/x.gcode", "Overwrite": "?1"]),
            idle,
            Reply("POST /api/v1/files/usb/part.gcode", "", 204),
            status, Reply("PUT /api/v1/job/12/pause"), status, Reply("PUT /api/v1/job/12/resume"),
            status, Reply("DELETE /api/v1/job/12"),
            Reply("GET /api/v1/storage", #"{"storage_list":[{"path":"/../unsafe"}]}"#)
        ])
        try await p.connect()
        let s = try await snapshot(p)
        XCTAssertEqual(s.nozzle.current, 202)
        XCTAssertEqual(s.bed.target, 60)
        XCTAssertEqual(s.progressPercent, 37)
        XCTAssertEqual(s.remainingSeconds, 150)
        XCTAssertEqual(s.controls, [.job])
        let file = try fixture()
        let upload = try await p.upload(file: file) { _ in }
        try await p.start(.init(upload: upload))
        await fails(.uploadNotConfirmed) { try await p.start(.init(upload: upload)) }
        XCTAssertEqual(s.jobID, 12)
        try await p.control(.pause, expectedJobID: s.jobID)
        try await p.control(.resume, expectedJobID: s.jobID)
        try await p.control(.stop, expectedJobID: s.jobID)
        await fails(.storageUnavailable) { _ = try await p.upload(file: file) { _ in } }
        await wire.finished()
    }

    func testDuetStandaloneAndSBC() async throws {
        let data = #"{"state":{"status":"processing"},"heat":{"bedHeaters":[0],"heaters":[{"current":58},{"current":199}]},"tools":[{"heaters":[1]}],"job":{"file":{"size":400},"filePosition":120}}"#
        for dsf in [true, false] {
            var script: [Reply] = dsf ? [
                Reply("GET /rr_connect", "", 404), Reply("GET /machine/connect", #"{"sessionKey":"fake"}"#),
                Reply("GET /machine/status", data, headers: ["X-Session-Key": "fake"]),
                Reply("PUT /machine/file/gcodes/part.gcode", "", 201)
            ] : [
                Reply("GET /rr_connect", #"{"err":0,"sessionKey":10}"#, query: ["password": "invented-key"]),
                Reply("GET /rr_model", "{\"result\":" + data + "}", headers: ["X-Session-Key": "10"]),
                Reply("POST /rr_upload", #"{"err":0}"#, query: ["name": "0:/gcodes/part.gcode"])
            ]
            func report(_ state: String) -> Reply {
                let body = #"{"state":{"status":"\#(state)"}}"#
                return dsf ? Reply("GET /machine/status", body) : Reply("GET /rr_model", #"{"result":\#(body)}"#)
            }
            func code(_ command: String) -> Reply {
                dsf ? Reply("POST /machine/code", "", contains: [command]) :
                    Reply("GET /rr_gcode", #"{"buff":256}"#, query: ["gcode": command])
            }
            script += [report("idle"), code("M32 \"0:/gcodes/part.gcode\""), code("M25"), code("M24"),
                       report("processing"), code("M25"), report("pausing"), report("paused"), code("M0"),
                       report("paused"), report("idle")]
            script.append(Reply(dsf ? "GET /machine/disconnect" : "GET /rr_disconnect"))
            let (p, wire) = try setup(.duet, script)
            try await p.connect()
            let s = try await snapshot(p)
            XCTAssertEqual(s.status, .running)
            XCTAssertEqual(s.nozzle.current, 199)
            XCTAssertEqual(s.progressPercent, 30)
            let upload = try await p.upload(file: fixture()) { _ in }
            try await p.start(.init(upload: upload))
            try await p.pause()
            try await p.resume()
            try await p.stop()
            await p.disconnect()
            await wire.finished()
        }
        let (denied, _) = try setup(.duet, [Reply("GET /rr_connect", #"{"err":1}"#)])
        await fails(.invalidAccessCode) { try await denied.connect() }
    }

    func testPrusaControlsRejectJobChangesBeforeSending() async throws {
        let displayed = Reply("GET /api/v1/status", #"{"printer":{"state":"PRINTING"},"job":{"id":11}}"#)
        for action in [PrinterJobControl.stop, .pause, .resume] {
            let (printer, wire) = try setup(.prusaLink, [version, displayed, status, idle])
            try await printer.connect()
            let shown = try await snapshot(printer)
            XCTAssertEqual(shown.jobID, 11)
            for _ in 0..<2 {
                await fails(.jobChanged) { try await printer.control(action, expectedJobID: shown.jobID) }
            }
            await wire.finished()
        }
        let (printer, wire) = try setup(.prusaLink, [version, displayed, displayed, Reply("DELETE /api/v1/job/11")])
        try await printer.connect()
        await fails(.jobChanged) { try await printer.control(.stop, expectedJobID: 10) }
        try await printer.control(.stop, expectedJobID: 11)
        await wire.finished()
    }

    func testLegacyDuetPausesBeforeItStops() async throws {
        let connect = Reply("GET /rr_connect", #"{"err":0}"#)
        let legacy = Reply("GET /rr_model", "", 404)
        func state(_ letter: String) -> Reply {
            Reply("GET /rr_status", #"{"status":"\#(letter)"}"#)
        }
        let (printer, wire) = try setup(.duet, [
            connect, legacy, state("P"), legacy, state("D"), legacy, state("S"),
            Reply("GET /rr_gcode", #"{"buff":256}"#, query: ["gcode": "M0"]),
            legacy, state("A"), legacy, state("I"), legacy, state("H")
        ])
        try await printer.connect()
        try await printer.stop()
        await fails(.stopUnconfirmed) { try await printer.stop() }
        await wire.finished()
    }

    func testDuetRequiresPauseAndStopConfirmation() async throws {
        let connect = Reply("GET /rr_connect", #"{"err":0}"#)
        let printing = Reply("GET /rr_model", #"{"result":{"state":{"status":"processing"}}}"#)
        let paused = Reply("GET /rr_model", #"{"result":{"state":{"status":"paused"}}}"#)
        let pause = Reply("GET /rr_gcode", #"{"buff":256}"#, query: ["gcode": "M25"])
        let stop = Reply("GET /rr_gcode", #"{"buff":256}"#, query: ["gcode": "M0"])
        let timeout = Reply("GET /rr_model", "", -1)
        for script in [[connect, printing, printing, pause, timeout],
                       [connect, paused, paused, stop, printing],
                       [connect, paused, paused, stop, timeout]] {
            let (printer, wire) = try setup(.duet, script)
            try await printer.connect()
            await fails(.stopUnconfirmed) { try await printer.stop() }
            await wire.finished()
        }
    }

    func testPrusaChecksStatusAfterUploadEvenIfInitiallyIdle() async throws {
        let put = Reply("PUT /api/v1/files/usb/part.gcode", "", 201)
        let unknown = Reply("GET /api/v1/status", #"{"printer":{"state":"UNKNOWN"}}"#)
        let lost = Reply("GET /api/v1/status", "", -1)
        let cases: [(Reply, PrinterConnectionError)] = [
            (status, .printerBusy), (unknown, .startStatusUnavailable), (lost, .startStatusUnavailable)
        ]
        for (response, expected) in cases {
            let (printer, wire) = try setup(.prusaLink, [version, idle, storage, put, response])
            try await printer.connect()
            let receipt = try await printer.upload(file: fixture()) { _ in }
            await fails(expected) {
                try await printer.start(.init(upload: receipt))
            }
            await wire.finished()
        }
    }

    func testDuetRefusesBusyPrinterAfterUpload() async throws {
        let (printer, wire) = try setup(.duet, [
            Reply("GET /rr_connect", #"{"err":0}"#),
            Reply("GET /rr_model", #"{"result":{"state":{"status":"idle"}}}"#),
            Reply("POST /rr_upload", #"{"err":0}"#),
            Reply("GET /rr_model", #"{"result":{"state":{"status":"processing"}}}"#)
        ])
        try await printer.connect()
        let receipt = try await printer.upload(file: fixture()) { _ in }
        await fails(.printerBusy) { try await printer.start(.init(upload: receipt)) }
        await wire.finished()
    }

    func testOnlyExplicitlyReadyStatesPermitStarting() throws {
        for busy in [BambuState.PrintStatus.preparing, .slicing, .running, .paused] {
            XCTAssertThrowsError(try PrinterSnapshot.requireReadyToStart(busy)) {
                XCTAssertEqual($0 as? PrinterConnectionError, .printerBusy)
            }
        }
        let unclear: [BambuState.PrintStatus?] = [nil, .failed, .unknown("Test")]
        for state in unclear {
            XCTAssertThrowsError(try PrinterSnapshot.requireReadyToStart(state)) {
                XCTAssertEqual($0 as? PrinterConnectionError, .startStatusUnavailable)
            }
        }
        XCTAssertNoThrow(try PrinterSnapshot.requireReadyToStart(.idle))
        XCTAssertNoThrow(try PrinterSnapshot.requireReadyToStart(.failed, afterFailure: true))
        XCTAssertThrowsError(try PrinterSnapshot.requireReadyToStart(.running, afterFailure: true))
        XCTAssertNoThrow(try PrinterSnapshot.requireReadyToStart(.finished))
    }

    func testRepetierRechecksJobBeforeAutostart() async throws {
        let offline = Reply("GET /printer/list", #"{"data":[{"slug":"bench","job":"none","online":0}]}"#)
        let newer = Reply("GET /printer/api/bench", #"{"bench":{"job":"other"}}"#)
        let cases: [([Reply], PrinterConnectionError)] = [
            ([printers, state], .printerBusy), ([free, newer], .printerBusy), ([offline], .startStatusUnavailable)
        ]
        for (replies, expected) in cases {
            let (printer, wire) = try setup(.repetier, [info, free, state] + replies)
            try await printer.connect()
            let file = try fixture()
            await fails(expected) {
                _ = try await printer.upload(file: file, start: true) { _ in }
            }
            await wire.finished()
        }
    }

    func testCancellationAfterAutostartDispatchIsNotAnUploadCancellation() async throws {
        for start in [true, false] {
            let accepted = start ? Reply("POST /printer/job/bench", "", -2, contains: ["autostart"]) :
                Reply("POST /printer/model/bench", "", -2, excludes: ["autostart"])
            var script = [info, free, state]
            if start { script += [free, state] }
            let (printer, wire) = try setup(.repetier, script + [accepted])
            try await printer.connect()
            let file = try fixture()
            let task = Task { try await printer.upload(file: file, start: start) { _ in } }
            defer { task.cancel() }
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                let received = await wire.waitingForReply
                if received { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            let sent = await wire.waitingForReply
            XCTAssertTrue(sent)
            task.cancel()
            await fails(start ? .printStartUnconfirmed : .cancelled) { _ = try await task.value }
            await wire.finished()
        }
    }

    func testRepetierNoImplicitQueueAndControls() async throws {
        let (p, wire) = try setup(.repetier, [
            info, printers, state,
            Reply("POST /printer/model/bench", contains: ["name=\"filename\"", "upload"], excludes: ["autostart"]),
            free, state,
            Reply("POST /printer/job/bench", contains: ["autostart", "true", "part.gcode"]),
            Reply("GET /printer/api/bench", query: ["a": "send", "data": #"{"cmd":"@pause"}"#]),
            Reply("GET /printer/api/bench", query: ["a": "continueJob"]),
            Reply("GET /printer/api/bench", query: ["a": "stopJob"])
        ])
        try await p.connect()
        let s = try await snapshot(p)
        XCTAssertEqual(s.status, .running)
        XCTAssertEqual(s.progressPercent, 35)
        XCTAssertEqual(s.bed.current, 58)
        let file = try fixture()
        let stored = try await p.upload(file: file) { _ in }
        await fails(.commandRejected) { try await p.start(.init(upload: stored)) }
        _ = try await p.upload(file: file, start: true) { _ in }
        try await p.pause()
        try await p.resume()
        try await p.stop()
        await wire.finished()
        let (ambiguous, _) = try setup(.repetier, [info, Reply("GET /printer/list", #"{"data":[{"slug":"a"},{"slug":"b"}]}"#)])
        await fails(.invalidResponse) { try await ambiguous.connect() }
    }

    func testCrealityCFSAndStart() async throws {
        let boxes = ##"{"boxsInfo":{"materialBoxs":[{"type":1,"state":1},{"type":0,"state":1,"materials":[{"id":0,"state":1,"type":"PLA","color":"#0123456"},{"id":1,"state":0}]}]}}"##
        let (p, wire) = try setup(.creality, [
            Reply("GET /info", #"{"model":"K1C"}"#, headers: ["Authorization": "Bearer invented-key"]),
            Reply("WS 9999", boxes, contains: ["boxsInfo"]),
            Reply("POST /upload/test_part.gcode", contains: ["test_part.gcode"], excludes: ["name=\"path\""]),
            Reply("WS 9999", contains: ["opGcodeFile", "usr", "printer_data", "test_part.gcode"]),
            Reply("POST /upload/test_part.gcode", #"{"success":false}"#)
        ])
        try await p.connect()
        let s = try await snapshot(p)
        XCTAssertNil(s.status)
        XCTAssertEqual(s.slots.count, 4)
        XCTAssertEqual(s.slots.first?.color, FilamentColor(hex: "123456FF"))
        XCTAssertEqual(s.slots.map(\.loaded), [true, false, nil, nil])
        let file = try fixture("test part.gcode")
        let upload = try await p.upload(file: file) { _ in }
        try await p.start(.init(upload: upload))
        await fails(.commandRejected) { _ = try await p.upload(file: file) { _ in } }
        await wire.finished()
    }

    func testCentauriChunkBoundariesAndAck() async throws {
        let first = Reply("POST /uploadFile/upload", #"{"code":"000000"}"#,
                          contains: ["S-File-MD5", "name=\"File\"", "Uuid", "TotalSize", "1048577"])
        let last = Reply("POST /uploadFile/upload", #"{"code":"000000"}"#, contains: ["1048576"])
        let (p, wire) = try setup(.elegooLink, [
            Reply("GET /", "ELEGOO", headers: ["X-Api-Key": "invented-key"]), first, last,
            Reply("WS 3030", #"{"Data":{"Cmd":128,"Data":{"Ack":0}}}"#, contains: ["part.gcode", "RequestID"]),
            first, last, Reply("WS 3030", #"{"Data":{"Cmd":128,"Data":{"Ack":1}}}"#)
        ], model: "Elegoo Centauri Carbon")
        try await p.connect()
        let file = try fixture(content: String(repeating: "G", count: 1_048_577))
        let upload = try await p.upload(file: file) { _ in }
        try await p.start(.init(upload: upload))
        let second = try await p.upload(file: file) { _ in }
        await fails(.commandRejected) { try await p.start(.init(upload: second)) }
        await fails(.uploadNotConfirmed) { try await p.start(.init(upload: second)) }
        await wire.finished()
    }

    func testCentauri2FileOnlyAndOtherElegoo() async throws {
        let (p, wire) = try setup(.elegooLink, [
            Reply("GET /system/info", #"{"error_code":0,"system_info":{"sn":"invented"}}"#,
                  headers: ["X-Token": "invented-key"], query: ["X-Token": "invented-key"]),
            Reply("PUT /upload", #"{"error_code":0}"#, contains: ["G1 X1"],
                  headers: ["Content-Range": "bytes 0-5/6", "X-File-Name": "part.gcode", "X-Token": "invented-key"])
        ], model: "Elegoo Centauri Carbon 2")
        try await p.connect()
        let file = try fixture()
        let upload = try await p.upload(file: file) { _ in }
        await fails(.commandRejected) { try await p.start(.init(upload: upload)) }
        await wire.finished()
        let (other, second) = try setup(.elegooLink, [
            Reply("GET /api/version", #"{"api":"1"}"#),
            Reply("POST /api/files/local", #"{"done":true,"files":{"local":{"path":"part.gcode"}}}"#, contains: ["false"]),
            Reply("POST /api/files/local/part.gcode", "", 204, contains: ["select", "true"])
        ])
        try await other.connect()
        let receipt = try await other.upload(file: file) { _ in }
        try await other.start(.init(upload: receipt))
        await second.finished()
    }

    func testFlashforgeHTTPAndAstroBoxExplicitStart() async throws {
        for kind in [PrinterHostKind.flashforge, .astroBox] {
            let isFlash = kind == .flashforge
            let route = isFlash ? "POST /uploadGcode" : "POST /api/files/local"
            let (p, wire) = try setup(kind, [
                isFlash ? flash : astro,
                Reply(route, contains: isFlash ? ["gcodeFile", "a_b.gcode"] : ["false"],
                      headers: isFlash ? ["printNow": "false", "fileSize": "6"] : [:]),
                Reply(route, isFlash ? "{}" : #"{"effectivePrint":true}"#, contains: isFlash ? ["gcodeFile"] : ["true"],
                      headers: isFlash ? ["printNow": "true", "checkCode": "invented-key"] : [:]),
                Reply(route, #"{"err":4}"#)
            ], user: isFlash ? "invented-user" : "")
            try await p.connect()
            let file = try fixture("a b.gcode")
            let stored = try await p.upload(file: file) { _ in }
            await fails(.commandRejected) { try await p.start(.init(upload: stored)) }
            _ = try await p.upload(file: file, start: true) { _ in }
            await fails(.commandRejected) { _ = try await p.upload(file: file) { _ in } }
            await wire.finished()
        }
    }

    func testFlashforgeConsole() async throws {
        let (p, wire) = try setup(.flashforge, [
            Reply("TCP 8899 ~M601 S1"), Reply("TCP 8899 ~M601 S1"), Reply("TCP 8899 ~M115"),
            Reply("TCP 8899 ~M640"), Reply("TCP 8899 ~M119"), Reply("TCP 8899 ~M28 6 0:/user/a_b.gcode"),
            Reply("TCP file", contains: ["G1 X1"]), Reply("TCP 8899 ~M29"), Reply("TCP 8899 ~M23 0:/user/a_b.gcode")
        ], model: "Adventurer 5M")
        try await p.connect()
        let file = try fixture("a b.gcode")
        let job = try await p.upload(file: file) { _ in }
        try await p.start(.init(upload: job))
        await wire.finished()
    }

    func testMKSAndESP3DSelectBeforeStarting() async throws {
        let file = try fixture("123456789.gcode")
        let bad = try fixture("a;M24.gcode")
        for kind in [PrinterHostKind.mks, .esp3d] {
            let steps: [Reply] = kind == .mks ? [
                Reply("TCP 8080 M105"), Reply("POST /upload", #"{"err":0}"#, query: ["X-Filename": "123456789.gcode"]),
                Reply("TCP 8080 M23 123456789.gcode"), Reply("TCP 8080 M24"), Reply("POST /upload", #"{"err":1}"#)
            ] : [
                Reply("GET /command", "ok", query: ["plain": "M105"]),
                Reply("POST /upload_serial", "ok", contains: ["12345678.gco"]),
                Reply("GET /command", "ok", query: ["plain": "M23 12345678.gco"]),
                Reply("GET /command", "ok", query: ["plain": "M24"]), Reply("POST /upload_serial", "Error")
            ]
            let (p, wire) = try setup(kind, steps)
            try await p.connect()
            await fails(.invalidFile) { _ = try await p.upload(file: bad) { _ in } }
            let job = try await p.upload(file: file) { _ in }
            try await p.start(.init(upload: job))
            await fails(.commandRejected) { _ = try await p.upload(file: file) { _ in } }
            await wire.finished()
        }
    }

    func testFlashAirNoStart() async throws {
        let (p, wire) = try setup(.flashAir, [
            Reply("GET /command.cgi", "1", query: ["op": "118"]),
            Reply("GET /upload.cgi", "SUCCESS", query: ["WRITEPROTECT": "ON"]),
            Reply("GET /upload.cgi", "SUCCESS", query: ["UPDIR": "/"]),
            Reply("POST /upload.cgi", "SUCCESS", contains: ["part.gcode"]), Reply("GET /upload.cgi", "FAIL")
        ])
        try await p.connect()
        let file = try fixture()
        let upload = try await p.upload(file: file) { _ in }
        await fails(.commandRejected) { try await p.start(.init(upload: upload)) }
        await fails(.commandRejected) { _ = try await p.upload(file: file, start: true) { _ in } }
        await fails(.commandRejected) { _ = try await p.upload(file: file) { _ in } }
        await wire.finished()
    }

    func testLostStartReplyAndDisconnectInvalidateReceipt() async throws {
        let current = Reply("GET /api/version", #"{"api":"2","text":"PrusaLink"}"#)
        let post = Reply("POST /api/files/usb", contains: ["false", "part.gcode"])
        let (p, wire) = try setup(.prusaLink, [
            current, status, storage, post, idle, Reply("POST /api/v1/files/usb/part.gcode", "", -1),
            storage, post, current, status
        ], user: "invented-user")
        try await p.connect()
        let file = try fixture()
        let first = try await p.upload(file: file) { _ in }
        await fails(.printStartUnconfirmed) { try await p.start(.init(upload: first)) }
        await fails(.uploadNotConfirmed) { try await p.start(.init(upload: first)) }
        let second = try await p.upload(file: file) { _ in }
        await p.disconnect()
        try await p.connect()
        await fails(.uploadNotConfirmed) { try await p.start(.init(upload: second)) }
        await wire.finished()
    }

    func testRefusesUnconfirmedFilesAndUnsupportedCommands() async throws {
        let (p, wire) = try setup(.elegooLink, [
            Reply("GET /api/version", #"{"api":"1"}"#),
            Reply("POST /api/files/local", #"{"done":true,"file":{"path":"../other.gcode"}}"#),
            Reply("POST /api/files/local", "<html>Login</html>"),
            Reply("POST /api/files/local", #"{"effectivePrint":true}"#)
        ])
        try await p.connect()
        let file = try fixture()
        for expected in [PrinterConnectionError.uploadNotConfirmed, .uploadNotConfirmed, .printStartUnconfirmed] {
            await fails(expected) { _ = try await p.upload(file: file) { _ in } }
        }
        await fails(.commandRejected) { try await p.pause() }
        await fails(.commandRejected) { try await p.set(.bed(50)) }
        await wire.finished()
    }

    func testUltiMakerRequiresExplicitStartAndKeepsSource() async throws {
        let (p, wire) = try setup(.ultiMaker, [
            variant, check, verify,
            Reply("POST /api/v1/print_job", #""ok""#, 201, contains: ["jobname", ";PRINT.TIME:62", "10-30"],
                  excludes: ["preamble", "10:30"])
        ], user: "invented-user")
        let content = "preamble\n;START_OF_HEADER\n;PRINT.TIME:0\n; generated by OrcaSlicer 10:30\n; estimated printing time (normal mode) = 1m 2s\n"
        let file = try fixture(content: content)
        try await p.connect()
        await fails(.commandRejected) { _ = try await p.upload(file: file) { _ in } }
        _ = try await p.upload(file: file, start: true) { _ in }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), content)
        await wire.finished()
        let (bad, _) = try setup(.ultiMaker, [variant, check, Reply("GET /api/v1/auth/verify", #""bad""#)], user: "invented-user")
        await fails(.invalidAccessCode) { try await bad.connect() }
    }
}
