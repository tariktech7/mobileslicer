#if canImport(Network) && canImport(Security) && canImport(CryptoKit)
import Foundation
@preconcurrency import Network
@preconcurrency import Security
import CryptoKit

public actor NetworkByteTransport: ByteTransport {
    public static let factory: ByteTransportFactory = { host, port, trust in
        NetworkByteTransport(host: host, port: port, trust: trust)
    }

    private let host: String
    private let port: UInt16
    private let trust: PrinterCertificateTrust?
    private let queue = DispatchQueue(label: "PrinterKit.TLS")
    private var connection: NWConnection?
    private var opening: CheckedContinuation<Void, any Error>?
    private var verification: Task<Void, Never>?
    private var certificateError: PrinterConnectionError?
    private var closed = false
    private var readEnded = false

    public init(host: String, port: UInt16, trust: PrinterCertificateTrust) {
        self.host = host
        self.port = port
        self.trust = trust
    }

    init(tcpHost host: String, port: UInt16) {
        self.host = host
        self.port = port
        trust = nil
    }

    public func open() async throws {
        guard !closed, connection == nil, let port = NWEndpoint.Port(rawValue: port) else {
            throw PrinterConnectionError.unreachable
        }
        let parameters: NWParameters
        if let trust {
            let tls = NWProtocolTLS.Options()
            sec_protocol_options_set_tls_resumption_enabled(tls.securityProtocolOptions, false)
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { [weak self] _, peer, complete in
                guard let owner = self else { complete(false); return }
                let peerTrust = sec_trust_copy_ref(peer).takeRetainedValue()
                let reply = VerificationReply(complete: complete)
                let fingerprint = printerFingerprint(peerTrust)
                Task { await owner.verify(fingerprint, trust: trust, reply: reply) }
            }, queue)
            parameters = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        } else {
            // FTPS adds a TLS layer with explicit session identity on top of this byte stream.
            parameters = .tcp
        }
        let connection = NWConnection(host: NWEndpoint.Host(host), port: port, using: parameters)
        self.connection = connection
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            opening = continuation
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: Task { await self?.finishOpen(nil) }
                case .failed, .cancelled: Task { await self?.finishOpen(.unreachable) }
                // Nobody listens on this port. Waiting for a better network does not change that.
                case .waiting(.posix(.ECONNREFUSED)): Task { await self?.finishOpen(.unreachable) }
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    public func read() async throws -> Data? {
        guard let connection, !closed else { throw PrinterConnectionError.unreachable }
        if readEnded { return nil }
        let result: (Data?, Bool) = try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, complete, error in
                if error != nil { continuation.resume(throwing: PrinterConnectionError.unreachable) }
                else { continuation.resume(returning: (data, complete)) }
            }
        }
        readEnded = result.1
        return result.0
    }

    public func write(_ data: Data) async throws {
        try await send(data, final: false)
    }

    public func finishWriting() async throws {
        try await send(nil, final: true)
    }

    public func close() async {
        closed = true
        verification?.cancel()
        finishOpen(.unreachable)
        connection?.cancel()
        connection = nil
        await verification?.value
    }

    private func send(_ data: Data?, final: Bool) async throws {
        guard let connection, !closed else { throw PrinterConnectionError.unreachable }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, contentContext: final ? .finalMessage : .defaultMessage, isComplete: true,
                            completion: .contentProcessed { error in
                if error != nil { continuation.resume(throwing: PrinterConnectionError.unreachable) }
                else { continuation.resume() }
            })
        }
    }

    private func verify(_ fingerprint: PrinterFingerprint?, trust: PrinterCertificateTrust, reply: VerificationReply) {
        guard !closed, opening != nil, verification == nil else { reply.complete(false); return }
        verification = Task {
            defer { verification = nil }
            do {
                guard let fingerprint else { throw PrinterConnectionError.certificateUntrusted }
                try await trust.verify(fingerprint)
                reply.complete(!closed && !Task.isCancelled)
            } catch {
                certificateError = error as? PrinterConnectionError ?? .certificateUntrusted
                reply.complete(false)
            }
        }
    }

    private func finishOpen(_ error: PrinterConnectionError?) {
        guard let opening else { return }
        self.opening = nil
        if let error { opening.resume(throwing: certificateError ?? error) }
        else { opening.resume() }
    }

    // Security supplies a completion block that must be called once after the async approval.
    private struct VerificationReply: @unchecked Sendable {
        let complete: (Bool) -> Void
    }
}

func printerFingerprint(_ trust: SecTrust) -> PrinterFingerprint? {
    guard let certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first else { return nil }
    return PrinterFingerprint(sha256: Data(SHA256.hash(data: SecCertificateCopyData(certificate) as Data)))
}
#endif
