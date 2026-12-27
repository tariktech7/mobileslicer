import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import PrinterKit

/// Plays a camera: answers RTSP requests like a server or sends prepared bytes.
private actor CameraTransport: ByteTransport {
    private var waiting: [Data]
    private var reader: CheckedContinuation<Data?, any Error>?
    private var closed = false
    private(set) var requests: [String] = []
    private(set) var written = Data()
    private let answer: (@Sendable (String) -> Data)?
    private let refuses, ends: Bool

    init(_ data: [Data] = [], refuses: Bool = false, ends: Bool = false, answer: (@Sendable (String) -> Data)? = nil) {
        waiting = data
        self.refuses = refuses
        self.ends = ends
        self.answer = answer
    }

    func open() async throws { if refuses { throw PrinterConnectionError.unreachable } }
    func read() async throws -> Data? {
        if !waiting.isEmpty { return waiting.removeFirst() }
        if closed || ends { return nil }
        return try await withCheckedThrowingContinuation { reader = $0 }
    }
    func write(_ data: Data) async throws {
        written.append(data)
        guard let answer else { return }
        let text = String(decoding: data, as: UTF8.self)
        requests.append(text)
        // In small pieces, as a network may deliver it.
        let bytes = answer(text)
        waiting += stride(from: 0, to: bytes.count, by: 700).map { bytes[$0..<min($0 + 700, bytes.count)] }
        if let reader, !waiting.isEmpty { self.reader = nil; reader.resume(returning: waiting.removeFirst()) }
    }
    func finishWriting() async throws {}
    func close() async { closed = true; reader?.resume(returning: nil); reader = nil }
}

private func rtp(_ number: UInt16, time: UInt8, last: Bool, _ payload: [UInt8]) -> [UInt8] {
    [0x80, last ? 0xE0 : 0x60, UInt8(number >> 8), UInt8(number & 255), 0, 0, 0, time, 1, 2, 3, 4] + payload
}

private let sdp = """
v=0
m=audio 0 RTP/AVP 97
a=control:track2
m=video 0 RTP/AVP 96
a=rtpmap:96 H264/90000
a=fmtp:96 packetization-mode=1;sprop-parameter-sets=Z0IAKeKQ,aM48gA==;profile-level-id=420029
a=control:track1
"""

/// A server that asks for a login first and sends `packets` right after PLAY.
private func server(code: String = "invented-code", packets: [[UInt8]]) -> @Sendable (String) -> Data {
    { request in
        let words = request.split(separator: " ")
        let number = request.components(separatedBy: "CSeq: ")[1].prefix { $0.isNumber }
        func reply(_ status: String, _ headers: String = "", _ body: String = "") -> Data {
            Data("RTSP/1.0 \(status)\r\nCSeq: \(number)\r\n\(headers)\(body.isEmpty ? "" : "Content-Length: \(body.utf8.count)\r\n")\r\n\(body)".utf8)
        }
        let secret = MD5.hex("\(MD5.hex("bblp:cam:\(code)")):n1:\(MD5.hex("\(words[0]):\(words[1])"))")
        guard request.contains("response=\"\(secret)\"") else {
            return reply("401 Unauthorized", "WWW-Authenticate: Digest realm=\"cam\", nonce=\"n1\"\r\n")
        }
        switch words[0] {
        case "DESCRIBE": return reply("200 OK", "Content-Base: rtsps://192.0.2.9:322/streaming/live/1/\r\n", sdp)
        case "SETUP" where words[1].hasSuffix("/live/1/track1"): return reply("200 OK", "Session: 77;timeout=60\r\n")
        case "PLAY" where request.contains("Session: 77\r\n"):
            var data = Data(), rest = packets
            func append(_ packet: [UInt8]) { data += [0x24, 0, UInt8(packet.count >> 8), UInt8(packet.count & 255)] + packet }
            if !rest.isEmpty { append(rest.removeFirst()) } // some servers are quicker with the video than with the answer
            data += reply("200 OK")
            data += [0x24, 1, 0, 2, 9, 9] // sender report on the other channel
            rest.forEach(append)
            return data
        default: return reply("454 Session Not Found")
        }
    }
}

