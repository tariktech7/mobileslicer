import Foundation

/// The part of RTSP (RFC 2326) needed to receive one H.264 video over the connection that is already open.
actor RTSPSession {
    struct Response {
        let status: Int
        let headers: [String: [String]]
        let body: String
        func first(_ name: String) -> String? { headers[name]?.first }
    }

    private enum Message { case packet(channel: UInt8, [UInt8]), response(Response), other }

    private let transport: any ByteTransport
    private let reader: CameraReader
    private let url, user, password: String
    private var sequence = 0
    private var session: String?
    private var challenge: RTSPChallenge?
    private var early: [[UInt8]] = []
    private var lastRequest = ContinuousClock.now

    init(_ transport: any ByteTransport, url: String, user: String, password: String) {
        self.transport = transport
        reader = CameraReader(transport)
        (self.url, self.user, self.password) = (url, user, password)
    }

    func start() async throws -> H264Assembler {
        let description = try await request("DESCRIBE", url, ["Accept": "application/sdp"])
        let track = try SDPVideo(description.body)
        let base = description.first("content-base") ?? description.first("content-location") ?? url
        let setup = try await request("SETUP", track.address(base: base),
                                      ["Transport": "RTP/AVP/TCP;unicast;interleaved=0-1"])
        guard let id = setup.first("session")?.split(separator: ";").first else { throw PrinterConnectionError.invalidResponse }
        session = String(id)
        _ = try await request("PLAY", base, ["Range": "npt=0.000-"])
        return H264Assembler(parameterSets: track.parameterSets)
    }

    /// The next RTP packet of the video.
    func packet() async throws -> [UInt8] {
        if !early.isEmpty { return early.removeFirst() }
        while true {
            // Servers end a session after about a minute without a request. The answer needs no attention.
            if ContinuousClock.now - lastRequest > .seconds(20) { try await send("OPTIONS", url, [:]) }
            if case .packet(0, let bytes) = try await message() { return bytes }
        }
    }

    private func request(_ method: String, _ url: String, _ headers: [String: String]) async throws -> Response {
        for attempt in 0...1 {
            try await send(method, url, headers)
            let response = try await withTransportTimeout(transport) { try await self.response() }
            if response.status == 401, attempt == 0,
               let next = RTSPChallenge(response.headers["www-authenticate"] ?? []) {
                challenge = next
                continue
            }
            switch response.status {
            case 200...299: return response
            case 401, 403: throw PrinterConnectionError.invalidAccessCode
            default: throw PrinterConnectionError.httpStatus(response.status)
            }
        }
        throw PrinterConnectionError.invalidAccessCode
    }

    private func response() async throws -> Response {
        while true {
            switch try await message() {
            case .packet(0, let bytes): if early.count < 500 { early.append(bytes) }
            case .response(let response) where response.first("cseq").flatMap(Int.init) == sequence: return response
            default: break
            }
        }
    }

    private func send(_ method: String, _ url: String, _ headers: [String: String]) async throws {
        sequence += 1
        lastRequest = .now
        var text = "\(method) \(url) RTSP/1.0\r\nCSeq: \(sequence)\r\nUser-Agent: MobileSlicer\r\n"
        if let session { text += "Session: \(session)\r\n" }
        if let login = challenge?.answer(method: method, url: url, user: user, password: password) {
            text += "Authorization: \(login)\r\n"
        }
        for (name, value) in headers.sorted(by: { $0.key < $1.key }) { text += "\(name): \(value)\r\n" }
        try await transport.write(Data((text + "\r\n").utf8))
    }

    private func message() async throws -> Message {
        if try await reader.peek() == 0x24 { // "$" starts a packet between the answers
            let head = try await reader.read(4)
            return .packet(channel: head[1], try await reader.read(Int(head[2]) << 8 | Int(head[3])))
        }
        let lines = try await reader.header().components(separatedBy: "\r\n")
        var headers: [String: [String]] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased(), default: []]
                .append(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        let length = headers["content-length"]?.first.flatMap(Int.init) ?? 0
        guard (0...1_000_000).contains(length) else { throw PrinterConnectionError.invalidResponse }
        let body = String(decoding: try await reader.read(length), as: UTF8.self)
        let words = (lines.first ?? "").split(separator: " ")
        guard words.count >= 2, words[0].hasPrefix("RTSP/") else { return .other }
        guard let status = Int(words[1]) else { throw PrinterConnectionError.invalidResponse }
        return .response(Response(status: status, headers: headers, body: body))
    }
}

