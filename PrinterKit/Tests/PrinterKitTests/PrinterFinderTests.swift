import Foundation
import XCTest
@testable import PrinterKit
#if canImport(Glibc)
import Glibc
#endif

final class PrinterFinderTests: XCTestCase, @unchecked Sendable {
    private func number(_ text: String) -> UInt32 { text.split(separator: ".").reduce(0) { $0 << 8 | UInt32($1)! } }

    func testAsksOnlyTheOwnPrivateNetwork() {
        let home = PrinterFinder.hosts(own: number("192.168.1." + "20"), mask: number("255.255.255.0"))
        XCTAssertEqual(home.count, 253)
        XCTAssertEqual(home.first, "192.168.1." + "1")
        XCTAssertEqual(home.last, "192.168.1." + "254")
        XCTAssertFalse(home.contains("192.168.1." + "20"))
        let wide = PrinterFinder.hosts(own: number("10.4.7." + "9"), mask: number("255.0.0.0"))
        XCTAssertEqual(wide.count, 253)
        XCTAssertTrue(wide.allSatisfy { $0.hasPrefix("10.4.7.") })
        XCTAssertEqual(PrinterFinder.hosts(own: number("172.31.0." + "1"), mask: number("255.255.255.252")), ["172.31.0." + "2"])
        for (own, mask) in [("192.0.2.5", "255.255.255.0"), ("172.32.0." + "1", "255.255.255.0"), ("10.0.0." + "1", "255.255.255.255"),
                            ("10.0.0." + "1", "255.0.255.0")] {
            XCTAssertEqual(PrinterFinder.hosts(own: number(own), mask: number(mask)), [], own)
        }
    }

    func testSerialNumbersHaveOneForm() {
        XCTAssertEqual(PrinterFinder.serial(commonName: "INVENTED0000001"), "INVENTED0000001")
        for wrong in [nil, "", "INVENTED000001", "INVENTED00000012", "invented0000001", "INVENTED 000001", "router.example"] {
            XCTAssertNil(PrinterFinder.serial(commonName: wrong), wrong ?? "nil")
        }
    }

    func testNamesAreCleaned() {
        XCTAssertEqual(PrinterFinder.cleanName(" vo\u{7}ron\n"), "voron")
        XCTAssertNil(PrinterFinder.cleanName("\n "))
        XCTAssertEqual(PrinterFinder.cleanName(String(repeating: "a", count: 90))?.count, 40)
        XCTAssertEqual(String(describing: FoundPrinter(kind: nil, address: "192.0.2.1", serial: "INVENTED0000001")), "FoundPrinter")
    }

    func testMergesSortsAndLooksAgainWhenNothingAnswered() async {
        let rounds = Counter()
        let stream = PrinterFinder.search(hosts: { ["192.0.2.1", "192.0.2.2"] }, probe: { hosts, ports in
            let round = await rounds.next()
            guard round > 1 else { return .init() }
            if ports.contains(8883) { return .init(open: [("192.0.2.2", 8883), ("192.0.2.1", 80)], alive: ["192.0.2.1", "192.0.2.2"]) }
            XCTAssertEqual(hosts, ["192.0.2.1", "192.0.2.2"])
            return .init(open: [("192.0.2.1", 7125), ("192.0.2.2", 5000)], alive: [])
        }, identify: { host, port in
            switch port {
            case 8883: FoundPrinter(kind: nil, address: host, serial: "INVENTED0000001")
            case 7125: FoundPrinter(kind: .moonraker, address: "http://\(host):7125")
            default: nil
            }
        }, announced: { found in
            try? await Task.sleep(for: .milliseconds(200))
            await found(FoundPrinter(kind: .moonraker, address: "http://192.0.2.1:7125", name: "voron"))
        }, pause: .zero)
        var last: [FoundPrinter] = []
        for await printers in stream { last = printers }
        XCTAssertEqual(last, [FoundPrinter(kind: nil, address: "192.0.2.2", serial: "INVENTED0000001"),
                              FoundPrinter(kind: .moonraker, address: "http://192.0.2.1:7125", name: "voron")])
    }

