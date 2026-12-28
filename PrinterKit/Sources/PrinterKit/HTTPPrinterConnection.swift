import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum HTTPPrinterKind: Equatable, Sendable {
    case moonraker, octoPrint
}

extension HTTPPrinterKind {
    /// People type what they see in the browser. Moonraker answers on its own port.
    public func address(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let typed = text.contains("://")
        guard !text.isEmpty, var parts = URLComponents(string: typed ? text : "http://" + text),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""), parts.host?.isEmpty == false,
              parts.user == nil, parts.password == nil else { return nil }
        if self == .moonraker, !typed, parts.port == nil { parts.port = 7125 }
        if parts.path == "/" { parts.path = "" }
        parts.query = nil
        parts.fragment = nil
        return parts.url
    }
}

private final class PrinterHTTPDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    private let headerBytes: Int64
    private let fileBytes: Int64
    private let progress: PrinterUploadHandler?

    init(headerBytes: Int64 = 0, fileBytes: Int64 = 0, progress: PrinterUploadHandler? = nil) {
        self.headerBytes = headerBytes
        self.fileBytes = fileBytes
        self.progress = progress
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        let sent = max(0, totalBytesSent)
        let uploaded = min(fileBytes, max(0, sent - headerBytes))
        if uploaded < fileBytes { progress?(.init(bytesSent: uploaded, totalBytes: fileBytes)) }
    }
}

private final class HTTPUploadCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionUploadTask?
    private var cancelled = false

    func start(_ task: URLSessionUploadTask) {
        lock.withLock {
            self.task = task
            if cancelled { task.cancel() } else { task.resume() }
        }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            task?.cancel()
        }
    }

    func clear() { lock.withLock { task = nil } }
}

/// Invalidates the session once no request can use it. Requests on an invalidated session crash.
private final class PrinterHTTPSession: Sendable {
    let session: URLSession
    init(_ session: URLSession) { self.session = session }
    deinit { session.invalidateAndCancel() }
}

private struct HTTPPrinterStatus: Sendable {
    let snapshot: PrinterSnapshot
    let objects: MoonrakerObjects?
}

private struct PrinterHTTPClient: Sendable, RedactedPrinterClient {
    let kind: HTTPPrinterKind
    let baseURL: URL
    let apiKey: String?
    let owner: PrinterHTTPSession
    let scriptOwner: PrinterHTTPSession?
    var session: URLSession { owner.session }

