import Foundation

public enum PrinterCameraFrame: Equatable, Sendable {
    case jpeg(Data)
    case h264(H264Frame)
}

public typealias PrinterCameraStream = AsyncThrowingStream<PrinterCameraFrame, any Error>

/// How the picture has to be turned before it is shown, as set up on the printer's web page.
public struct PrinterCameraOrientation: Equatable, Sendable {
    public var flipHorizontal = false
    public var flipVertical = false
    /// Clockwise
    public var degrees = 0
    public init() {}
}

/// Live picture of a Bambu printer in the local network. The printer has to allow it ("LAN Only Liveview").
public struct BambuCamera: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public enum Kind: Sendable { case pictures, video }

    private let host, code: String
    private let kind: Kind
    private let trust: PrinterCertificateTrust
    private let factory: ByteTransportFactory

    public var description: String { "Bambu camera" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [Mirror.Child]()) }

    /// The P1 and A1 series send single pictures, all others a video.
    public static func kind(model: String?) -> Kind {
        let name = model ?? ""
        return name.contains(" P1") || name.contains(" A1") ? .pictures : .video
    }

    public init(host: String, accessCode: String, kind: Kind, trust: PrinterCertificateTrust,
                transportFactory: @escaping ByteTransportFactory) {
        self.host = host
        code = accessCode
        self.kind = kind
        self.trust = trust
        factory = transportFactory
    }

    #if canImport(Network) && canImport(Security) && canImport(CryptoKit)
    public init(host: String, accessCode: String, kind: Kind, trust: PrinterCertificateTrust) {
        self.init(host: host, accessCode: accessCode, kind: kind, trust: trust,
                  transportFactory: NetworkByteTransport.factory)
    }
    #endif

    public func frames() -> PrinterCameraStream {
        let transport = factory(host, kind == .pictures ? 6000 : 322, trust)
        // A dropped video frame damages the picture until the next complete one, so the queue is long.
        let (stream, continuation) = PrinterCameraStream.makeStream(
            bufferingPolicy: .bufferingNewest(kind == .pictures ? 1 : 120))
        let task = Task {
            do {
                try await withTaskCancellationHandler {
                    do { try await withTransportTimeout(transport, seconds: 10) { try await transport.open() } }
                    catch PrinterConnectionError.unreachable { throw PrinterConnectionError.cameraOff }
                    if kind == .pictures { try await pictures(transport, continuation) }
                    else { try await video(transport, continuation) }
                } onCancel: { Task { await transport.close() } }
                continuation.finish()
            } catch {
                continuation.finish(throwing: Task.isCancelled ? CancellationError() : PrinterConnectionError.network(error))
            }
            await transport.close()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private func pictures(_ transport: any ByteTransport, _ output: PrinterCameraStream.Continuation) async throws {
        try await transport.write(Self.login(code))
        let reader = CameraReader(transport)
        var received = false
        while !Task.isCancelled {
            do {
                let picture = try await withTransportTimeout(transport) {
                    let header = try await reader.read(16)
                    let size = header.prefix(4).reversed().reduce(0) { $0 << 8 | Int($1) }
                    guard (4...10_000_000).contains(size) else { throw PrinterConnectionError.invalidResponse }
                    return try await reader.read(size)
                }
                guard picture.starts(with: [0xFF, 0xD8]) else { throw PrinterConnectionError.invalidResponse }
                output.yield(.jpeg(Data(picture)))
                received = true
            } catch PrinterConnectionError.unreachable where !received {
                // Without the permission, or with a wrong code, the printer just hangs up.
                throw PrinterConnectionError.cameraOff
            }
        }
    }

    static func login(_ code: String) -> Data {
        func field(_ text: String) -> [UInt8] { Array((Array(text.utf8) + [UInt8](repeating: 0, count: 32)).prefix(32)) }
        let head: [UInt8] = [0x40, 0, 0, 0, 0, 0x30, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        return Data(head + field("bblp") + field(code))
    }

    private func video(_ transport: any ByteTransport, _ output: PrinterCameraStream.Continuation) async throws {
        let address = host.contains(":") ? "[\(host)]" : host
        let session = RTSPSession(transport, url: "rtsps://\(address):322/streaming/live/1", user: "bblp", password: code)
        var assembler = try await session.start()
        while !Task.isCancelled {
            let packet = try await withTransportTimeout(transport) { try await session.packet() }
            for frame in assembler.add(packet) { output.yield(.h264(frame)) }
        }
    }
}

/// Collects the bytes of a transport into pieces of a wanted size.
actor CameraReader {
    private let transport: any ByteTransport
    private var buffer: [UInt8] = []
    private var position = 0

    init(_ transport: any ByteTransport) { self.transport = transport }

    private func fill() async throws {
        guard let data = try await transport.read() else { throw PrinterConnectionError.unreachable }
        if position > 0 { buffer.removeFirst(position); position = 0 }
        buffer.append(contentsOf: data)
    }

    func peek() async throws -> UInt8 {
        while buffer.count == position { try await fill() }
        return buffer[position]
    }

    func read(_ count: Int) async throws -> [UInt8] {
        while buffer.count - position < count { try await fill() }
        defer { position += count }
        return Array(buffer[position..<position + count])
    }

    /// Up to and without the empty line that ends a header.
    func header() async throws -> String {
        var lines: [UInt8] = []
        while !lines.suffix(4).elementsEqual([13, 10, 13, 10]) {
            guard lines.count < 65_536 else { throw PrinterConnectionError.invalidResponse }
            lines.append(try await read(1)[0])
        }
        return String(decoding: lines.dropLast(4), as: UTF8.self)
    }
}
