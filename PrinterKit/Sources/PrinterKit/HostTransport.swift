import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct HostBody: Sendable {
    let file: URL
    let size: Int64
    let header: Int64
    let progress: PrinterUploadHandler
}

enum HostFrame: Sendable {
    case command(String)
    case file(URL, Int64, PrinterUploadHandler)
}

enum HostSocket: Sendable {
    case boxes, crealityPrint, elegooPrint(String)

    func accepts(_ data: Data) throws -> Bool {
        guard let json = try? HostClient.object(data) else { return false }
        if HostClient.rejected(json) { throw PrinterConnectionError.commandRejected }
        switch self {
        case .boxes: return json["boxsInfo"] != nil
        case .crealityPrint: return true
        case .elegooPrint(let id):
            guard let reply = json["Data"] as? HostJSON, reply["Cmd"] as? Int == 128,
                  (reply["RequestID"] as? String ?? id) == id,
                  let response = reply["Data"] as? HostJSON, let ack = response["Ack"] as? Int else { return false }
            guard ack == 0 else { throw PrinterConnectionError.commandRejected }
            return true
        }
    }
}

protocol HostTransport: Sendable {
    func http(_ request: URLRequest, body: HostBody?) async throws -> (Data, Int)
    func socket(_ request: URLRequest, message: Data, reply: HostSocket) async throws -> Data
    func console(host: String, port: UInt16, frames: [HostFrame]) async throws
}

private final class HostDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    let origin: URL
    let user: String
    let password: String
    let body: HostBody?

    init(origin: URL, user: String, password: String, body: HostBody?) {
        self.origin = origin
        self.user = user
        self.password = password
        self.body = body
    }

    override var description: String { "HostDelegate" }
    override var debugDescription: String { description }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodHTTPDigest else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        guard !user.isEmpty, challenge.previousFailureCount == 0,
              space.host.lowercased() == origin.host?.lowercased(),
              space.port == (origin.port ?? (origin.scheme == "https" ? 443 : 80)),
              space.protocol?.lowercased() == origin.scheme?.lowercased() else {
            completionHandler(.rejectProtectionSpace, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(user: user, password: password, persistence: .none))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let body else { return }
        let count = max(0, totalBytesSent - body.header)
        if count < body.size { body.progress(.init(bytesSent: count, totalBytes: body.size)) }
    }
}

struct LocalHostTransport: HostTransport, RedactedPrinterClient {
    let origin: URL
    let user: String
    let password: String

    private func session(_ body: HostBody? = nil) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        let delegate = HostDelegate(origin: origin, user: user, password: password, body: body)
        return URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    }

    func http(_ request: URLRequest, body: HostBody?) async throws -> (Data, Int) {
        let client = session(body)
        defer { client.invalidateAndCancel() }
        let result: (Data, URLResponse)
        if let body {
            result = try await client.upload(for: request, fromFile: body.file)
        } else {
            result = try await client.data(for: request)
        }
        guard let http = result.1 as? HTTPURLResponse else { throw PrinterConnectionError.invalidResponse }
        return (result.0, http.statusCode)
    }

    func socket(_ request: URLRequest, message: Data, reply: HostSocket) async throws -> Data {
        let client = session()
        let ws = client.webSocketTask(with: request)
        ws.maximumMessageSize = 1_048_576
        ws.resume()
        defer { client.invalidateAndCancel() }
        return try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await ws.send(.string(String(decoding: message, as: UTF8.self)))
                // Orca's Creality protocol has no command-specific acknowledgement.
                if case .crealityPrint = reply { return Data() }
                for _ in 0..<32 {
                    let bytes: Data
                    switch try await ws.receive() {
                    case .string(let text): bytes = Data(text.utf8)
                    case .data(let data): bytes = data
                    @unknown default: throw PrinterConnectionError.invalidResponse
                    }
                    if case .boxes = reply, String(decoding: bytes, as: UTF8.self).contains("heart_beat") {
                        try await ws.send(.string("ok"))
                    }
                    if try reply.accepts(bytes) { return bytes }
                }
                throw PrinterConnectionError.invalidResponse
            }
            group.addTask {
                let timeout: Duration
                if case .elegooPrint = reply { timeout = .seconds(30) }
                else { timeout = .seconds(12) }
                try await Task.sleep(for: timeout)
                ws.cancel()
                throw PrinterConnectionError.unreachable
            }
            defer { group.cancelAll() }
            return try await withTaskCancellationHandler {
                guard let result = try await group.next() else { throw PrinterConnectionError.unreachable }
                return result
            } onCancel: { ws.cancel() }
        }
    }

    func console(host: String, port: UInt16, frames: [HostFrame]) async throws {
        #if canImport(Network) && canImport(Security) && canImport(CryptoKit)
        try await Self.exchange(NetworkByteTransport(tcpHost: host, port: port), frames: frames)
        #else
        throw PrinterConnectionError.unreachable
        #endif
    }

    static func exchange(_ stream: any ByteTransport, frames: [HostFrame]) async throws {
        do {
            try await withTransportTimeout(stream) { try await stream.open() }
            for frame in frames {
                try Task.checkCancellation()
                switch frame {
                case .command(let command):
                    try await withTransportTimeout(stream) {
                        let ending = command.hasPrefix("~") ? "\r\n" : "\n"
                        try await stream.write(Data((command + ending).utf8))
                        var buffer = Data()
                        while buffer.count < 65536, let bytes = try await stream.read(), !bytes.isEmpty {
                            buffer.append(bytes)
                            let lines = String(decoding: buffer, as: UTF8.self).lowercased()
                                .split(whereSeparator: \.isNewline)
                            for line in lines {
                                if line.hasPrefix("error") || line.contains("failed") || line.contains("denied") {
                                    throw PrinterConnectionError.commandRejected
                                }
                                if line == "ok" || line.hasPrefix("ok ") { return }
                            }
                        }
                        throw PrinterConnectionError.invalidResponse
                    }
                case .file(let url, let size, let progress):
                    let handle = try FileHandle(forReadingFrom: url)
                    defer { try? handle.close() }
                    var sent: Int64 = 0
                    while let chunk = try handle.read(upToCount: 4096), !chunk.isEmpty {
                        try Task.checkCancellation()
                        try await withTransportTimeout(stream) { try await stream.write(chunk) }
                        sent += Int64(chunk.count)
                        if sent < size { progress(.init(bytesSent: sent, totalBytes: size)) }
                    }
                    guard sent == size else { throw PrinterConnectionError.invalidFile }
                }
            }
        } catch {
            await stream.close()
            throw error
        }
        await stream.close()
    }
}
