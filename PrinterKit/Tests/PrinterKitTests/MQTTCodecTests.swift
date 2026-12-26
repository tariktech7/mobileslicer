import Foundation
import XCTest
@testable import PrinterKit

final class MQTTCodecTests: XCTestCase {
    func testAllPacketTypesWithEverySplitAndByteAtATime() throws {
        let packets: [MQTTCodec.Packet] = [
            .connect(.init(clientID: "test-client", cleanSession: false, keepAlive: 42,
                           will: .init(topic: "test/status", payload: Data([0, 255]), qos: .exactlyOnce, retain: true),
                           username: "test-user", password: Data("test-password".utf8))),
            .connAck(sessionPresent: true, code: .accepted),
            .subscribe(id: 258, subscriptions: [.init(filter: "test/+/report", qos: .atLeastOnce),
                                                 .init(filter: "another/#", qos: .exactlyOnce)]),
            .subAck(id: 258, codes: [.qos1, .rejected]),
            .publish(topic: "test/report", payload: Data(repeating: 42, count: 260), retain: true),
            .publish(topic: "test/request", payload: Data([1, 0, 255]), id: 258, duplicate: true),
            .pubAck(id: 258), .pingRequest, .pingResponse, .disconnect,
        ]
        for packet in packets {
            let frame = try MQTTCodec.encode(packet)
            for split in 0...frame.count {
                var decoder = MQTTCodec.Decoder()
                var decoded = try decoder.feed(frame.prefix(split))
                decoded += try decoder.feed(frame.dropFirst(split))
                XCTAssertEqual(decoded, [packet])
                try decoder.finish()
            }
        }
        let frames = try packets.reduce(into: Data()) { $0.append(try MQTTCodec.encode($1)) }
        var decoder = MQTTCodec.Decoder()
        var decoded: [MQTTCodec.Packet] = []
        for byte in frames { decoded += try decoder.feed(Data([byte])) }
        XCTAssertEqual(decoded, packets)
        try decoder.finish()
        XCTAssertEqual(try decoder.feed(frames), packets)
    }

    func testReferenceWireBytesAndLengthBoundaries() throws {
        XCTAssertEqual(try MQTTCodec.encode(.connect(.init(clientID: "a"))),
                       Data([0x10, 0x0d, 0, 4, 77, 81, 84, 84, 4, 2, 0, 60, 0, 1, 97]))
        XCTAssertEqual(try MQTTCodec.encode(.subscribe(id: 258, subscriptions: [.init(filter: "a", qos: .atLeastOnce)])),
                       Data([0x82, 6, 1, 2, 0, 1, 97, 1]))
        XCTAssertEqual(try MQTTCodec.encode(.publish(topic: "a", payload: Data([7]), id: 258, duplicate: true, retain: true)),
                       Data([0x3b, 6, 0, 1, 97, 1, 2, 7]))
        XCTAssertEqual(try MQTTCodec.encode(.publish(topic: "a", payload: Data(count: 124))).prefix(2),
                       Data([0x30, 0x7f]))
        XCTAssertEqual(try MQTTCodec.encode(.publish(topic: "a", payload: Data(count: 125))).prefix(3),
                       Data([0x30, 0x80, 1]))
    }

    func testMalformedFrames() throws {
        let frames: [[UInt8]] = [
            [0x00, 0], [0xc1, 0], [0xc0, 1, 0], [0xc0, 0x80, 0],
            [0xc0, 0x80, 0x80, 0x80, 0x80],
            [0x38, 0], [0x36, 0], [0x30, 3, 0, 1, 0xff], [0x30, 3, 0, 1, 0],
            [0x30, 3, 0, 1, 43], [0x30, 1, 0], [0x32, 5, 0, 1, 97, 0, 0],
            [0x20, 2, 1, 5], [0x20, 2, 0, 6], [0x20, 1, 0],
            [0x82, 2, 0, 1], [0x82, 6, 0, 1, 0, 1, 97, 3],
            [0x90, 3, 0, 1, 3], [0x40, 2, 0, 0],
            [0x10, 12, 0, 4, 77, 81, 84, 84, 4, 3, 0, 60, 0, 0],
        ]
        for frame in frames {
            var decoder = MQTTCodec.Decoder()
            XCTAssertThrowsError(try decoder.feed(Data(frame))) {
                XCTAssertEqual($0 as? MQTTCodec.Failure, .malformedPacket)
            }
        }
        var decoder = MQTTCodec.Decoder()
        XCTAssertThrowsError(try decoder.feed(Data([0x34, 0]))) {
            XCTAssertEqual($0 as? MQTTCodec.Failure, .unsupportedPacket)
        }
        XCTAssertThrowsError(try MQTTCodec.encode(.subscribe(id: 1, subscriptions: [.init(filter: "a/#/b")])))
        XCTAssertThrowsError(try MQTTCodec.encode(.publish(topic: "+", payload: Data())))
        XCTAssertThrowsError(try MQTTCodec.encode(.connect(.init(clientID: "", cleanSession: false))))
    }

    func testLimitsAndTruncation() throws {
        var decoder = MQTTCodec.Decoder(maximumPacketSize: 5)
        XCTAssertEqual(try decoder.feed(Data([0x30])), [])
        XCTAssertThrowsError(try decoder.feed(Data([4]))) {
            XCTAssertEqual($0 as? MQTTCodec.Failure, .packetTooLarge)
        }
        XCTAssertEqual(try decoder.feed(Data([0x30, 3, 0, 1])), [])
        XCTAssertThrowsError(try decoder.finish()) {
            XCTAssertEqual($0 as? MQTTCodec.Failure, .truncatedPacket)
        }
        XCTAssertEqual(try decoder.feed(Data([0x30, 3, 0, 1, 97, 0xc0, 0])),
                       [.publish(topic: "a", payload: Data()), .pingRequest])
        XCTAssertThrowsError(try MQTTCodec.encode(.publish(topic: "a", payload: Data([0])), maximumPacketSize: 5))
        XCTAssertThrowsError(try MQTTCodec.encode(.pingRequest, maximumPacketSize: Int.min))
    }

    func testConnectCredentialsAreRedacted() throws {
        let secret = "fictional-access-code"
        let connect = MQTTCodec.Connect(clientID: "test", username: "test", password: Data(secret.utf8))
        let packet = MQTTCodec.Packet.connect(connect)
        let wire = try MQTTCodec.encode(packet)
        var decoder = MQTTCodec.Decoder()
        _ = try decoder.feed(wire.dropLast())
        XCTAssertFalse(String(describing: connect).contains(secret))
        XCTAssertFalse(String(reflecting: packet).contains(secret))
        XCTAssertFalse(Mirror(reflecting: decoder).children.contains { $0.label == "body" })
        XCTAssertFalse(Mirror(reflecting: connect).children.contains { $0.label == "password" })
        XCTAssertEqual(try decoder.feed(wire.suffix(1)), [packet])
    }
}
