#if canImport(Network) && canImport(Security) && canImport(CryptoKit)
import Foundation
@preconcurrency import Security

/// FTPS requires the control and data connections to share the same resumable TLS identity.
/// Secure Transport supplies the peer ID while Network.framework supplies the TCP byte streams.
actor FTPSByteTransport: ByteTransport {
    private let network: NetworkByteTransport
    private let trust: PrinterCertificateTrust
    private let peerID: Data
    private let dataChannel: Bool
    private let inputOutput = TLSBuffers()
    private var context: SSLContext?
    private var ready = false
    private var closed = false

    static func factory() -> ByteTransportFactory {
        let peerID = Data(UUID().uuidString.utf8)
        return { host, port, trust in
            FTPSByteTransport(host: host, port: port, trust: trust, peerID: peerID)
        }
    }

    private init(host: String, port: UInt16, trust: PrinterCertificateTrust, peerID: Data) {
        network = NetworkByteTransport(tcpHost: host, port: port)
        self.trust = trust
        self.peerID = peerID
        dataChannel = port != 990
    }

    func open() async throws {
        guard !closed, context == nil,
              let context = SSLCreateContext(nil, .clientSide, .streamType) else {
            throw PrinterConnectionError.unreachable
        }
        self.context = context
        try check(SSLSetIOFuncs(context, { TLSBuffers.receive($0, $1, $2) }, { TLSBuffers.send($0, $1, $2) }))
        let pointer = Unmanaged.passUnretained(inputOutput).toOpaque()
        try check(SSLSetConnection(context, pointer))
        try check(SSLSetProtocolVersionMin(context, .tlsProtocol12))
        try check(SSLSetSessionOption(context, .breakOnServerAuth, true))
        let configured = peerID.withUnsafeBytes { bytes in
            guard let address = bytes.baseAddress else { return errSecParam }
            return SSLSetPeerID(context, address, bytes.count)
        }
        try check(configured)
        try await network.open()

        var verified = false
        while !closed {
            let result = SSLHandshake(context)
            try await flush()
            switch result {
            case errSecSuccess:
                if !verified {
                    // With resumption no certificate is sent. The unique peer ID is shared only
                    // with the data socket opened by this specific FTP control connection.
                    guard dataChannel, await trust.fingerprint != nil else {
                        throw PrinterConnectionError.certificateUntrusted
                    }
                }
                guard !closed else { throw PrinterConnectionError.unreachable }
                ready = true
                return
            case errSSLPeerAuthCompleted:
                var peer: SecTrust?
                guard SSLCopyPeerTrust(context, &peer) == errSecSuccess, let peer,
                      let fingerprint = printerFingerprint(peer) else {
                    throw PrinterConnectionError.certificateUntrusted
                }
                try await trust.verify(fingerprint)
                verified = true
            case errSSLWouldBlock:
                try await refill()
            default:
                throw PrinterConnectionError.unreachable
            }
        }
        throw PrinterConnectionError.unreachable
    }

    func read() async throws -> Data? {
        guard let context, ready, !closed else { throw PrinterConnectionError.unreachable }
        var plaintext = Data(count: 65_536)
        while !closed {
            var count = 0
            let status = plaintext.withUnsafeMutableBytes { bytes in
                SSLRead(context, bytes.baseAddress!, bytes.count, &count)
            }
            try await flush()
            if count > 0, [errSecSuccess, errSSLWouldBlock, errSSLClosedGraceful].contains(status) {
                return Data(plaintext.prefix(count))
            }
            switch status {
            case errSSLClosedGraceful: return nil
            case errSSLWouldBlock, errSecSuccess: try await refill()
            default: throw PrinterConnectionError.unreachable
            }
        }
        throw PrinterConnectionError.unreachable
    }

    func write(_ data: Data) async throws {
        guard let context, ready, !closed else { throw PrinterConnectionError.unreachable }
        var offset = 0
        while offset < data.count {
            var count = 0
            let status = data.withUnsafeBytes { bytes in
                SSLWrite(context, bytes.baseAddress!.advanced(by: offset), bytes.count - offset, &count)
            }
            try await flush()
            offset += count
            if status == errSSLWouldBlock {
                try await refill()
            } else {
                try check(status)
                guard count > 0 else { throw PrinterConnectionError.unreachable }
            }
        }
    }

    func finishWriting() async throws {
        guard let context, ready, !closed else { throw PrinterConnectionError.unreachable }
        try check(SSLClose(context))
        try await flush()
        try await network.finishWriting()
    }

    func close() async {
        closed = true
        ready = false
        await network.close()
    }

    private func flush() async throws {
        guard !closed else { throw PrinterConnectionError.unreachable }
        if !inputOutput.output.isEmpty {
            let output = inputOutput.output
            inputOutput.output = Data()
            try await network.write(output)
        }
    }

    private func refill() async throws {
        guard !closed, let next = try await network.read() else { throw PrinterConnectionError.unreachable }
        inputOutput.input.append(next)
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw PrinterConnectionError.unreachable }
    }

    // Secure Transport calls these synchronously while the FTPS transport actor owns the TLS context.
    private final class TLSBuffers {
        var input = Data()
        var output = Data()

        static func receive(_ context: SSLConnectionRef, _ buffer: UnsafeMutableRawPointer,
                            _ length: UnsafeMutablePointer<Int>) -> OSStatus {
            let stream = Unmanaged<TLSBuffers>.fromOpaque(context).takeUnretainedValue()
            let requested = length.pointee
            let available = min(requested, stream.input.count)
            if available > 0 {
                stream.input.withUnsafeBytes { bytes in
                    buffer.copyMemory(from: bytes.baseAddress!, byteCount: available)
                }
                stream.input.removeFirst(available)
            }
            length.pointee = available
            return available == requested ? errSecSuccess : errSSLWouldBlock
        }

        static func send(_ context: SSLConnectionRef, _ buffer: UnsafeRawPointer,
                         _ length: UnsafeMutablePointer<Int>) -> OSStatus {
            let stream = Unmanaged<TLSBuffers>.fromOpaque(context).takeUnretainedValue()
            stream.output.append(Data(bytes: buffer, count: length.pointee))
            return errSecSuccess
        }
    }
}
#endif