    func status(objects: MoonrakerObjects? = nil) async throws -> HTTPPrinterStatus {
        var snapshot = PrinterSnapshot()
        snapshot.link = .connected
        var discovered: MoonrakerObjects?
        switch kind {
        case .moonraker:
            var available: MoonrakerObjects
            if let objects {
                available = objects
            } else {
                let list = try Self.object(await send(request("printer/objects/list")))
                guard let names = (list["result"] as? [String: Any])?["objects"] as? [String] else {
                    throw PrinterConnectionError.invalidResponse
                }
                available = try MoonrakerObjects(names)
            }
            let data = try await send(request("printer/objects/query", query: available.query))
            if !available.hasSnapmaker, available.nextFilamentRead <= Date() {
                available.nextFilamentRead = Date().addingTimeInterval(30)
                if available.hasQidi {
                    if let file = try? await send(request("server/files/config/officiall_filas_list.cfg")) {
                        available.dictionary = HostFilaments.QidiDictionary(String(decoding: file, as: UTF8.self))
                    }
                } else {
                    let namespace = [URLQueryItem(name: "namespace", value: "lane_data")]
                    let lanes = try? await send(request("server/database/item", query: namespace))
                    available.lanes = lanes.flatMap { try? Self.object($0) }.map(HostFilaments.lanes) ?? []
                }
            }
            let json = try Self.object(data)
            guard let status = (json["result"] as? [String: Any])?["status"] as? [String: Any], !status.isEmpty else {
                throw PrinterConnectionError.invalidResponse
            }
            let printStats = status["print_stats"] as? [String: Any]
            snapshot.status = Self.status(printStats?["state"] as? String)
            let progress = (status["virtual_sdcard"] as? [String: Any])?["progress"] as? Double
            if let progress, (0...1).contains(progress) {
                snapshot.progressPercent = 100 * progress
                if progress > 0, let duration = printStats?["print_duration"] as? Double, duration >= 0 {
                    snapshot.remainingSeconds = Int(exactly: (duration * (1 / progress - 1)).rounded())
                }
            }
            snapshot.nozzle = Self.temperature(status["extruder"], current: "temperature")
            snapshot.bed = Self.temperature(status["heater_bed"], current: "temperature")
            available.read(status, into: &snapshot)
            discovered = available
        case .octoPrint:
            let job = try Self.object(await send(request("api/job")))
            let telemetry = job["progress"] as? [String: Any]
            guard let state = job["state"] as? String else { throw PrinterConnectionError.invalidResponse }
            snapshot.status = Self.status(state)
            snapshot.progressPercent = telemetry?["completion"] as? Double
            snapshot.remainingSeconds = telemetry?["printTimeLeft"] as? Int

            do {
                let printer = try Self.object(await send(request("api/printer")))
                let temperatures = printer["temperature"] as? [String: Any] ?? [:]
                let toolEntries = temperatures.keys.compactMap { key -> (Int, [String: Any])? in
                    guard key.hasPrefix("tool"), key.count > 4 else { return nil }
                    let suffix = key.dropFirst(4)
                    guard suffix.utf8.allSatisfy({ (48...57).contains($0) }),
                          let id = Int(suffix), id >= 0, id < 64,
                          let dict = temperatures[key] as? [String: Any] else { return nil }
                    return (id, dict)
                }.sorted { $0.0 < $1.0 }
                // OctoPrint does not say which tool is selected.
                let tools = toolEntries.map { id, dict in
                    let temp = Self.temperature(dict, current: "actual")
                    return PrinterTool(id: id, name: nil, temperature: temp, diameter: nil, active: toolEntries.count == 1)
                }
                snapshot.tools = tools
                snapshot.nozzle = tools.first?.temperature ?? Self.temperature(temperatures["tool0"], current: "actual")
                snapshot.bed = Self.temperature(temperatures["bed"], current: "actual")
                snapshot.chamber = Self.temperature(temperatures["chamber"], current: "actual")
                let state = printer["state"] as? [String: Any]
                let flags = state?["flags"] as? [String: Any]
                if flags?["operational"] as? Bool != false {
                    snapshot.controls = [.job, .speed]
                    if !tools.isEmpty { snapshot.controls.insert(.nozzle) }
                    if temperatures["bed"] is [String: Any] { snapshot.controls.insert(.bed) }
                }
            } catch PrinterConnectionError.httpStatus(409) {
                // OctoPrint is reachable while the printer attached to it is offline.
            }
        }
        return HTTPPrinterStatus(snapshot: snapshot, objects: discovered)
    }

    func set(_ setting: PrinterSetting, objects: MoonrakerObjects?) async throws {
        do {
            switch kind {
            case .moonraker:
                guard let objects, let scriptOwner else { throw PrinterConnectionError.commandRejected }
                let script = try objects.script(setting)
                let post = try request("printer/gcode/script", method: "POST", body: ["script": script])
                let response = try Self.object(await send(post, via: scriptOwner))
                guard response["result"] as? String == "ok" else { throw PrinterConnectionError.commandRejected }
            case .octoPrint:
                let post: URLRequest
                switch setting {
                case .nozzle(let value, let id):
                    guard id >= 0, id < 64 else { throw PrinterConnectionError.commandRejected }
                    let toolKey = "tool\(id)"
                    post = try request("api/printer/tool", method: "POST",
                                       body: ["command": "target", "targets": [toolKey: value]])
                case .bed(let value):
                    post = try request("api/printer/bed", method: "POST", body: ["command": "target", "target": value])
                case .speed(let value):
                    post = try request("api/printer/printhead", method: "POST", body: ["command": "feedrate", "factor": value])
                case .chamber, .fan, .light:
                    throw PrinterConnectionError.commandRejected
                }
                _ = try await send(post)
            }
        } catch PrinterConnectionError.httpStatus(let code) where [400, 409, 422].contains(code) {
            throw PrinterConnectionError.commandRejected
        }
    }