    func testStopsWhenNobodyListens() async throws {
        let stopped = expectation(description: "stopped")
        let task = Task {
            for await _ in PrinterFinder.search(hosts: { ["192.0.2.1"] }, probe: { _, _ in
                try? await Task.sleep(for: .seconds(30))
                XCTAssertTrue(Task.isCancelled)
                stopped.fulfill()
                return .init(open: [("192.0.2.1", 8883)], alive: [])
            }, identify: { _, _ in XCTFail("asked after the end"); return nil }, announced: { _ in }) {}
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await fulfillment(of: [stopped], timeout: 2)
    }

    #if canImport(Glibc)
    /// Real sockets against small web servers on this machine
    func testRecognizesTheSoftwareBehindAnOpenPort() async throws {
        let moonraker = try WebServer { $0 == "/server/info" ? (200, "", #"{"result":{"klippy_state":"ready"}}"#)
            : (200, "", #"{"result":{"hostname":"voron"}}"#) }
        let locked = try WebServer { _ in (401, "", #"{"error":{"code":401,"message":"Unauthorized"}}"#) }
        let prusa = try WebServer { _ in (401, "WWW-Authenticate: Digest realm=\"Printer API\", nonce=\"1\"\r\n", "") }
        let octo = try WebServer { $0 == "/" ? (200, "", "<html><title>OctoPrint Login</title>") : (403, "", "{}") }
        let router = try WebServer { _ in (200, "", "<html><title>Router</title>") }
        defer { for server in [moonraker, locked, prusa, octo, router] { server.stop() } }

        let result = await PortProbe.open(["127.0.0.1"], [moonraker.port, router.port, 1])
        XCTAssertEqual(Set(result.open.map(\.port)), [moonraker.port, router.port])
        XCTAssertEqual(result.alive, ["127.0.0.1"])

        func ask(_ server: WebServer, moonraker: Bool = false) async -> FoundPrinter? {
            await PrinterFinder.identifyWeb("http://127.0.0.1:\(server.port)", moonraker: moonraker)
        }
        let first = await ask(moonraker, moonraker: true), second = await ask(locked, moonraker: true)
        XCTAssertEqual(first, FoundPrinter(kind: .moonraker, address: "http://127.0.0.1:\(moonraker.port)", name: "voron"))
        XCTAssertEqual(second?.kind, .moonraker)
        let third = await ask(prusa), fourth = await ask(octo)
        XCTAssertEqual(third?.kind, .prusaLink)
        XCTAssertEqual(fourth?.kind, .octoPrint)
        let fifth = await ask(router), sixth = await ask(router, moonraker: true)
        XCTAssertNil(fifth)
        XCTAssertNil(sixth)
    }

    func testAWholeNetworkOfSilentAddressesIsQuick() async {
        let start = Date()
        // 192.0.2.0/24 is reserved for examples, nobody answers there.
        let result = await PortProbe.open((1...254).map { "192.0.2.\($0)" }, [8883, 80])
        XCTAssertTrue(result.open.isEmpty)
        XCTAssertLessThan(Date().timeIntervalSince(start), 10)
    }
    #endif
}

private actor Counter {
    private var value = 0
    func next() -> Int { value += 1; return value }
}

#if canImport(Glibc)
private final class WebServer: @unchecked Sendable {
    let port: UInt16
    private let socket: Int32

    init(_ reply: @escaping @Sendable (String) -> (Int, String, String)) throws {
        socket = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(0x7F00_0001).bigEndian
        let descriptor = socket
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, size) == 0 && listen(descriptor, 8) == 0 && getsockname(descriptor, $0, &size) == 0
            }
        }
        guard ready else { throw PrinterConnectionError.unreachable }
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread {
            while true {
                let client = accept(descriptor, nil, nil)
                guard client >= 0 else { return }
                var bytes = [UInt8](repeating: 0, count: 4096)
                let count = recv(client, &bytes, bytes.count, 0)
                if count > 0 {
                    let path = String(decoding: bytes.prefix(count), as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                    let (status, header, body) = reply(path)
                    let text = "HTTP/1.1 \(status) X\r\nContent-Length: \(body.utf8.count)\r\n\(header)Connection: close\r\n\r\n\(body)"
                    _ = text.withCString { send(client, $0, strlen($0), Int32(MSG_NOSIGNAL)) }
                }
                close(client)
            }
        }
    }

    func stop() { shutdown(socket, Int32(SHUT_RDWR)); close(socket) }
}
#endif
