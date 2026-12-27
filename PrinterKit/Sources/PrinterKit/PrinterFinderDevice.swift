#if canImport(Network) && canImport(Security) && canImport(Darwin)
import Darwin
import Foundation
@preconcurrency import Network
@preconcurrency import Security

enum OwnNetwork {
    /// Neighbours in the Wi-Fi. en0 is the Wi-Fi of every iPhone and iPad, cellular and VPN have other names.
    static func hosts() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var item = list
        while let entry = item?.pointee {
            item = entry.ifa_next
            guard String(cString: entry.ifa_name) == "en0", let address = entry.ifa_addr, let mask = entry.ifa_netmask,
                  address.pointee.sa_family == sa_family_t(AF_INET) else { continue }
            return PrinterFinder.hosts(own: number(address), mask: number(mask))
        }
        return []
    }

    private static func number(_ address: UnsafeMutablePointer<sockaddr>) -> UInt32 {
        address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
    }
}

/// Reads the certificate a printer shows and hangs up before the connection stands. No access code is sent.
enum CertificateReader {
    static func read(host: String, port: UInt16) async throws -> PrinterFinder.Certificate {
        guard let port = NWEndpoint.Port(rawValue: port) else { throw PrinterConnectionError.unreachable }
        let answer = Answer()
        let queue = DispatchQueue(label: "PrinterKit.Certificate")
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, peer, complete in
            let trust = sec_trust_copy_ref(peer).takeRetainedValue()
            answer.give(certificate(trust).map(Result.success) ?? .failure(.invalidResponse))
            complete(false)
        }, queue)
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()))
        defer { connection.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                answer.wait(continuation)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .failed, .cancelled: answer.give(.failure(.unreachable))
                    default: break
                    }
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + 5) { answer.give(.failure(.unreachable)) }
            }
        } onCancel: { answer.give(.failure(.cancelled)) }
    }

    private static func certificate(_ trust: SecTrust) -> PrinterFinder.Certificate? {
        guard let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { return nil }
        var name: CFString?
        SecCertificateCopyCommonName(leaf, &name)
        // The normalized issuer is upper case: "BBL CA" and its successors.
        let issuer = SecCertificateCopyNormalizedIssuerSequence(leaf) as Data?
        return .init(serial: PrinterFinder.serial(commonName: name as String?),
                     fromBambu: issuer?.range(of: Data("BBL".utf8)) != nil)
    }

    /// The first answer counts, whether certificate, error, timeout or cancellation.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<PrinterFinder.Certificate, PrinterConnectionError>?
        private var waiting: CheckedContinuation<PrinterFinder.Certificate, any Error>?

        func wait(_ continuation: CheckedContinuation<PrinterFinder.Certificate, any Error>) {
            let ready = lock.withLock { () -> Result<PrinterFinder.Certificate, PrinterConnectionError>? in
                if result == nil { waiting = continuation }
                return result
            }
            if let ready { continuation.resume(with: ready.mapError { $0 as any Error }) }
        }

        func give(_ new: Result<PrinterFinder.Certificate, PrinterConnectionError>) {
            let listener = lock.withLock { () -> CheckedContinuation<PrinterFinder.Certificate, any Error>? in
                guard result == nil else { return nil }
                result = new
                defer { waiting = nil }
                return waiting
            }
            listener?.resume(with: new.mapError { $0 as any Error })
        }
    }
}
#endif