    func cameraAvailable() async -> Bool {
        switch kind {
        case .moonraker:
            guard let data = try? await send(request("server/webcams/list")),
                  let json = try? Self.object(data),
                  let webcams = (json["result"] as? [String: Any])?["webcams"] as? [[String: Any]] else { return false }
            return webcams.contains { $0["enabled"] as? Bool == true }
        case .octoPrint:
            guard let data = try? await send(request("api/settings")),
                  let json = try? Self.object(data),
                  let webcam = json["webcam"] as? [String: Any] else { return false }
            if let cameras = webcam["webcams"] as? [[String: Any]], !cameras.isEmpty { return true }
            return !(webcam["streamUrl"] as? String ?? "").isEmpty || !(webcam["stream"] as? String ?? "").isEmpty
        }
    }

    func camera() async throws -> HTTPPrinterCamera {
        switch kind {
        case .moonraker:
            let json = try Self.object(await send(request("server/webcams/list")))
            let list = (json["result"] as? [String: Any])?["webcams"] as? [[String: Any]] ?? []
            for item in list where item["enabled"] as? Bool != false {
                guard let url = picture(snapshot: item["snapshot_url"], stream: item["stream_url"], preferStream: false) else { continue }
                var orientation = PrinterCameraOrientation()
                orientation.flipHorizontal = item["flip_horizontal"] as? Bool ?? false
                orientation.flipVertical = item["flip_vertical"] as? Bool ?? false
                orientation.degrees = item["rotation"] as? Int ?? 0
                return HTTPPrinterCamera(url: url, orientation: orientation, owner: owner)
            }
        case .octoPrint:
            let json = try Self.object(await send(request("api/settings")))
            guard let webcam = json["webcam"] as? [String: Any] else { break }
            let compatible = (webcam["webcams"] as? [[String: Any]])?.lazy.compactMap { $0["compat"] as? [String: Any] }.first
            // The snapshot address is meant for OctoPrint itself and often not reachable from outside.
            if let url = picture(snapshot: webcam["snapshotUrl"] ?? compatible?["snapshot"],
                                 stream: webcam["streamUrl"] ?? compatible?["stream"], preferStream: true) {
                var orientation = PrinterCameraOrientation()
                orientation.flipHorizontal = webcam["flipH"] as? Bool ?? false
                orientation.flipVertical = webcam["flipV"] as? Bool ?? false
                orientation.degrees = webcam["rotate90"] as? Bool == true ? 270 : 0
                return HTTPPrinterCamera(url: url, orientation: orientation, owner: owner)
            }
        }
        throw PrinterConnectionError.cameraMissing
    }