/// What the server wants to know before it answers (RFC 2617).
struct RTSPChallenge: Equatable {
    let digest: Bool
    let realm, nonce: String

    init?(_ offers: [String]) {
        guard let offer = offers.first(where: { $0.lowercased().hasPrefix("digest") }) ?? offers.first else { return nil }
        digest = offer.lowercased().hasPrefix("digest")
        guard digest || offer.lowercased().hasPrefix("basic") else { return nil }
        func value(_ name: String) -> String? {
            guard let start = offer.range(of: name + "=\"", options: .caseInsensitive),
                  let end = offer[start.upperBound...].firstIndex(of: "\"") else { return nil }
            return String(offer[start.upperBound..<end])
        }
        realm = value("realm") ?? ""
        nonce = value("nonce") ?? ""
        if digest, nonce.isEmpty { return nil }
    }

    func answer(method: String, url: String, user: String, password: String) -> String {
        guard digest else { return "Basic " + Data("\(user):\(password)".utf8).base64EncodedString() }
        let secret = MD5.hex("\(user):\(realm):\(password)")
        let response = MD5.hex("\(secret):\(nonce):\(MD5.hex("\(method):\(url)"))")
        return "Digest username=\"\(user)\", realm=\"\(realm)\", nonce=\"\(nonce)\", uri=\"\(url)\", response=\"\(response)\""
    }
}

/// The video part of a stream description (RFC 4566, RFC 6184).
struct SDPVideo: Equatable {
    let control: String
    let parameterSets: [[UInt8]]

    init(_ text: String) throws {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let start = lines.firstIndex(where: { $0.hasPrefix("m=video") }) else { throw PrinterConnectionError.cameraMissing }
        let part = lines[(start + 1)...].prefix { !$0.hasPrefix("m=") }
        guard part.contains(where: { $0.hasPrefix("a=rtpmap:") && $0.uppercased().contains(" H264/") }) else {
            throw PrinterConnectionError.invalidResponse
        }
        control = part.first { $0.hasPrefix("a=control:") }.map { String($0.dropFirst(10)) } ?? "*"
        let format = part.first { $0.hasPrefix("a=fmtp:") } ?? ""
        let sets = format.components(separatedBy: "sprop-parameter-sets=").dropFirst().first?.split(separator: ";").first
        parameterSets = (sets ?? "").split(separator: ",").compactMap {
            Data(base64Encoded: $0.trimmingCharacters(in: .whitespaces)).map { [UInt8]($0) }
        }
    }

    func address(base: String) -> String {
        if control == "*" { return base }
        if control.lowercased().hasPrefix("rtsp") { return control }
        return base.hasSuffix("/") ? base + control : base + "/" + control
    }
}

/// Only for the login of RTSP, which prescribes it. The connection itself is protected by TLS.
enum MD5 {
    private static let shifts: [UInt32] = [7, 12, 17, 22, 5, 9, 14, 20, 4, 11, 16, 23, 6, 10, 15, 21]
    private static let table: [UInt32] = (1...64).map { UInt32(abs(sin(Double($0))) * 4_294_967_296) }

    static func hex(_ text: String) -> String {
        var bytes = Array(text.utf8)
        let bits = UInt64(bytes.count) * 8
        bytes.append(0x80)
        while bytes.count % 64 != 56 { bytes.append(0) }
        for i in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: bits >> (8 * UInt64(i)))) }
        var state: [UInt32] = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476]
        for block in stride(from: 0, to: bytes.count, by: 64) {
            let words = (0..<16).map { i in (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[block + i * 4 + $1]) << UInt32(8 * $1) } }
            var (a, b, c, d) = (state[0], state[1], state[2], state[3])
            for i in 0..<64 {
                let mix: UInt32, word: Int
                switch i / 16 {
                case 0: (mix, word) = ((b & c) | (~b & d), i)
                case 1: (mix, word) = ((d & b) | (~d & c), (5 * i + 1) % 16)
                case 2: (mix, word) = (b ^ c ^ d, (3 * i + 5) % 16)
                default: (mix, word) = (c ^ (b | ~d), (7 * i) % 16)
                }
                let sum = a &+ mix &+ table[i] &+ words[word]
                let shift = shifts[i / 16 * 4 + i % 4]
                (a, d, c, b) = (d, c, b, b &+ (sum << shift | sum >> (32 - shift)))
            }
            state[0] &+= a; state[1] &+= b; state[2] &+= c; state[3] &+= d
        }
        return state.flatMap { word in (0..<4).map { String(format: "%02x", UInt8(truncatingIfNeeded: word >> (8 * UInt32($0)))) } }.joined()
    }
}
