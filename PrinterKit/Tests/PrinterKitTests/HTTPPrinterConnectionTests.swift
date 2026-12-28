import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import PrinterKit

private final class StubPrinterHTTP: URLProtocol, @unchecked Sendable {
    private static let aliasLock = NSLock()
    nonisolated(unsafe) private static var firstAliasUpload = true
    static let startReceived = XCTestExpectation(description: "OctoPrint received start request")
    static let scriptReceived = XCTestExpectation(description: "Script held by Moonraker")
    private static let requestLock = NSLock()
    nonisolated(unsafe) private static var posts: [String: [(String, Data)]] = [:]

    static func settings(_ host: String) -> [(String, Data)] {
        requestLock.withLock { posts[host] ?? [] }
    }

    private func record(_ host: String, _ path: String) {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 512)
            while true {
                let count = stream.read(&bytes, maxLength: 512)
                if count <= 0 { break }
                data.append(contentsOf: bytes.prefix(count))
            }
        }
        Self.requestLock.withLock { Self.posts[host, default: []].append((path, data)) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host, let client else { return }
        let status: Int
        let body: String
        if request.value(forHTTPHeaderField: "X-Api-Key") != "invented-key" || host == "bad-key.invalid" {
            (status, body) = (401, #"{"error":"Unauthorized"}"#)
        } else if host == "forbidden.invalid" {
            (status, body) = (403, #"{"error":"Forbidden"}"#)
        } else {
            switch (request.httpMethod, url.path) {
            case ("GET", "/prefix/printer/objects/list"):
                switch host {
                case "controls.invalid", "blocked.invalid":
                    (status, body) = (200, #"{"result":{"objects":["print_stats","virtual_sdcard","extruder","heater_bed","fan","gcode_move","configfile","temperature_sensor room","temperature_sensor Chamber_Air","led tool_led","neopixel case_light","output_pin other"]}}"#)
                case "pin.invalid":
                    (status, body) = (200, #"{"result":{"objects":["output_pin chamber_lamp","heater_generic chamber","gcode_move"]}}"#)
                default:
                    (status, body) = (200, #"{"result":{"objects":["print_stats","virtual_sdcard","extruder","heater_bed","heater_fan hotend","temperature_sensor ambient","led case_light\nM107","output_pin lamp\"","neopixel led EXTRA=1","dotstar unrelated"]}}"#)
                }
            case ("GET", "/prefix/printer/objects/query") where url.query == "print_stats=state":
                let current = host == "192.0.2.21" ? "printing" : "standby"
                (status, body) = (200, #"{"result":{"status":{"print_stats":{"state":"\#(current)"}}}}"#)
            case ("GET", "/prefix/printer/objects/query") where host == "controls.invalid" || host == "blocked.invalid":
                let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
                let expected: Set<String> = ["print_stats", "virtual_sdcard", "extruder", "heater_bed", "fan",
                                             "gcode_move", "temperature_sensor Chamber_Air", "neopixel case_light"]
                let initial = items.contains(URLQueryItem(name: "configfile", value: "settings"))
                guard Set(items.map(\.name)) == (initial ? expected.union(["configfile"]) : expected) else {
                    client.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
                let settings = initial ? #""configfile":{"settings":{"extruder":{"max_temp":325},"heater_bed":{"max_temp":95}}},"# : ""
                (status, body) = (200, """
                {"result":{"status":{\(settings)
                "print_stats":{"state":"printing","info":{"current_layer":\(initial ? 7 : 8),"total_layer":75}},
                "virtual_sdcard":{"progress":0.1},"extruder":{"temperature":211,"target":215},
                "heater_bed":{"temperature":60,"target":60},"temperature_sensor Chamber_Air":{"temperature":32.5},
                "fan":{"speed":0.45},"gcode_move":{"speed_factor":1.25},
                "neopixel case_light":{"color_data":[[0,0,0,0],[0,0,0.2,0]]}}}}
                """)
            case ("GET", "/prefix/printer/objects/query") where host == "pin.invalid":
                (status, body) = (200, #"{"result":{"status":{"output_pin chamber_lamp":{"value":0},"heater_generic chamber":{"temperature":40,"target":45},"gcode_move":{"speed_factor":1}}}}"#)
            case ("GET", "/prefix/printer/objects/query"):
                let names = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name) ?? []
                guard Set(names) == ["print_stats", "virtual_sdcard", "extruder", "heater_bed"] else {
                    client.urlProtocol(self, didFailWithError: URLError(.badURL))
                    return
                }
                (status, body) = (200, """
                {"result":{"status":{"print_stats":{"state":"printing","print_duration":60},
                "virtual_sdcard":{"progress":0.5},"extruder":{"temperature":210.5,"target":215},
                "heater_bed":{"temperature":60,"target":60}}}}
                """)
            case ("GET", "/prefix/server/webcams/list"):
                (status, body) = (200, #"{"result":{"webcams":[]}}"#)
            case ("POST", "/prefix/printer/gcode/script"):
                record(host, url.path)
                if host == "blocked.invalid" {
                    Self.scriptReceived.fulfill()
                    return
                }
                (status, body) = host == "rejected.invalid" ? (200, #"{"error":{"message":"Rejected"}}"#) : (200, #"{"result":"ok"}"#)
            case ("POST", "/prefix/server/files/upload"):
                if host == "started.invalid" {
                    (status, body) = (201, #"{"item":{"root":"gcodes","path":"job.gcode"},"print_started":true}"#)
                } else if host == "queued.invalid" {
                    (status, body) = (201, #"{"item":{"root":"gcodes","path":"job.gcode"},"print_queued":true}"#)
                } else {
                    (status, body) = (201, #"{"item":{"root":"gcodes","path":"job.gcode"}}"#)
                }
            case ("POST", "/prefix/printer/print/start"):
                if host == "timeout.invalid" {
                    client.urlProtocol(self, didFailWithError: URLError(.timedOut))
                    return
                }
                (status, body) = (200, #"{"result":"ok"}"#)
            case ("POST", "/prefix/printer/print/pause"), ("POST", "/prefix/printer/print/resume"):
                (status, body) = (200, #"{"result":"ok"}"#)
            case ("POST", "/prefix/printer/print/cancel"):
                (status, body) = (409, #"{"error":"No job"}"#)
            case ("GET", "/api/job"):
                let current = host == "192.0.2.22" ? "Paused" : "Operational"
                (status, body) = (200, #"{"state":"\#(current)","progress":{"completion":42.5,"printTimeLeft":120}}"#)
            case ("GET", "/api/printer") where host == "offline.invalid":
                (status, body) = (409, "{}")
            case ("GET", "/api/printer"):
                (status, body) = (200, #"{"temperature":{"tool0":{"actual":215,"target":220},"bed":{"actual":60,"target":61}}}"#)
            case ("POST", "/api/printer/tool"), ("POST", "/api/printer/bed"), ("POST", "/api/printer/printhead"):
                record(host, url.path)
                (status, body) = host == "limits.invalid" ? (400, "{}") : (204, "")
            case ("GET", "/api/settings"):
                (status, body) = (200, #"{"webcam":{"webcams":[]}}"#)
            case ("POST", "/api/job"):
                (status, body) = (204, "")
            case ("POST", "/api/files/local") where host == "full.invalid":
                (status, body) = (507, #"{"error":"No space left on device"}"#)
            case ("POST", "/api/files/local") where host == "started.invalid":
                (status, body) = (201, #"{"file":{"path":"job.gcode"},"done":true,"effectivePrint":true}"#)
            case ("POST", "/api/files/local") where host == "ambiguous.invalid":
                (status, body) = (201, #"{"files":{"local":{"name":"job.gcode","origin":"local"}},"done":true}"#)
            case ("POST", "/api/files/local") where host == "alias.invalid":
                let first = Self.aliasLock.withLock {
                    defer { Self.firstAliasUpload.toggle() }
                    return Self.firstAliasUpload
                }
                if !first {
                    client.urlProtocol(self, didFailWithError: URLError(.timedOut))
                    return
                }
                (status, body) = (201, #"{"files":{"local":{"path":"normalized.gcode"}},"done":true}"#)
            case ("POST", "/api/files/local"):
                (status, body) = (201, #"{"files":{"local":{"name":"normalized.gcode","path":"jobs/normalized.gcode","origin":"local"}},"done":true}"#)
            case ("POST", "/api/files/local/jobs/normalized.gcode"):
                if host == "interrupt.invalid" {
                    Self.startReceived.fulfill()
                    return
                }
                (status, body) = (204, "")
            default:
                (status, body) = (404, "{}")
            }
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status,
                                             httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client.urlProtocol(self, didLoad: Data(body.utf8)) }
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class HTTPPrinterConnectionTests: XCTestCase, @unchecked Sendable {
    private func assertRejected(_ settings: [PrinterSetting], on printer: any PrinterConnection,
                                expected: PrinterConnectionError = .commandRejected) async {
        for setting in settings {
            do {
                try await printer.set(setting)
                XCTFail("Accepted \(setting)")
            } catch { XCTAssertEqual(error as? PrinterConnectionError, expected, "\(setting)") }
        }
    }

    private func scripts(_ host: String) throws -> [String] {
        try StubPrinterHTTP.settings(host).map { route, data in
            XCTAssertEqual(route, "/prefix/printer/gcode/script")
            return try XCTUnwrap(JSONDecoder().decode([String: String].self, from: data)["script"])
        }
    }

    func testMoonrakerDiscoveryTelemetryAndAllSettings() async throws {
        let printer: any PrinterConnection = try makePrinter(.moonraker, "http://controls.invalid/prefix")
        var stream = await printer.states().makeAsyncIterator()
        let initial = await stream.next()
        XCTAssertEqual(initial?.controls, [])
        await assertRejected([.light(true)], on: printer, expected: .unreachable)
        try await printer.connect()
        let state = await stream.next()
        XCTAssertEqual(state?.controls, [.nozzle, .bed, .fan, .speed, .light, .job])
        XCTAssertEqual(state?.nozzleMaximum, 325)
        XCTAssertEqual(state?.bedMaximum, 95)
        XCTAssertEqual(state?.currentLayer, 7)
        XCTAssertEqual(state?.totalLayers, 75)
        XCTAssertEqual(state?.fans, [PrinterFan(percent: 45)])
        XCTAssertEqual(state?.speedPercent, 125)
        XCTAssertEqual(state?.chamber.current, 32.5)
        XCTAssertNil(state?.chamber.target)
        XCTAssertEqual(state?.light, true)
        let capabilities = await printer.capabilities()
        XCTAssertTrue(capabilities.contains(.light))
        for setting in [PrinterSetting.nozzle(325), .nozzle(0), .bed(95), .bed(0), .speed(10), .speed(300),
                        .fan(0), .fan(50), .fan(100), .light(true), .light(false)] {
            try await printer.set(setting)
        }
        await assertRejected([.nozzle(326), .nozzle(-1), .bed(96), .bed(-1), .speed(9), .speed(301),
                              .fan(-1), .fan(101), .fan(Int.max), .fan(50, id: 1), .nozzle(200, id: 1),
                              .chamber(45)], on: printer)
        XCTAssertEqual(try scripts("controls.invalid"), [
            "SET_HEATER_TEMPERATURE HEATER=extruder TARGET=325", "SET_HEATER_TEMPERATURE HEATER=extruder TARGET=0",
            "SET_HEATER_TEMPERATURE HEATER=heater_bed TARGET=95", "SET_HEATER_TEMPERATURE HEATER=heater_bed TARGET=0",
            "M220 S10", "M220 S300", "M107", "M106 S128", "M106 S255",
            "SET_LED LED=case_light RED=1 GREEN=1 BLUE=1 SYNC=0", "SET_LED LED=case_light RED=0 GREEN=0 BLUE=0 SYNC=0"
        ])
        await printer.disconnect()
        let disconnected = await stream.next()
        XCTAssertEqual(disconnected?.controls, [])
        await assertRejected([.speed(100)], on: printer, expected: .unreachable)
    }

    func testMoonrakerPinAndChamberHeaterWithoutBedOrTool() async throws {
        let printer = try makePrinter(.moonraker, "http://pin.invalid/prefix")
        try await printer.connect()
        var stream = await printer.states().makeAsyncIterator()
        let state = await stream.next()
        XCTAssertEqual(state?.controls, [.speed, .light])
        XCTAssertEqual(state?.light, false)
        XCTAssertEqual(state?.chamber.current, 40)
        XCTAssertEqual(state?.chamber.target, 45)
        try await printer.set(.light(true))
        try await printer.set(.light(false))
        await assertRejected([.fan(30), .nozzle(0), .bed(0)], on: printer)
        XCTAssertEqual(try scripts("pin.invalid"), ["SET_PIN PIN=chamber_lamp VALUE=1", "SET_PIN PIN=chamber_lamp VALUE=0"])
        await printer.disconnect()
    }

    func testMoonrakerLightChannelsAndPinScaleFromConfig() throws {
        for (object, config, channels) in [
            ("led chamber_led", ["white_pin": "test"], "RED=0 GREEN=0 BLUE=0 WHITE=1"),
            ("neopixel chamber_led", ["color_order": "GRBW"], "RED=0 GREEN=0 BLUE=0 WHITE=1"),
            ("dotstar chamber_led", ["color_order": "BGR"], "RED=1 GREEN=1 BLUE=1")
        ] {
            var objects = try MoonrakerObjects([object, "configfile"])
            var snapshot = PrinterSnapshot()
            let colors: [[Double]] = [[0, 0, 0, 0]]
            objects.read(["configfile": ["settings": [object: config]], object: ["color_data": colors]], into: &snapshot)
            XCTAssertEqual(snapshot.light, false)
            XCTAssertEqual(try objects.script(.light(true)), "SET_LED LED=chamber_led \(channels) SYNC=0")
        }
        let pin = "output_pin case_lamp"
        var objects = try MoonrakerObjects([pin, "configfile"])
        var snapshot = PrinterSnapshot()
        objects.read(["configfile": ["settings": [pin: ["scale": 255.0]]], pin: ["value": 0.3]], into: &snapshot)
        XCTAssertEqual(snapshot.light, true)
        XCTAssertEqual(try objects.script(.light(true)), "SET_PIN PIN=case_lamp VALUE=255.0")
    }

    func testMoonrakerWithoutLightOrFanIgnoresUnsafeNamesAndUnrelatedSensors() async throws {
        let printer = try makePrinter(.moonraker, "http://minimal.invalid/prefix")
        try await printer.connect()
        var stream = await printer.states().makeAsyncIterator()
        let state = await stream.next()
        XCTAssertEqual(state?.controls, [.job, .nozzle, .bed])
        XCTAssertEqual(state?.fans, [])
        XCTAssertNil(state?.speedPercent)
        XCTAssertNil(state?.light)
        XCTAssertNil(state?.chamber.current)
        XCTAssertNil(state?.nozzleMaximum)
        XCTAssertNil(state?.bedMaximum)
        await assertRejected([.light(true), .fan(30), .speed(100), .nozzle(301), .bed(121)], on: printer)
        XCTAssertEqual(try scripts("minimal.invalid"), [])
        await printer.disconnect()
    }

    func testMoonrakerPollsWhileScriptIsBlocked() async throws {
        let printer = try makePrinter(.moonraker, "http://blocked.invalid/prefix", pollInterval: .milliseconds(50))
        try await printer.connect()
        let command = Task { try await printer.set(.fan(40)) }
        defer { command.cancel() }
        await fulfillment(of: [StubPrinterHTTP.scriptReceived], timeout: 2)
        let polled = expectation(description: "Another poll while waiting for the script")
        let reader = Task {
            var stream = await printer.states().makeAsyncIterator()
            _ = await stream.next()
            if let state = await stream.next() {
                XCTAssertEqual(state.currentLayer, 8)
                XCTAssertEqual(state.nozzleMaximum, 325)
                XCTAssertEqual(state.bedMaximum, 95)
                polled.fulfill()
            }
        }
        defer { reader.cancel() }
        await fulfillment(of: [polled], timeout: 2)
        await assertRejected([.speed(110)], on: printer, expected: .busy)
        await printer.disconnect()
        do {
            try await command.value
            XCTFail("Disconnected script reported success")
        } catch { XCTAssertEqual(error as? PrinterConnectionError, .cancelled) }
    }

    func testOctoPrintToolBedFeedrateAndFallbackLimits() async throws {
        let printer = try makePrinter(.octoPrint, "http://octocontrols.invalid")
        try await printer.connect()
        var stream = await printer.states().makeAsyncIterator()
        let state = await stream.next()
        XCTAssertEqual(state?.controls, [.job, .nozzle, .bed, .speed])
        XCTAssertNil(state?.light)
        XCTAssertEqual(state?.fans, [])
        XCTAssertNil(state?.speedPercent)
        for setting in [PrinterSetting.nozzle(300), .bed(120), .speed(125), .nozzle(0), .bed(0)] {
            try await printer.set(setting)
        }
        await assertRejected([.nozzle(301), .bed(121), .nozzle(-1), .bed(-1), .speed(9), .speed(301),
                              .light(false), .fan(0), .nozzle(220, id: 1), .chamber(45)], on: printer)
        let requests = StubPrinterHTTP.settings("octocontrols.invalid")
        XCTAssertEqual(requests.map { $0.0 }, ["tool", "bed", "printhead", "tool", "bed"].map { "/api/printer/" + $0 })
        let expected = [
            #"{"command":"target","targets":{"tool0":300}}"#, #"{"command":"target","target":120}"#,
            #"{"command":"feedrate","factor":125}"#, #"{"command":"target","targets":{"tool0":0}}"#,
            #"{"command":"target","target":0}"#
        ]
        for (request, json) in zip(requests, expected) {
            let actual = try JSONSerialization.jsonObject(with: request.1) as? NSDictionary
            XCTAssertEqual(actual, try JSONSerialization.jsonObject(with: Data(json.utf8)) as? NSDictionary)
        }
        await printer.disconnect()
        let disconnected = await stream.next()
        XCTAssertEqual(disconnected?.controls, [])
    }

    func testOctoPrintOfflineAndServerRejections() async throws {
        let offline = try makePrinter(.octoPrint, "http://offline.invalid")
        try await offline.connect()
        var stream = await offline.states().makeAsyncIterator()
        let state = await stream.next()
        XCTAssertEqual(state?.controls, [])
        await assertRejected([.nozzle(100), .speed(100), .bed(50)], on: offline)
        await offline.disconnect()
        let limited = try makePrinter(.octoPrint, "http://limits.invalid")
        try await limited.connect()
        await assertRejected([.speed(250)], on: limited)
        XCTAssertEqual(StubPrinterHTTP.settings("limits.invalid").count, 1)
        await limited.disconnect()
        let rejected = try makePrinter(.moonraker, "http://rejected.invalid/prefix")
        try await rejected.connect()
        await assertRejected([.bed(60)], on: rejected)
        XCTAssertEqual(try scripts("rejected.invalid"), ["SET_HEATER_TEMPERATURE HEATER=heater_bed TARGET=60"])
        await rejected.disconnect()
    }

    func testReleasingPrinterFinishesStateStream() async throws {
        var printer: HTTPPrinterConnection? = try makePrinter(.moonraker, "http://moonraker.invalid/prefix")
        let stream = await printer?.states()
        let updates = try XCTUnwrap(stream)
        let ended = expectation(description: "State stream ended")
        let reader = Task {
            for await _ in updates {}
            ended.fulfill()
        }
        defer { reader.cancel() }
        printer = nil
        await fulfillment(of: [ended], timeout: 2)
    }

    func testLostUploadResponseInvalidatesPotentiallyOverwrittenRemotePath() async throws {
        let printer = try makePrinter(.octoPrint, "http://alias.invalid")
        try await printer.connect()
        let first = try fixture()
        let second = try fixture()
        defer {
            try? FileManager.default.removeItem(at: first)
            try? FileManager.default.removeItem(at: second)
        }
        let prior = try await printer.upload(file: first, progress: { _ in })
        do {
            _ = try await printer.upload(file: second, progress: { _ in })
            XCTFail("Expected upload timeout after server-side name normalization")
        } catch { XCTAssertEqual(error as? PrinterConnectionError, .unreachable) }
        await assertExpired(prior, on: printer)
        await printer.disconnect()
    }

    func testOctoPrintDoesNotGuessRootPathFromBasename() async throws {
        let printer = try makePrinter(.octoPrint, "http://ambiguous.invalid")
        try await printer.connect()
        let file = try fixture()
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            _ = try await printer.upload(file: file, progress: { _ in })
            XCTFail("Accepted a filename without a confirmed printer path")
        } catch { XCTAssertEqual(error as? PrinterConnectionError, .uploadNotConfirmed) }
        await printer.disconnect()
    }

    func testFreshHTTPProbeBlocksRunningAndPausedJobs() async throws {
        let file = try fixture()
        defer { try? FileManager.default.removeItem(at: file) }
        for (kind, url) in [(HTTPPrinterKind.moonraker, "http://192.0.2.21/prefix"),
                            (.octoPrint, "http://192.0.2.22")] {
            let printer = try makePrinter(kind, url)
            try await printer.connect()
            let upload = try await printer.upload(file: file) { _ in }
            do {
                try await printer.start(.init(upload: upload))
                XCTFail("Started over a busy printer")
            } catch { XCTAssertEqual(error as? PrinterConnectionError, .printerBusy) }
            await printer.disconnect()
        }
    }

    func testReceiptsExpireAfterStartOrDisconnectOnBothHosts() async throws {
        let file = try fixture()
        defer { try? FileManager.default.removeItem(at: file) }
        for (kind, url) in [(HTTPPrinterKind.moonraker, "http://moonraker.invalid/prefix"),
                            (.octoPrint, "http://octoprint.invalid")] {
            let printer = try makePrinter(kind, url)
            try await printer.connect()
            let first = try await printer.upload(file: file, progress: { _ in })
            try await printer.start(.init(upload: first))
            await assertExpired(first, on: printer)
            let second = try await printer.upload(file: file, progress: { _ in })
            await printer.disconnect()
            try await printer.connect()
            await assertExpired(second, on: printer)
            await printer.disconnect()
        }
    }

    func testTimeoutConsumesMoonrakerReceipt() async throws {
        let file = try fixture()
        defer { try? FileManager.default.removeItem(at: file) }
        let printer = try makePrinter(.moonraker, "http://timeout.invalid/prefix")
        try await printer.connect()
        let receipt = try await printer.upload(file: file, progress: { _ in })
        do {
            try await printer.start(.init(upload: receipt))
            XCTFail("Expected an unconfirmed start")
        } catch { XCTAssertEqual(error as? PrinterConnectionError, .printStartUnconfirmed) }
        await assertExpired(receipt, on: printer)
        await printer.disconnect()
    }

    func testDisconnectDuringOctoPrintStartDoesNotPermitReplay() async throws {
        let file = try fixture()
        defer { try? FileManager.default.removeItem(at: file) }
        let printer = try makePrinter(.octoPrint, "http://interrupt.invalid")
        try await printer.connect()
        let upload = try await printer.upload(file: file, progress: { _ in })
        let start = Task { try await printer.start(.init(upload: upload)) }
        defer { start.cancel() }
        await fulfillment(of: [StubPrinterHTTP.startReceived], timeout: 2)
        await printer.disconnect()
        do {
            try await start.value
            XCTFail("Missing start response reported success")
        } catch { XCTAssertEqual(error as? PrinterConnectionError, .printStartUnconfirmed) }
        try await printer.connect()
        await assertExpired(upload, on: printer)
        await printer.disconnect()
    }

    func testAlreadyStartedOrQueuedUploadsCannotAuthorizeAnotherStart() async throws {
        let file = try fixture()
        defer { try? FileManager.default.removeItem(at: file) }
        for (kind, url) in [(HTTPPrinterKind.moonraker, "http://started.invalid/prefix"),
                            (.moonraker, "http://queued.invalid/prefix"), (.octoPrint, "http://started.invalid")] {
            let printer = try makePrinter(kind, url)
            try await printer.connect()
            do {
                _ = try await printer.upload(file: file, progress: { _ in })
                XCTFail("Upload response reported an existing print")
            } catch { XCTAssertEqual(error as? PrinterConnectionError, .printStartUnconfirmed) }
            await printer.disconnect()
        }
    }

    private func assertExpired(_ receipt: PrinterUpload, on printer: HTTPPrinterConnection) async {
        do {
            try await printer.start(.init(upload: receipt))
            XCTFail("Reused an expired receipt")
        } catch { XCTAssertEqual(error as? PrinterConnectionError, .uploadNotConfirmed) }
    }

    func testMoonrakerStatusCommandsAndHTTPFailure() async throws {
        let printer = try makePrinter(.moonraker, "http://moonraker.invalid/prefix")
        try await printer.connect()
        var updates = await printer.states().makeAsyncIterator()
        let status = await updates.next()
        XCTAssertEqual(status?.status, .running)
        XCTAssertEqual(status?.progressPercent, 50)
        XCTAssertEqual(status?.remainingSeconds, 60)
        XCTAssertEqual(status?.nozzle.current, 210.5)
        XCTAssertEqual(status?.bed.target, 60)
        try await printer.pause()
        try await printer.resume()
        do {
            try await printer.stop()
            XCTFail("Expected HTTP conflict")
        } catch {
            XCTAssertEqual(error as? PrinterConnectionError, .httpStatus(409))
        }
        await printer.disconnect()
    }

    func testOctoPrintUploadMustBeConfirmedAndUsesReturnedPath() async throws {
        let printer = try makePrinter(.octoPrint, "http://octoprint.invalid")
        try await printer.connect()
        var updates = await printer.states().makeAsyncIterator()
        let status = await updates.next()
        XCTAssertEqual(status?.status, .idle)
        XCTAssertEqual(status?.progressPercent, 42.5)
        XCTAssertEqual(status?.remainingSeconds, 120)
        XCTAssertEqual(status?.nozzle.target, 220)
        do {
            try await printer.start(.init(upload: PrinterUpload(path: "jobs/normalized.gcode")))
            XCTFail("Expected missing upload confirmation")
        } catch {
            XCTAssertEqual(error as? PrinterConnectionError, .uploadNotConfirmed)
        }
        let file = try fixture()
        defer { try? FileManager.default.removeItem(at: file) }
        let upload = try await printer.upload(file: file, progress: { _ in })
        XCTAssertEqual(upload.path, "jobs/normalized.gcode")
        try await printer.start(.init(upload: upload))
        try await printer.resume()
        try await printer.stop()
        await printer.disconnect()
    }

    func testInvalidAPIKeyAuthorizationAndFullStorage() async throws {
        for (host, expected) in [("bad-key.invalid", PrinterConnectionError.invalidAccessCode),
                                 ("forbidden.invalid", .authorizationRequired)] {
            for kind in [HTTPPrinterKind.moonraker, .octoPrint] {
                let printer = try makePrinter(kind, "http://" + host)
                do {
                    try await printer.connect()
                    XCTFail("Expected HTTP authorization failure")
                } catch {
                    XCTAssertEqual(error as? PrinterConnectionError, expected)
                }
            }
        }
        let full = try makePrinter(.octoPrint, "http://full.invalid")
        try await full.connect()
        let file = try fixture()
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            _ = try await full.upload(file: file, progress: { _ in })
            XCTFail("Expected HTTP storage failure")
        } catch {
            XCTAssertEqual(error as? PrinterConnectionError, .storageFull)
        }
        await full.disconnect()
    }

    private func makePrinter(_ kind: HTTPPrinterKind, _ address: String,
                             pollInterval: Duration = .seconds(2)) throws -> HTTPPrinterConnection {
        let config = URLSessionConfiguration.ephemeral
        if address.contains("blocked.invalid") { config.httpMaximumConnectionsPerHost = 1 }
        config.protocolClasses = [StubPrinterHTTP.self]
        return try HTTPPrinterConnection(kind: kind, baseURL: XCTUnwrap(URL(string: address)),
                                         apiKey: "invented-key", configuration: config, pollInterval: pollInterval)
    }

    private func fixture() throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gcode")
        try Data("G90\n".utf8).write(to: file)
        return file
    }
}
