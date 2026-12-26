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
                (status, body) = (200, #"{"state":"Paused","progress":{"completion":42.5,"printTimeLeft":120}}"#)
            case ("GET", "/api/printer"):
                (status, body) = (200, #"{"temperature":{"tool0":{"actual":215,"target":220},"bed":{"actual":60,"target":61}}}"#)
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
        XCTAssertEqual(status?.status, .paused)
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
            let printer = try makePrinter(.octoPrint, "http://" + host)
            do {
                try await printer.connect()
                XCTFail("Expected HTTP authorization failure")
            } catch {
                XCTAssertEqual(error as? PrinterConnectionError, expected)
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

    private func makePrinter(_ kind: HTTPPrinterKind, _ address: String) throws -> HTTPPrinterConnection {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubPrinterHTTP.self]
        return try HTTPPrinterConnection(kind: kind, baseURL: XCTUnwrap(URL(string: address)),
                                         apiKey: "invented-key", configuration: config)
    }

    private func fixture() throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".gcode")
        try Data("G90\n".utf8).write(to: file)
        return file
    }
}
