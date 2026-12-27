import Foundation

public struct BambuAdvertisement: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let host: String
    public let name: String?
    public let serial: String?

    public var description: String { "Bambu SSDP advertisement" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [Mirror.Child]()) }

    static func parse(_ data: Data, from host: String) -> Self? {
        guard data.count <= 8_192, let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let first = lines.first?.uppercased(),
              first.hasPrefix("NOTIFY ") || first.hasPrefix("HTTP/1.1 200") else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if line.isEmpty { break }
            let pair = line.split(separator: ":", maxSplits: 1)
            if pair.count == 2 { headers[pair[0].lowercased()] = pair[1].trimmingCharacters(in: .whitespaces) }
        }
        let service = "urn:bambulab-com:device:3dprinter:1"
        guard headers["nt"]?.lowercased() == service || headers["st"]?.lowercased() == service else { return nil }
        guard headers["nts"]?.lowercased() != "ssdp:byebye" else { return nil }
        let serial = headers["usn"]?.components(separatedBy: "::").first.flatMap { value -> String? in
            let candidate = value.lowercased().hasPrefix("uuid:") ? String(value.dropFirst(5)) : value
            guard (1...64).contains(candidate.utf8.count), candidate.utf8.allSatisfy({
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
            }) else { return nil }
            return candidate
        }
        return Self(host: host, name: headers["devname.bambu.com"], serial: serial)
    }
}

#if canImport(Network) && canImport(Darwin)
@preconcurrency import Network
import Darwin

public struct BonjourPrinter: Hashable, Sendable {
    public let name: String
    public let type: String
    public let domain: String
}

public enum PrinterDiscovery {
    /// Each emission is the current set of results for the selected service type.
    public static func bonjour(_ kind: HTTPPrinterKind) -> AsyncThrowingStream<[BonjourPrinter], any Error> {
        bonjour(type: kind == .moonraker ? "_moonraker._tcp" : "_octoprint._tcp")
    }

    static func bonjour(type: String) -> AsyncThrowingStream<[BonjourPrinter], any Error> {
        let browser = NWBrowser(for: .bonjour(type: type, domain: nil), using: .tcp)
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            browser.browseResultsChangedHandler = { results, _ in
                let printers = results.compactMap { result -> BonjourPrinter? in
                    guard case .service(let name, let type, let domain, _) = result.endpoint else { return nil }
                    return BonjourPrinter(name: name, type: type, domain: domain)
                }
                continuation.yield(Set(printers).sorted {
                    ($0.name, $0.type, $0.domain) < ($1.name, $1.type, $1.domain)
                })
            }
            browser.stateUpdateHandler = { state in
                switch state {
                case .failed, .waiting: continuation.finish(throwing: PrinterConnectionError.unreachable)
                case .cancelled: continuation.finish()
                default: break
                }
            }
            continuation.onTermination = { _ in browser.cancel() }
            browser.start(queue: DispatchQueue(label: "PrinterKit.Bonjour"))
        }
    }

    /// Resolve the advertised hostname and port before starting URLSession requests.
    @MainActor public static func resolve(_ printer: BonjourPrinter, secure: Bool = false) async throws -> URL {
        try await BonjourResolver(printer).resolve(secure: secure)
    }

    /// The same with the IPv4 address instead of the host name, so it can be compared with printers found by address.
    @MainActor static func resolveAddress(_ printer: BonjourPrinter) async throws -> URL {
        try await BonjourResolver(printer, byAddress: true).resolve(secure: false)
    }

    /// Passive LAN discovery. Off by default so an app without the multicast entitlement can use manual IP entry.
    public static func bambuSSDP(enabled: Bool = false) -> AsyncThrowingStream<BambuAdvertisement, any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(32)) { continuation in
            guard enabled else { continuation.finish(); return }
            let queue = DispatchQueue(label: "PrinterKit.SSDP")
            let sockets = [ssdpSocket(port: 2021, multicast: false), ssdpSocket(port: 1990, multicast: true)]
                .compactMap { $0 }
            guard !sockets.isEmpty else { continuation.finish(throwing: PrinterConnectionError.unreachable); return }
            let sources = sockets.map { descriptor in
                let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
                source.setEventHandler {
                    for _ in 0..<32 {
                        guard let message = receiveSSDP(descriptor) else { break }
                        if let printer = BambuAdvertisement.parse(message.data, from: message.host) {
                            continuation.yield(printer)
                        }
                    }
                }
                source.setCancelHandler { Darwin.close(descriptor) }
                source.resume()
                return source
            }
            let active = DiscoverySources(sockets: sources)
            continuation.onTermination = { _ in active.cancel() }
        }
    }

    // Dispatch sources can be cancelled from the stream's termination callback on any queue.
    private struct DiscoverySources: @unchecked Sendable {
        let sockets: [any DispatchSourceRead]
        func cancel() { for socket in sockets { socket.cancel() } }
    }

    private static func ssdpSocket(port: UInt16, multicast: Bool) -> Int32? {
        let descriptor = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { return nil }
        var reuse: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEPORT, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: INADDR_ANY)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0, fcntl(descriptor, F_SETFL, O_NONBLOCK) >= 0 else {
            Darwin.close(descriptor)
            return nil
        }
        if multicast {
            var membership = ip_mreq(imr_multiaddr: in_addr(s_addr: inet_addr("239.255.255.250")),
                                     imr_interface: in_addr(s_addr: INADDR_ANY))
            guard setsockopt(descriptor, IPPROTO_IP, IP_ADD_MEMBERSHIP, &membership,
                             socklen_t(MemoryLayout<ip_mreq>.size)) == 0 else {
                Darwin.close(descriptor)
                return nil
            }
        }
        return descriptor
    }

    private static func receiveSSDP(_ descriptor: Int32) -> (data: Data, host: String)? {
        var address = sockaddr_in()
        var addressLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        var bytes = [UInt8](repeating: 0, count: 8_193)
        let length = bytes.withUnsafeMutableBytes { buffer in
            withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.recvfrom(descriptor, buffer.baseAddress, buffer.count, 0, $0, &addressLength)
                }
            }
        }
        guard length > 0 else { return nil }
        var ip = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        let host = ip.withUnsafeMutableBufferPointer { buffer -> String? in
            withUnsafePointer(to: &address.sin_addr) { source in
                guard let text = inet_ntop(AF_INET, source, buffer.baseAddress, socklen_t(buffer.count)) else { return nil }
                return String(cString: text)
            }
        }
        guard let host else { return nil }
        return (Data(bytes.prefix(length)), host)
    }
}