    /// Address of a single picture. mjpg-streamer and ustreamer offer it next to the stream.
    private func picture(snapshot: Any?, stream: Any?, preferStream: Bool) -> URL? {
        let stream = stream as? String ?? ""
        let derived = stream.contains("action=stream") ? stream.replacingOccurrences(of: "action=stream", with: "action=snapshot")
            : stream.hasSuffix("/stream") ? String(stream.dropLast(6)) + "snapshot" : ""
        let given = snapshot as? String ?? ""
        let text = preferStream && !derived.isEmpty || given.isEmpty ? derived : given
        guard !text.isEmpty, var origin = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { return nil }
        // Moonraker's own port has no pictures. They come from the web page of the printer.
        if kind == .moonraker, [7125, 7130].contains(origin.port) { origin.port = nil }
        origin.path = "/"
        guard let base = origin.url, let url = URL(string: text, relativeTo: base)?.absoluteURL,
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? "") else { return nil }
        if ["localhost", "127.0.0.1", "::1", "[::1]"].contains(parts.host ?? "") { parts.host = origin.host }
        return parts.url
    }

    private func checkStartStatus() async throws {
        let state: String?
        do {
            switch kind {
            case .moonraker:
                let query = [URLQueryItem(name: "print_stats", value: "state")]
                let data = try Self.object(await send(request("printer/objects/query", query: query)))
                let status = (data["result"] as? [String: Any])?["status"] as? [String: Any]
                state = (status?["print_stats"] as? [String: Any])?["state"] as? String
            case .octoPrint:
                let job = try Self.object(await send(request("api/job")))
                state = job["state"] as? String
            }
        } catch { throw PrinterConnectionError.startStatusUnavailable }
        try PrinterSnapshot.requireReadyToStart(Self.status(state), afterFailure: kind == .moonraker)
    }

    func command(_ action: String, path: String? = nil) async throws {
        if action == "start" { try await checkStartStatus() }
        switch kind {
        case .moonraker:
            let query = path.map { [URLQueryItem(name: "filename", value: $0)] } ?? []
            let response = try Self.object(await send(request("printer/print/" + action, method: "POST", query: query)))
            guard response["result"] as? String == "ok" else { throw PrinterConnectionError.invalidResponse }
        case .octoPrint:
            if let path {
                _ = try await send(request("api/files/local/" + path, method: "POST",
                                           body: ["command": "select", "print": true]))
            } else if action == "cancel" {
                _ = try await send(request("api/job", method: "POST", body: ["command": "cancel"]))
            } else {
                _ = try await send(request("api/job", method: "POST", body: ["command": "pause", "action": action]))
            }
        }
    }

    func upload(_ file: URL, name: String, progress: @escaping PrinterUploadHandler) async throws -> String {
        let boundary = "PrinterKit-" + UUID().uuidString
        let fields = kind == .moonraker ? [("root", "gcodes"), ("print", "false")] : [("select", "false"), ("print", "false")]
        let form = try MultipartFile(source: file, name: name, boundary: boundary, fields: fields)
        defer { try? FileManager.default.removeItem(at: form.url) }
        let route = kind == .moonraker ? "server/files/upload" : "api/files/local"
        var request = try request(route, method: "POST")
        request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")

        let uploadRequest = request
        let delegate = PrinterHTTPDelegate(headerBytes: form.headerBytes, fileBytes: form.fileBytes, progress: progress)
        let uploadSession = URLSession(configuration: session.configuration, delegate: delegate, delegateQueue: nil)
        defer { uploadSession.finishTasksAndInvalidate() }
        let cancellation = HTTPUploadCancellation()
        progress(.init(bytesSent: 0, totalBytes: form.fileBytes))
        let (data, response): (Data, URLResponse) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = uploadSession.uploadTask(with: uploadRequest, fromFile: form.url) { data, response, error in
                    cancellation.clear()
                    if let error { continuation.resume(throwing: PrinterConnectionError.network(error)) }
                    else if let data, let response { continuation.resume(returning: (data, response)) }
                    else { continuation.resume(throwing: PrinterConnectionError.invalidResponse) }
                }
                cancellation.start(task)
            }
        } onCancel: { cancellation.cancel() }

        try check(response, data: data)
        let json = try Self.object(data)
        let path: String?
        switch kind {
        case .moonraker:
            // Moonraker's upload response is unwrapped. Accept the normal result envelope as well.
            let result = json["result"] as? [String: Any] ?? json
            if result["print_started"] as? Bool == true || result["print_queued"] as? Bool == true {
                throw PrinterConnectionError.printStartUnconfirmed
            }
            let item = result["item"] as? [String: Any]
            guard item?["root"] as? String == "gcodes" else { throw PrinterConnectionError.uploadNotConfirmed }
            path = item?["path"] as? String
        case .octoPrint:
            if json["effectivePrint"] as? Bool == true { throw PrinterConnectionError.printStartUnconfirmed }
            guard json["done"] as? Bool == true else { throw PrinterConnectionError.uploadNotConfirmed }
            let local = (json["files"] as? [String: Any])?["local"] as? [String: Any]
            let single = json["file"] as? [String: Any]
            let item = local ?? single
            guard let item, (item["origin"] as? String ?? "local") == "local" else {
                throw PrinterConnectionError.uploadNotConfirmed
            }
            // A basename alone does not identify a file in a subdirectory.
            path = item["path"] as? String
        }
        guard let path, Self.validPath(path) else { throw PrinterConnectionError.uploadNotConfirmed }
        try Task.checkCancellation()
        progress(.init(bytesSent: form.fileBytes, totalBytes: form.fileBytes))
        return path
    }

    private func request(_ route: String, method: String = "GET", query: [URLQueryItem] = [],
                         body: [String: Any]? = nil) throws -> URLRequest {
        guard var url = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw PrinterConnectionError.unreachable
        }
        let base = url.path.hasSuffix("/") ? String(url.path.dropLast()) : url.path
        url.path = base + "/" + route
        if !query.isEmpty {
            url.queryItems = query
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let address = url.url else { throw PrinterConnectionError.unreachable }
        var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = method
        if let apiKey { request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func send(_ request: URLRequest, via alternate: PrinterHTTPSession? = nil) async throws -> Data {
        let transport = alternate ?? owner
        defer { withExtendedLifetime(transport) {} }
        do {
            try Task.checkCancellation()
            let (data, response) = try await transport.session.data(for: request)
            try check(response, data: data)
            return data
        } catch { throw PrinterConnectionError.network(error) }
    }

    private func check(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw PrinterConnectionError.invalidResponse }
        switch http.statusCode {
        case 200...299: break
        case 401: throw PrinterConnectionError.invalidAccessCode
        case 403: throw PrinterConnectionError.authorizationRequired
        case 507: throw PrinterConnectionError.storageFull
        default:
            let message = String(decoding: data.prefix(8_192), as: UTF8.self).lowercased()
            if message.contains("no space left on device") || message.contains("insufficient storage") {
                throw PrinterConnectionError.storageFull
            }
            throw PrinterConnectionError.httpStatus(http.statusCode)
        }
    }

    private static func object(_ data: Data) throws -> [String: Any] {
        guard let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PrinterConnectionError.invalidResponse
        }
        return value
    }

    private static func temperature(_ value: Any?, current: String) -> PrinterSnapshot.Temperature {
        let temperature = value as? [String: Any]
        return .init(current: temperature?[current] as? Double, target: temperature?["target"] as? Double)
    }

    private static func status(_ text: String?) -> BambuState.PrintStatus? {
        guard let text else { return nil }
        switch text.lowercased() {
        case "standby", "operational", "ready", "idle", "cancelled": return .idle
        case "starting", "preparing": return .preparing
        case "printing", "resuming": return .running
        case "paused", "pausing": return .paused
        case "complete", "completed": return .finished
        case "error", "failed": return .failed
        default: return .unknown(text)
        }
    }

    private static func validPath(_ path: String) -> Bool {
        !path.isEmpty && !path.unicodeScalars.contains {
            $0.value == 92 || CharacterSet.controlCharacters.contains($0)
        } && path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy {
            !$0.isEmpty && $0 != "." && $0 != ".."
        }
    }
}

