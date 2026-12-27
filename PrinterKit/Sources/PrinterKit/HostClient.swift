import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

typealias HostJSON = [String: Any]

struct HostClient: Sendable, RedactedPrinterClient {
    let kind: PrinterHostKind
    let base: URL
    let user: String
    let key: String
    var model: String
    let wire: any HostTransport
    var duetSession: String?
    var dsf = false
    var slug = ""
    var putFiles = false

    var serialFlash: Bool { kind == .flashforge && user.isEmpty }
    var cc2: Bool { PrinterHostKind.isCentauri2(model) }
    var centauri: Bool { model.lowercased().contains("centauri") }
    var cfs: Bool { ["K1", "K1 SE", "K1C", "K1_CFS-C", "F008", "F012", "F021", "F022"].contains(model) }
    var flashPort: Int? { base.port ?? 8898 }

    static func object(_ data: Data) throws -> HostJSON {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? HostJSON else {
            throw PrinterConnectionError.invalidResponse
        }
        return json
    }

    static func encode(_ json: HostJSON) throws -> Data {
        guard let data = try? JSONSerialization.data(withJSONObject: json) else {
            throw PrinterConnectionError.invalidResponse
        }
        return data
    }

    static func number(_ value: Any?) -> Int? {
        (value as? Int) ?? (value as? String).flatMap(Int.init)
    }

    static func rejected(_ json: HostJSON) -> Bool {
        if let message = json["error"], !(message is NSNull), message as? String != "",
           number(message) != 0 { return true }
        return (number(json["err"]) ?? 0) != 0 || json["success"] as? Bool == false ||
            (number(json["code"]) ?? 0) != 0 || (number(json["error_code"]) ?? 0) != 0
    }

