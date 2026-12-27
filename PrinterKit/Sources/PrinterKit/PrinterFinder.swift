import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A printer that answered in the home network. The user still confirms it and enters the access code if it has one.
public struct FoundPrinter: Equatable, Identifiable, Sendable {
    /// nil is a Bambu Lab printer
    public var kind: PrinterHostKind?
    /// What the connection needs: an IP address for Bambu Lab, a web address for the others
    public var address: String
    public var name: String?
    /// Only for Bambu Lab: read from the printer's certificate, so nobody has to type it. Never log it.
    public var serial: String?
    public var id: String { (kind?.rawValue ?? "bambu") + " " + address }

    public init(kind: PrinterHostKind?, address: String, name: String? = nil, serial: String? = nil) {
        self.kind = kind
        self.address = address
        self.name = name
        self.serial = serial
    }

    /// The same machine can answer twice: found by Bonjour and by its address, or OctoPrint behind two ports.
    var machine: String {
        let url = URLComponents(string: address)
        let port = kind == .octoPrint ? "" : ":\(url?.port ?? 80)"
        return "\(kind?.rawValue ?? "bambu") \(url?.host ?? address)\(port)"
    }
}

extension FoundPrinter: CustomStringConvertible, CustomReflectable {
    public var description: String { "FoundPrinter" }
    public var customMirror: Mirror { Mirror(self, children: [Mirror.Child]()) }
}

/// Finds printers without Apple's multicast entitlement, which free developer accounts cannot get: Bonjour for those that announce
/// themselves, and a direct question to each address of the own network for the rest. Nothing is sent but harmless reads.
public enum PrinterFinder {
    enum Port {
        static let bambu: UInt16 = 8883, moonraker: UInt16 = 7125, web: UInt16 = 80, octoPrint: UInt16 = 5000
    }

    /// Everything found so far, again after each new printer. Ends by itself after a few seconds.
    public static func search() -> AsyncStream<[FoundPrinter]> {
        search(hosts: ownNetwork, probe: PortProbe.open, identify: identify, announced: announced)
    }

    /// Serial number of the Bambu Lab printer at this address
    public static func bambuSerial(at address: String) async throws -> String {
        let host = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let serial = try await certificate(at: host).serial else { throw PrinterConnectionError.invalidResponse }
        return serial
    }

    typealias Identify = @Sendable (String, UInt16) async -> FoundPrinter?

    static func search(hosts: @escaping @Sendable () -> [String],
                       probe: @escaping @Sendable ([String], [UInt16]) async -> PortProbe.Result,
                       identify: @escaping Identify,
                       announced: @escaping @Sendable (@escaping @Sendable (FoundPrinter) async -> Void) async -> Void,
                       pause: Duration = .seconds(3)) -> AsyncStream<[FoundPrinter]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let work = Task {
                let list = FoundList { continuation.yield($0) }
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await announced { await list.add($0) } }
                    group.addTask {
                        // iOS asks for the local network during the first round and blocks it until the user agrees.
                        for round in 0..<2 {
                            if round > 0 {
                                guard await list.isEmpty else { return }
                                try? await Task.sleep(for: pause)
                            }
                            guard !Task.isCancelled else { return }
                            await scan(hosts(), probe: probe, identify: identify) { await list.add($0) }
                        }
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    private static func scan(_ hosts: [String], probe: @Sendable ([String], [UInt16]) async -> PortProbe.Result,
                             identify: @escaping Identify, found: @escaping @Sendable (FoundPrinter) async -> Void) async {
        guard !hosts.isEmpty else { return }
        let first = await probe(hosts, [Port.bambu, Port.web])
        guard !Task.isCancelled, !first.alive.isEmpty else { return }
        // A device that refused one port exists, so only those are asked for the other two.
        let second = await probe(hosts.filter(first.alive.contains), [Port.moonraker, Port.octoPrint])
        let open = first.open + second.open
        await withTaskGroup(of: Void.self) { group in
            for (index, item) in open.enumerated() {
                if index >= 16 { await group.next() }
                guard !Task.isCancelled else { break }
                group.addTask { if let printer = await identify(item.host, item.port) { await found(printer) } }
            }
        }
    }

    // MARK: Addresses

    /// Other addresses of the network, at most the 254 next to the own one, and only in private ranges
    static func hosts(own: UInt32, mask: UInt32) -> [String] {
        let isPrivate = own >> 24 == 10 || own >> 20 == 0xAC1 || own >> 16 == 0xC0A8
        guard isPrivate, ~mask & (~mask &+ 1) == 0 else { return [] }
        let small = mask | 0xFFFF_FF00
        let network = own & small, last = network | ~small
        guard last > network + 1 else { return [] }
        return (network + 1..<last).filter { $0 != own }.map { "\($0 >> 24).\($0 >> 16 & 255).\($0 >> 8 & 255).\($0 & 255)" }
    }

    // MARK: Who is it?

    @Sendable static func identify(_ host: String, _ port: UInt16) async -> FoundPrinter? {
        if port == Port.bambu {
            guard let certificate = try? await certificate(at: host), certificate.fromBambu else { return nil }
            return FoundPrinter(kind: nil, address: host, serial: certificate.serial)
        }
        let base = "http://\(host)" + (port == Port.web ? "" : ":\(port)")
        return await identifyWeb(base, moonraker: port == Port.moonraker)
    }

    /// An open port is not enough, the software has to name itself.
    static func identifyWeb(_ base: String, moonraker: Bool) async -> FoundPrinter? {
        if moonraker {
            guard let info = await read(base + "/server/info") else { return nil }
            let json = object(info.data)
            guard (json?["result"] as? [String: Any])?["klippy_state"] is String
                    || (info.status == 401 && json?["error"] is [String: Any]) else { return nil }
            let details = await read(base + "/printer/info").flatMap { object($0.data)?["result"] as? [String: Any] }
            return FoundPrinter(kind: .moonraker, address: base, name: cleanName(details?["hostname"] as? String))
        }
        guard let version = await read(base + "/api/version") else { return nil }
        let text = object(version.data)?["text"] as? String ?? ""
        if version.challenge.contains("Printer API") || text.hasPrefix("PrusaLink") {
            return FoundPrinter(kind: .prusaLink, address: base)
        }
        if text.hasPrefix("OctoPrint") { return FoundPrinter(kind: .octoPrint, address: base) }
        // Without a key OctoPrint refuses the version but shows its login page.
        guard version.status == 401 || version.status == 403, let page = await read(base + "/"), page.status == 200,
              String(decoding: page.data.prefix(262_144), as: UTF8.self).contains("<title>OctoPrint") else { return nil }
        return FoundPrinter(kind: .octoPrint, address: base)
    }

    /// Names come from strangers in the network and end up on the screen.
    static func cleanName(_ name: String?) -> String? {
        guard let name else { return nil }
        let clean = String(String.UnicodeScalarView(name.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
            .trimmingCharacters(in: .whitespaces).prefix(40)
        return clean.isEmpty ? nil : String(clean)
    }

    /// 15 capital letters and digits, the form of every Bambu Lab serial number
    static func serial(commonName: String?) -> String? {
        guard let commonName, commonName.utf8.count == 15,
              commonName.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) }) else { return nil }
        return commonName
    }

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func read(_ address: String) async -> (data: Data, status: Int, challenge: String)? {
        guard let url = URL(string: address) else { return nil }
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config, delegate: SameHostOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        guard let (data, response) = try? await session.data(from: url), let http = response as? HTTPURLResponse else { return nil }
        return (data, http.statusCode, http.value(forHTTPHeaderField: "WWW-Authenticate") ?? "")
    }