/// Reads single pictures as fast as the printer delivers them, at most five per second.
public struct HTTPPrinterCamera: Sendable {
    let url: URL
    public let orientation: PrinterCameraOrientation
    fileprivate let owner: PrinterHTTPSession

    public func frames() -> PrinterCameraStream {
        let (stream, continuation) = PrinterCameraStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            var failures = 0
            while !Task.isCancelled {
                let next = ContinuousClock.now + .milliseconds(200)
                do {
                    // The API key stays out: the camera may be a different device.
                    let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
                    let (data, response) = try await owner.session.data(for: request)
                    guard let status = (response as? HTTPURLResponse)?.statusCode else { throw PrinterConnectionError.invalidResponse }
                    guard status == 200 else { throw PrinterConnectionError.httpStatus(status) }
                    guard data.starts(with: [0xFF, 0xD8]) else { throw PrinterConnectionError.cameraMissing }
                    continuation.yield(.jpeg(data))
                    failures = 0
                } catch {
                    failures += 1
                    if failures == 3 {
                        continuation.finish(throwing: Task.isCancelled ? CancellationError() : PrinterConnectionError.network(error))
                        return
                    }
                }
                try? await Task.sleep(until: next)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

struct MultipartFile {
    let url: URL
    let headerBytes: Int64
    let fileBytes: Int64

    init(source: URL, name: String, boundary: String, fields: [(String, String)], field: String = "file",
         offset: Int64 = 0, limit: Int64? = nil) throws {
        let body = FileManager.default.temporaryDirectory.appendingPathComponent("PrinterKit-" + UUID().uuidString)
        let prefix = fields.map { key, value in
            "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n"
        }.joined()
        let part = "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(field)\"; filename=\"\(name)\"\r\n"
        let header = Data((prefix + part + "Content-Type: application/octet-stream\r\n\r\n").utf8)

        do {
            guard try source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw PrinterConnectionError.invalidFile
            }
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            guard FileManager.default.createFile(atPath: body.path, contents: nil,
                                                 attributes: [.posixPermissions: 0o600]) else {
                throw PrinterConnectionError.invalidFile
            }
            let output = try FileHandle(forWritingTo: body)
            defer { try? output.close() }
            try output.write(contentsOf: header)
            if offset > 0 { try input.seek(toOffset: UInt64(offset)) }
            var copied: Int64 = 0
            while copied < (limit ?? Int64.max) {
                try Task.checkCancellation()
                let count = Int(min(65_536, (limit ?? Int64.max) - copied))
                guard let bytes = try input.read(upToCount: count), !bytes.isEmpty else { break }
                try output.write(contentsOf: bytes)
                copied += Int64(bytes.count)
            }
            guard copied > 0, limit == nil || limit == copied else { throw PrinterConnectionError.invalidFile }
            try output.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8))
            url = body
            headerBytes = Int64(header.count)
            fileBytes = copied
        } catch {
            try? FileManager.default.removeItem(at: body)
            if error is CancellationError { throw PrinterConnectionError.cancelled }
            throw PrinterConnectionError.invalidFile
        }
    }
}