    static func component(_ text: String) -> Bool {
        !text.isEmpty && text != "." && text != ".." && text.utf8.count <= 255 &&
        text.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) ||
            (97...122).contains($0) || [45, 46, 95].contains($0) }
    }

    func request(_ route: String, _ method: String = "GET", query: [String: String] = [:],
                 port: Int? = nil, socket: Bool = false) throws -> URLRequest {
        guard var url = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw PrinterConnectionError.unreachable
        }
        if let port { url.port = port }
        if socket { url.scheme = url.scheme?.lowercased() == "https" ? "wss" : "ws" }
        if !url.path.hasSuffix("/") { url.path += "/" }
        url.path += route
        if !query.isEmpty {
            // FlashAir's CGI expects WRITEPROTECT before FTIME.
            let keys = query.keys.sorted { kind == .flashAir ? $0 > $1 : $0 < $1 }
            url.queryItems = keys.map { URLQueryItem(name: $0, value: query[$0]) }
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let address = url.url else { throw PrinterConnectionError.unreachable }
        var result = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        result.httpMethod = method
        switch kind {
        case .creality where !key.isEmpty && !socket:
            result.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        case .duet:
            if let duetSession { result.setValue(duetSession, forHTTPHeaderField: "X-Session-Key") }
        case .elegooLink where cc2:
            result.setValue(key, forHTTPHeaderField: "X-Token")
            result.setValue("application/json", forHTTPHeaderField: "Accept")
        case .elegooLink where !socket && !key.isEmpty, .prusaLink where user.isEmpty, .repetier, .astroBox:
            result.setValue(key, forHTTPHeaderField: "X-Api-Key")
        default: break
        }
        return result
    }

    @discardableResult
    func send(_ request: URLRequest, body: HostBody? = nil, expected: Int? = nil, starting: Bool = false) async throws -> Data {
        try Task.checkCancellation()
        let (data, status) = try await wire.http(request, body: body)
        try Task.checkCancellation()
        switch status {
        case 401, 403: throw PrinterConnectionError.invalidAccessCode
        case 409, 423: throw PrinterConnectionError.commandRejected
        case 507: throw PrinterConnectionError.storageFull
        case 200...299: break
        default: throw PrinterConnectionError.httpStatus(status)
        }
        if let expected, expected != status { throw PrinterConnectionError.invalidResponse }
        if let json = try? Self.object(data) {
            if Self.rejected(json) { throw PrinterConnectionError.commandRejected }
            if body != nil, !starting, json["effectivePrint"] as? Bool == true || json["print_started"] as? Bool == true ||
                json["print_queued"] as? Bool == true {
                throw PrinterConnectionError.printStartUnconfirmed
            }
            if body != nil, json["done"] as? Bool == false { throw PrinterConnectionError.uploadNotConfirmed }
        } else {
            let prefix = String(decoding: data.prefix(128), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !prefix.hasPrefix("error"), !prefix.hasPrefix("fail"), !prefix.hasPrefix("denied"),
                  !prefix.hasPrefix("unauthorized") else { throw PrinterConnectionError.commandRejected }
            if body != nil, kind != .flashAir, prefix.hasPrefix("<") || prefix.hasPrefix("{") {
                throw PrinterConnectionError.uploadNotConfirmed
            }
        }
        return data
    }

    func console(_ frames: [HostFrame]) async throws {
        guard let host = base.host(percentEncoded: false) else { throw PrinterConnectionError.unreachable }
        let port: UInt16 = kind == .mks ? 8080 : UInt16(exactly: base.port ?? 8899) ?? 8899
        try Task.checkCancellation()
        try await wire.console(host: host.trimmingCharacters(in: CharacterSet(charactersIn: "[]")), port: port, frames: frames)
    }

    func open() async throws -> (HostClient, PrinterSnapshot) {
        var session = self
        switch kind {
        case .flashforge where serialFlash:
            try await console([.command("~M601 S1")])
            var snapshot = PrinterSnapshot()
            snapshot.link = .connected
            return (session, snapshot)
        case .prusaLink:
            let version = try await version("PrusaLink")
            session.putFiles = (version["capabilities"] as? HostJSON)?["upload-by-put"] as? Bool == true
        case .duet:
            do {
                let info = try Self.object(await send(request("rr_connect", query: [
                    "password": key.isEmpty ? "reprap" : key, "time": Self.timestamp()
                ])))
                guard Self.number(info["err"]) == 0 else { throw PrinterConnectionError.invalidResponse }
                if let token = Self.number(info["sessionKey"]) { session.duetSession = String(token) }
            } catch PrinterConnectionError.commandRejected {
                throw PrinterConnectionError.invalidAccessCode
            } catch PrinterConnectionError.httpStatus(404) {
                session.dsf = true
                if !key.isEmpty {
                    let auth = try Self.object(await send(request("machine/connect", query: ["password": key])))
                    let token = (auth["sessionKey"] as? String) ?? Self.number(auth["sessionKey"]).map(String.init)
                    guard let token, Self.component(token) else { throw PrinterConnectionError.invalidAccessCode }
                    session.duetSession = token
                }
            }
        case .repetier:
            let info = try Self.object(await send(request("printer/info")))
            guard info["software"] as? String == "Repetier-Server" ||
                (info["software"] == nil && (info["name"] as? String)?.hasPrefix("Repetier") == true)
            else { throw PrinterConnectionError.invalidResponse }
            let printers = try await listPrinters()
            let chosen = printers.count == 1 ? printers.first : printers.first { $0["slug"] as? String == model }
            guard let name = chosen?["slug"] as? String, Self.component(name) else {
                throw PrinterConnectionError.invalidResponse
            }
            session.slug = name
            return (session, try await session.repetierSnapshot(printers))
        case .creality:
            let info = try Self.object(await send(request("info")))
            if let name = info["model"] as? String, !name.isEmpty { session.model = name }
            return (session, try await session.crealitySnapshot())
        default: break
        }
        do { return (session, try await session.status()) }
        catch {
            await session.close()
            throw error
        }
    }

    func close() async {
        if kind == .duet && (!dsf || duetSession != nil) {
            _ = try? await send(request(dsf ? "machine/disconnect" : "rr_disconnect"))
        }
    }

    private func version(_ product: String) async throws -> HostJSON {
        let version = try Self.object(await send(request("api/version")))
        let name = version["text"] as? String
        guard version["api"] is String,
              kind == .elegooLink || name?.hasPrefix(product) == true || (product == "PrusaLink" && name?.hasPrefix("OctoPrint") == true)
                || (product != "PrusaLink" && name == nil) else { throw PrinterConnectionError.invalidResponse }
        return version
    }

    func status() async throws -> PrinterSnapshot {
        var snapshot = PrinterSnapshot()
        snapshot.link = .connected
        switch kind {
        case .prusaLink: return try await prusaSnapshot()
        case .duet: return try await duetSnapshot()
        case .repetier: return try await repetierSnapshot(listPrinters())
        case .creality:
            _ = try Self.object(await send(request("info")))
            return try await crealitySnapshot()
        case .elegooLink where cc2:
            let info = try Self.object(await send(request("system/info", query: ["X-Token": key])))
            guard Self.number(info["error_code"]) == 0,
                  let sn = (info["system_info"] as? HostJSON)?["sn"] as? String, !sn.isEmpty else {
                throw PrinterConnectionError.invalidResponse
            }
        case .elegooLink where centauri:
            let data = try await send(request(""))
            guard String(decoding: data, as: UTF8.self).lowercased().contains("elegoo") else {
                throw PrinterConnectionError.invalidResponse
            }
        case .elegooLink: _ = try await version("OctoPrint")
        case .flashforge where serialFlash: try await console([.command("~M119")])
        case .flashforge:
            var req = try request("detail", "POST", port: flashPort)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try Self.encode(["serialNumber": user, "checkCode": key])
            _ = try Self.object(await send(req))
        case .mks: try await console([.command("M105")])
        case .esp3d: try await send(request("command", query: ["plain": "M105"]))
        case .astroBox: _ = try await version("AstroBox")
        case .ultiMaker:
            let data = try await send(request("api/v1/system/variant"))
            guard let variant = try? JSONDecoder().decode(String.self, from: data),
                  variant.hasPrefix("Ultimaker 3") || variant == "Ultimaker S5" else {
                throw PrinterConnectionError.invalidResponse
            }
            guard Self.component(user) else { throw PrinterConnectionError.invalidAccessCode }
            let check = try Self.object(await send(request("api/v1/auth/check/" + user)))
            guard check["message"] as? String == "authorized" else { throw PrinterConnectionError.invalidAccessCode }
            let verify = try await send(request("api/v1/auth/verify"))
            guard (try? JSONDecoder().decode(String.self, from: verify)) == "ok" ||
                    (try? Self.object(verify))?["message"] as? String == "ok" else {
                throw PrinterConnectionError.invalidAccessCode
            }
        case .flashAir:
            let data = try await send(request("command.cgi", query: ["op": "118"]))
            guard data.first == 49 else { throw PrinterConnectionError.storageUnavailable }
        case .moonraker, .octoPrint: throw PrinterConnectionError.invalidResponse
        }
        return snapshot
    }

    private func crealitySnapshot() async throws -> PrinterSnapshot {
        var snapshot = PrinterSnapshot()
        snapshot.link = .connected
        if cfs {
            let req = try request("", port: 9999, socket: true)
            let message = try Self.encode(["method": "get", "params": ["boxsInfo": 1]])
            if let data = try? await wire.socket(req, message: message, reply: .boxes),
               let json = try? Self.object(data) {
                snapshot.slots = HostFilaments.creality(json)
            }
        }
        return snapshot
    }

    static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return formatter.string(from: Date())
    }
}