@MainActor private final class BonjourResolver: NSObject, @preconcurrency NetServiceDelegate {
    private let service: NetService
    private var pending: CheckedContinuation<URL, any Error>?
    private var secure = false
    private let byAddress: Bool

    init(_ printer: BonjourPrinter, byAddress: Bool = false) {
        self.byAddress = byAddress
        let type = printer.type.hasSuffix(".") ? printer.type : printer.type + "."
        service = NetService(domain: printer.domain, type: type, name: printer.name)
    }

    func resolve(secure: Bool) async throws -> URL {
        self.secure = secure
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: PrinterConnectionError.cancelled)
                    return
                }
                pending = continuation
                service.delegate = self
                service.resolve(withTimeout: 5)
            }
        } onCancel: { Task { @MainActor in self.finish(.failure(.cancelled)) } }
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let host = sender.hostName, (1...65_535).contains(sender.port) else {
            finish(.failure(.unreachable))
            return
        }
        var parts = URLComponents()
        parts.scheme = secure ? "https" : "http"
        parts.host = (byAddress ? Self.ipv4(sender.addresses ?? []) : nil) ?? (host.hasSuffix(".") ? String(host.dropLast()) : host)
        parts.port = sender.port
        guard let url = parts.url else { finish(.failure(.unreachable)); return }
        finish(.success(url))
    }

    private static func ipv4(_ addresses: [Data]) -> String? {
        for data in addresses where data.count >= MemoryLayout<sockaddr_in>.size {
            let address = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
            guard address.sin_family == sa_family_t(AF_INET) else { continue }
            let number = UInt32(bigEndian: address.sin_addr.s_addr)
            return "\(number >> 24).\(number >> 16 & 255).\(number >> 8 & 255).\(number & 255)"
        }
        return nil
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        finish(.failure(.unreachable))
    }

    private func finish(_ result: Result<URL, PrinterConnectionError>) {
        guard let pending else { return }
        self.pending = nil
        service.stop()
        pending.resume(with: result)
    }
}
#endif