public actor HTTPPrinterConnection: PrinterConnection, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let client: PrinterHTTPClient
    private let pollInterval: Duration
    private var statesFeed = PrinterStates()
    private var generation: UUID?
    private var connecting: Task<HTTPPrinterStatus, any Error>?
    private var objects: MoonrakerObjects?
    private var settingTask: Task<Void, any Error>?
    private var polling: Task<Void, Never>?
    private var runningCommand: Task<Void, any Error>?
    private var uploadTask: Task<String, any Error>?
    private var uploads: [String: PrinterUpload] = [:]
    private var available: PrinterCapabilities

    public init(kind: HTTPPrinterKind, baseURL: URL, apiKey: String? = nil,
                capabilities: PrinterCapabilities = [], configuration: URLSessionConfiguration = .ephemeral,
                pollInterval: Duration = .seconds(2)) throws {
        guard configuration.identifier == nil, let url = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw PrinterConnectionError.unreachable
        }
        if let apiKey, apiKey.utf8.contains(where: { $0 < 32 || $0 == 127 }) {
            throw PrinterConnectionError.invalidAccessCode
        }
        let delegate = PrinterHTTPDelegate()
        // A queued G-code script may keep its HTTP connection busy even with
        // a single connection per host. Give status polling its own session.
        let scripts = kind == .moonraker
            ? PrinterHTTPSession(URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)) : nil
        client = PrinterHTTPClient(kind: kind, baseURL: baseURL, apiKey: apiKey,
                                   owner: PrinterHTTPSession(URLSession(configuration: configuration, delegate: delegate,
                                                                          delegateQueue: nil)), scriptOwner: scripts)
        self.pollInterval = max(.milliseconds(20), pollInterval)
        available = capabilities
    }

    deinit {
        connecting?.cancel()
        settingTask?.cancel()
        polling?.cancel()
        uploadTask?.cancel()
        statesFeed.finish()
    }

    public nonisolated var description: String { "HTTP printer connection" }
    public nonisolated var debugDescription: String { description }
    public nonisolated var customMirror: Mirror { Mirror(self, children: [Mirror.Child]()) }

    public func states() -> AsyncStream<PrinterSnapshot> {
        statesFeed.subscribe { [weak self] id in Task { await self?.removeSubscriber(id) } }
    }

    private func removeSubscriber(_ id: UUID) { statesFeed.remove(id) }

    public func capabilities() -> PrinterCapabilities { available }

    public func connect() async throws {
        if statesFeed.snapshot.link == .connected { return }
        guard generation == nil else { throw PrinterConnectionError.busy }
        let id = UUID()
        generation = id
        setLink(.connecting)
        let client = self.client
        let task = Task { try await client.status() }
        connecting = task
        do {
            let status = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard generation == id, !Task.isCancelled else { throw PrinterConnectionError.cancelled }
            connecting = nil
            publish(status)
            let interval = self.pollInterval
            polling = Task { [weak self] in
                if await client.cameraAvailable() { await self?.addCamera(id: id) }
                var known = status.objects
                while !Task.isCancelled {
                    do { try await Task.sleep(for: interval) } catch { return }
                    let result: Result<HTTPPrinterStatus, PrinterConnectionError>
                    do {
                        let update = try await client.status(objects: known)
                        known = update.objects
                        result = .success(update)
                    } catch {
                        known = nil
                        result = .failure(.network(error))
                    }
                    guard await self?.apply(result, id: id) == true else { return }
                }
            }
        } catch {
            let failure = generation != id || Task.isCancelled ? .cancelled : PrinterConnectionError.network(error)
            if generation == id {
                connecting = nil
                generation = nil
                setLink(failure == .cancelled ? .disconnected : .failed(failure))
            }
            throw failure
        }
    }

    public func disconnect() {
        generation = nil
        connecting?.cancel()
        connecting = nil
        polling?.cancel()
        polling = nil
        runningCommand?.cancel()
        setLink(.disconnected)
    }

    public func upload(file: URL, progress: @escaping PrinterUploadHandler) async throws -> PrinterUpload {
        guard statesFeed.snapshot.link == .connected, let id = generation else {
            throw PrinterConnectionError.unreachable
        }
        guard uploadTask == nil, runningCommand == nil else { throw PrinterConnectionError.busy }
        let name = try uploadName(file)
        let source = name.lowercased()
        uploads.removeValue(forKey: source)
        let client = self.client
        let task = Task.detached { try await client.upload(file, name: name, progress: progress) }
        uploadTask = task
        defer { uploadTask = nil }
        do {
            let path = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard generation == id, !task.isCancelled, !Task.isCancelled else { throw PrinterConnectionError.cancelled }
            let receipt = PrinterUpload(path: path)
            // Different local names can resolve to the same sanitized printer path.
            uploads = uploads.filter { $0.value.path.caseInsensitiveCompare(path) != .orderedSame }
            uploads[source] = receipt
            return receipt
        } catch {
            // A lost response leaves the actual replacement path unknown.
            let failure = PrinterConnectionError.network(error)
            if failure != .invalidFile { uploads.removeAll() }
            if task.isCancelled || Task.isCancelled { throw PrinterConnectionError.cancelled }
            throw failure
        }
    }

    public func cancelUpload() { uploadTask?.cancel() }

    public func set(_ setting: PrinterSetting) async throws {
        let status = statesFeed.snapshot
        guard status.link == .connected, let id = generation else { throw PrinterConnectionError.unreachable }
        guard status.controls.contains(setting.control) else { throw PrinterConnectionError.commandRejected }
        let valid: Bool
        switch setting {
        case .nozzle(let value, let id):
            let knownTool = status.tools.contains(where: { $0.id == id }) || (status.tools.isEmpty && id == 0)
            let limit = status.nozzleLimit(forTool: id)
            valid = knownTool && value >= 0 && Double(value) <= limit
        case .bed(let value): valid = value >= 0 && Double(value) <= (status.bedMaximum ?? 120)
        case .chamber: valid = false
        case .speed(let value): valid = (10...300).contains(value)
        case .fan(let value, let id):
            valid = (0...100).contains(value) && status.fans.contains(where: { $0.id == id })
        case .light: valid = true
        }
        guard valid else { throw PrinterConnectionError.commandRejected }
        guard !Task.isCancelled else { throw PrinterConnectionError.cancelled }
        guard settingTask == nil else { throw PrinterConnectionError.busy }
        let task = Task { [client, objects] in try await client.set(setting, objects: objects) }
        settingTask = task
        defer { settingTask = nil }
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard generation == id, !task.isCancelled, !Task.isCancelled else { throw PrinterConnectionError.cancelled }
        } catch { throw PrinterConnectionError.network(error) }
    }

    public func start(_ job: PrinterJob) async throws {
        try await run("start", upload: job.upload)
    }

    public func pause() async throws { try await run("pause") }
    public func resume() async throws { try await run("resume") }
    public func stop() async throws { try await run("cancel") }

    private func run(_ action: String, upload: PrinterUpload? = nil) async throws {
        guard statesFeed.snapshot.link == .connected else { throw PrinterConnectionError.unreachable }
        guard runningCommand == nil else { throw PrinterConnectionError.busy }
        guard !Task.isCancelled else { throw PrinterConnectionError.cancelled }
        if let upload {
            guard uploadTask == nil else { throw PrinterConnectionError.busy }
            guard let match = uploads.first(where: { $0.value == upload }) else {
                throw PrinterConnectionError.uploadNotConfirmed
            }
            uploads.removeValue(forKey: match.key)
        }
        let client = self.client
        let task = Task {
            try Task.checkCancellation()
            try await client.command(action, path: upload?.path)
        }
        runningCommand = task
        defer { runningCommand = nil }
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch {
            let failure = PrinterConnectionError.network(error)
            if action == "start", [.unreachable, .cancelled, .invalidResponse].contains(failure) {
                throw PrinterConnectionError.printStartUnconfirmed
            }
            throw failure
        }
    }

    public func camera() async throws -> HTTPPrinterCamera { try await client.camera() }

    private func addCamera(id: UUID) {
        if generation == id { available.insert(.camera) }
    }

    private func publish(_ status: HTTPPrinterStatus) {
        objects = status.objects
        statesFeed.snapshot = status.snapshot
        if status.snapshot.controls.contains(.light) { available.insert(.light) }
        else { available.remove(.light) }
        statesFeed.publish()
    }

    private func apply(_ result: Result<HTTPPrinterStatus, PrinterConnectionError>, id: UUID) -> Bool {
        guard generation == id, !Task.isCancelled else { return false }
        switch result {
        case .success(let status):
            publish(status)
        case .failure(let failure):
            if failure == .invalidAccessCode || failure == .authorizationRequired {
                generation = nil
                polling = nil
                setLink(.failed(failure))
                return false
            }
            setLink(.reconnecting)
        }
        return true
    }

    private func setLink(_ link: PrinterSnapshot.Link) {
        if link != .connected {
            statesFeed.snapshot.controls.removeAll()
            settingTask?.cancel()
            objects = nil
            uploads.removeAll()
            uploadTask?.cancel()
        }
        statesFeed.snapshot.link = link
        statesFeed.publish()
    }
}