    // MARK: Only on the device

    struct Certificate: Sendable {
        var serial: String?
        var fromBambu: Bool
    }

    #if canImport(Network) && canImport(Security) && canImport(Darwin)
    private static func certificate(at host: String) async throws -> Certificate { try await CertificateReader.read(host: host, port: Port.bambu) }

    @Sendable private static func ownNetwork() -> [String] { OwnNetwork.hosts() }

    @Sendable private static func announced(_ found: @escaping @Sendable (FoundPrinter) async -> Void) async {
        await withTaskGroup(of: Void.self) { group in
            for (type, kind) in [("_moonraker._tcp", PrinterHostKind.moonraker), ("_octoprint._tcp", .octoPrint), ("_prusalink._tcp", .prusaLink)] {
                group.addTask {
                    guard let services = try? await firstServices(type) else { return }
                    for service in services.prefix(16) {
                        guard let url = try? await PrinterDiscovery.resolveAddress(service) else { continue }
                        await found(FoundPrinter(kind: kind, address: url.absoluteString, name: cleanName(service.name)))
                    }
                }
            }
        }
    }

    /// What answered within five seconds
    private static func firstServices(_ type: String) async throws -> [BonjourPrinter] {
        let box = Latest()
        let listening = Task { for try await services in PrinterDiscovery.bonjour(type: type) { await box.set(services) } }
        try? await Task.sleep(for: .seconds(5))
        listening.cancel()
        return await box.services
    }

    private actor Latest {
        var services: [BonjourPrinter] = []
        func set(_ new: [BonjourPrinter]) { services = new }
    }
    #else
    private static func certificate(at host: String) async throws -> Certificate { throw PrinterConnectionError.unreachable }
    @Sendable private static func ownNetwork() -> [String] { [] }
    @Sendable private static func announced(_ found: @escaping @Sendable (FoundPrinter) async -> Void) async {}
    #endif
}

private actor FoundList {
    private var printers: [FoundPrinter] = []
    private let changed: @Sendable ([FoundPrinter]) -> Void
    var isEmpty: Bool { printers.isEmpty }

    init(_ changed: @escaping @Sendable ([FoundPrinter]) -> Void) { self.changed = changed }

    func add(_ printer: FoundPrinter) {
        if let index = printers.firstIndex(where: { $0.machine == printer.machine }) {
            guard printers[index].name == nil, let name = printer.name else { return }
            printers[index].name = name
        } else {
            printers.append(printer)
        }
        printers.sort { ($0.kind?.rawValue ?? "", $0.address) < ($1.kind?.rawValue ?? "", $1.address) }
        changed(printers)
    }
}

/// OctoPrint sends visitors to its login page. Other machines are none of our business.
private final class SameHostOnly: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let old = response.url, new = request.url
        completionHandler(old?.host == new?.host && old?.port == new?.port && old?.scheme == new?.scheme ? request : nil)
    }
}