private final class StubCamera: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let client else { return }
        var status = 200
        var body = Data()
        switch url.absoluteString {
        case "http://klipper.invalid:7125/server/webcams/list":
            body = Data(#"{"result":{"webcams":[{"enabled":false,"snapshot_url":"/off"},{"enabled":true,"snapshot_url":"/webcam/?action=snapshot","stream_url":"/webcam/?action=stream","flip_horizontal":true,"rotation":90}]}}"#.utf8)
        case "http://local.invalid:7125/server/webcams/list":
            body = Data(#"{"result":{"webcams":[{"snapshot_url":"","stream_url":"http://localhost:8080/stream"}]}}"#.utf8)
        case "http://none.invalid:7125/server/webcams/list": body = Data(#"{"result":{"webcams":[]}}"#.utf8)
        case "http://octo.invalid:5000/api/settings":
            body = Data(#"{"webcam":{"streamUrl":"/webcam/?action=stream","snapshotUrl":"http://127.0.0.1:8080/?action=snapshot","rotate90":true}}"#.utf8)
        case "http://klipper.invalid/webcam/?action=snapshot", "http://octo.invalid:5000/webcam/?action=snapshot":
            // The camera may be another device and must not see the key.
            if request.value(forHTTPHeaderField: "X-Api-Key") == nil { body = Data([0xFF, 0xD8, 1]) } else { status = 400 }
        default: status = 404
        }
        client.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                           cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: body)
        client.urlProtocolDidFinishLoading(self)
    }
}

final class PrinterCameraTests: XCTestCase, @unchecked Sendable {
    private func camera(_ kind: BambuCamera.Kind, _ transport: CameraTransport) -> BambuCamera {
        BambuCamera(host: "192.0.2.9", accessCode: "invented-code", kind: kind, trust: PrinterCertificateTrust { _ in true },
                    transportFactory: { _, _, _ in transport })
    }

    private func failure(_ stream: PrinterCameraStream) async -> PrinterConnectionError? {
        do { for try await _ in stream {}; return nil } catch { return error as? PrinterConnectionError }
    }

    func testTypedAddresses() {
        XCTAssertEqual(HTTPPrinterKind.moonraker.address(" 192.0.2.5 ")?.absoluteString, "http://192.0.2.5:7125")
        XCTAssertEqual(HTTPPrinterKind.moonraker.address("printer.local:7130/")?.absoluteString, "http://printer.local:7130")
        XCTAssertEqual(HTTPPrinterKind.moonraker.address("https://printer.local/")?.absoluteString, "https://printer.local")
        XCTAssertEqual(HTTPPrinterKind.octoPrint.address("http://192.0.2.5/#temp")?.absoluteString, "http://192.0.2.5")
        for text in ["", "ftp://192.0.2.5", "http://", "http://user:invented@192.0.2.5"] {
            XCTAssertNil(HTTPPrinterKind.octoPrint.address(text), text)
        }
    }

    func testKindOfCameraByModel() {
        XCTAssertEqual(BambuCamera.kind(model: "Bambu Lab P1S"), .pictures)
        XCTAssertEqual(BambuCamera.kind(model: "Bambu Lab A1 mini"), .pictures)
        XCTAssertEqual(BambuCamera.kind(model: "Bambu Lab H2D"), .video)
        XCTAssertEqual(BambuCamera.kind(model: "Bambu Lab X1 Carbon"), .video)
        XCTAssertEqual(BambuCamera.kind(model: nil), .video)
    }

    func testPicturesArriveInPieces() async throws {
        let picture: [UInt8] = [0xFF, 0xD8] + [UInt8](repeating: 7, count: 300)
        let message = Data([0x2E, 1, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0] + picture)
        let transport = CameraTransport([message.prefix(9), message.dropFirst(9).prefix(100), message.dropFirst(109)])
        for try await frame in camera(.pictures, transport).frames() {
            XCTAssertEqual(frame, .jpeg(Data(picture)))
            break
        }
        let login = await transport.written
        XCTAssertEqual(login.count, 80)
        XCTAssertEqual([UInt8](login[0..<8]), [0x40, 0, 0, 0, 0, 0x30, 0, 0])
        XCTAssertEqual(String(decoding: login[16..<20], as: UTF8.self), "bblp")
        XCTAssertEqual(String(decoding: login[48..<61], as: UTF8.self), "invented-code")
    }

    func testCameraThatIsSwitchedOffIsNamed() async {
        let refused = await failure(camera(.video, CameraTransport(refuses: true)).frames())
        XCTAssertEqual(refused, .cameraOff)
        let hangsUp = await failure(camera(.pictures, CameraTransport(ends: true)).frames())
        XCTAssertEqual(hangsUp, .cameraOff)
    }

    func testVideoWithLogin() async throws {
        let packets = [
            rtp(65534, time: 0, last: true, [0x41, 9]),                 // builds on a picture nobody has
            rtp(65535, time: 1, last: false, [0x7C, 0x85, 1, 2]),       // complete picture in three packets
            rtp(0, time: 1, last: false, [0x7C, 0x05, 3]),
            rtp(1, time: 1, last: true, [0x7C, 0x45, 4]),
            rtp(2, time: 2, last: false, [0x78, 0, 2, 0x41, 5, 0, 2, 0x41, 6]), // two units in one packet, no end mark
            rtp(3, time: 3, last: true, [0x41, 7]),
            rtp(9, time: 4, last: true, [0x41, 8])                      // packets are missing before this one
        ]
        let transport = CameraTransport(answer: server(packets: packets))
        var frames: [H264Frame] = []
        for try await case .h264(let frame) in camera(.video, transport).frames() {
            frames.append(frame)
            if frames.count == 3 { break }
        }
        XCTAssertEqual(frames.map(\.units), [[[0x65, 1, 2, 3, 4]], [[0x41, 5], [0x41, 6]], [[0x41, 7]]])
        XCTAssertEqual(frames.map(\.isComplete), [true, false, false])
        XCTAssertEqual(frames[0].sequenceSet, [0x67, 0x42, 0, 0x29, 0xE2, 0x90])
        let requests = await transport.requests
        XCTAssertEqual(requests.map { String($0.split(separator: " ")[0]) }, ["DESCRIBE", "DESCRIBE", "SETUP", "PLAY"])
        XCTAssertFalse(requests.joined().contains("invented-code"))
    }

    func testWrongCodeIsNamed() async {
        let result = await failure(camera(.video, CameraTransport(answer: server(code: "other", packets: []))).frames())
        XCTAssertEqual(result, .invalidAccessCode)
    }

    func testMD5AndBrokenPackets() {
        XCTAssertEqual(MD5.hex(""), "d41d8cd98f00b204e9800998ecf8427e")
        XCTAssertEqual(MD5.hex("12345678901234567890123456789012345678901234567890123456789012345678901234567890"), "57edf4a22be3c955ac49da2e2107b67a")
        var assembler = H264Assembler()
        XCTAssertTrue(assembler.add([]).isEmpty)
        for seed in 0..<3000 {
            var random = UInt64(seed) &* 0x9E3779B97F4A7C15 | 1
            let packet = (0..<(seed % 40)).map { i -> UInt8 in
                random = random &* 6364136223846793005 &+ 1442695040888963407
                return i == 0 ? 0x80 | UInt8(random >> 60) << 2 : UInt8(truncatingIfNeeded: random >> 33)
            }
            _ = assembler.add(packet)
        }
    }

    /// With real packets from ffmpeg, see MS_RTP: the file has "$", channel, length, packet, ...
    func testRealVideo() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MS_RTP"], let output = environment["MS_H264"] else { throw XCTSkip("MS_RTP fehlt") }
        var bytes = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))[...]
        var packets: [[UInt8]] = []
        while bytes.count > 4 {
            let size = Int(bytes[bytes.startIndex + 2]) << 8 | Int(bytes[bytes.startIndex + 3])
            packets.append(Array(bytes.dropFirst(4).prefix(size)))
            bytes = bytes.dropFirst(4 + size)
        }
        var assembler = H264Assembler()
        var video = Data()
        var count = 0
        for packet in packets {
            for frame in assembler.add(packet) {
                count += 1
                let sets = frame.isComplete ? [frame.sequenceSet, frame.pictureSet] : []
                for unit in sets + frame.units { video += [0, 0, 0, 1] + unit }
            }
        }
        print("BILDER \(count) aus \(packets.count) Paketen")
        try video.write(to: URL(fileURLWithPath: output))
    }

    func testPicturesOfKlipperAndOctoPrint() async throws {
        func printer(_ kind: HTTPPrinterKind, _ url: String) throws -> HTTPPrinterConnection {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.protocolClasses = [StubCamera.self]
            return try HTTPPrinterConnection(kind: kind, baseURL: XCTUnwrap(URL(string: url)), apiKey: "invented-key", configuration: configuration)
        }
        let klipper = try await printer(.moonraker, "http://klipper.invalid:7125").camera()
        XCTAssertTrue(klipper.orientation.flipHorizontal)
        XCTAssertEqual(klipper.orientation.degrees, 90)
        let octo = try await printer(.octoPrint, "http://octo.invalid:5000").camera()
        XCTAssertEqual(octo.orientation.degrees, 270)
        for camera in [klipper, octo] {
            var pictures = 0
            for try await frame in camera.frames() {
                XCTAssertEqual(frame, .jpeg(Data([0xFF, 0xD8, 1])))
                pictures += 1
                if pictures == 2 { break }
            }
        }
        let local = try await printer(.moonraker, "http://local.invalid:7125").camera()
        XCTAssertEqual(local.url.absoluteString, "http://local.invalid:8080/snapshot")
        do { _ = try await printer(.moonraker, "http://none.invalid:7125").camera(); XCTFail("Kamera erfunden") }
        catch { XCTAssertEqual(error as? PrinterConnectionError, .cameraMissing) }
    }
}
