import Foundation

public enum MQTTCodec {
    public enum Failure: Error, Equatable, Sendable {
        case malformedPacket
        case unsupportedPacket
        case packetTooLarge
        case truncatedPacket
    }

    public enum QoS: UInt8, Equatable, Sendable {
        case atMostOnce = 0
        case atLeastOnce = 1
        case exactlyOnce = 2
    }

    public struct Subscription: Equatable, Sendable {
        public var filter: String
        public var qos: QoS

        public init(filter: String, qos: QoS = .atMostOnce) {
            self.filter = filter
            self.qos = qos
        }
    }

    public struct Will: Equatable, Sendable {
        public var topic: String
        public var payload: Data
        public var qos: QoS
        public var retain: Bool

        public init(topic: String, payload: Data, qos: QoS = .atMostOnce, retain: Bool = false) {
            self.topic = topic
            self.payload = payload
            self.qos = qos
            self.retain = retain
        }
    }

    public struct Connect: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public var clientID: String
        public var cleanSession: Bool
        public var keepAlive: UInt16
        public var will: Will?
        public var username: String?
        public var password: Data?

        public init(clientID: String, cleanSession: Bool = true, keepAlive: UInt16 = 60,
                    will: Will? = nil, username: String? = nil, password: Data? = nil) {
            self.clientID = clientID
            self.cleanSession = cleanSession
            self.keepAlive = keepAlive
            self.will = will
            self.username = username
            self.password = password
        }

        public var description: String { "MQTT CONNECT" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: [Mirror.Child]()) }
    }

    public enum ConnAckCode: UInt8, Equatable, Sendable {
        case accepted = 0, unacceptableProtocol = 1, identifierRejected = 2
        case serverUnavailable = 3, badCredentials = 4, notAuthorized = 5
    }

    public enum SubAckCode: UInt8, Equatable, Sendable {
        case qos0 = 0, qos1 = 1, qos2 = 2, rejected = 128
    }

    public enum Packet: Equatable, Sendable {
        case connect(Connect)
        case connAck(sessionPresent: Bool, code: ConnAckCode)
        case subscribe(id: UInt16, subscriptions: [Subscription])
        case subAck(id: UInt16, codes: [SubAckCode])
        case publish(topic: String, payload: Data, id: UInt16? = nil, duplicate: Bool = false, retain: Bool = false)
        case pubAck(id: UInt16)
        case pingRequest
        case pingResponse
        case disconnect
    }

    private static let maximumBodySize = 268_435_455

    public static func encode(_ packet: Packet, maximumPacketSize: Int = 1_048_576) throws -> Data {
        guard maximumPacketSize >= 2 else { throw Failure.packetTooLarge }
        let limit = min(maximumPacketSize - 2, maximumBodySize)
        var writer = Writer(limit: limit)
        let header: UInt8
        switch packet {
        case .connect(let connect):
            header = 0x10
            guard (connect.cleanSession || !connect.clientID.isEmpty),
                  connect.password == nil || connect.username != nil else { throw Failure.malformedPacket }
            try writer.string("MQTT")
            try writer.byte(4)
            var flags: UInt8 = connect.cleanSession ? 2 : 0
            if let will = connect.will {
                flags |= 4 | (will.qos.rawValue << 3)
                if will.retain { flags |= 32 }
            }
            if connect.username != nil { flags |= 128 }
            if connect.password != nil { flags |= 64 }
            try writer.byte(flags)
            try writer.word(connect.keepAlive)
            try writer.string(connect.clientID)
            if let will = connect.will {
                try writer.string(validTopic(will.topic, filter: false))
                try writer.binary(will.payload)
            }
            if let username = connect.username { try writer.string(username) }
            if let password = connect.password { try writer.binary(password) }
        case .connAck(let sessionPresent, let code):
            header = 0x20
            guard !sessionPresent || code == .accepted else { throw Failure.malformedPacket }
            try writer.byte(sessionPresent ? 1 : 0)
            try writer.byte(code.rawValue)
        case .subscribe(let id, let subscriptions):
            header = 0x82
            guard !subscriptions.isEmpty else { throw Failure.malformedPacket }
            try writer.identifier(id)
            for subscription in subscriptions {
                try writer.string(validTopic(subscription.filter, filter: true))
                try writer.byte(subscription.qos.rawValue)
            }
        case .subAck(let id, let codes):
            header = 0x90
            guard !codes.isEmpty else { throw Failure.malformedPacket }
            try writer.identifier(id)
            for code in codes { try writer.byte(code.rawValue) }
        case .publish(let topic, let payload, let id, let duplicate, let retain):
            guard !duplicate || id != nil else { throw Failure.malformedPacket }
            header = 0x30 | (retain ? 1 : 0) | (id == nil ? 0 : 2) | (duplicate ? 8 : 0)
            try writer.string(validTopic(topic, filter: false))
            if let id { try writer.identifier(id) }
            try writer.append(payload)
        case .pubAck(let id):
            header = 0x40
            try writer.identifier(id)
        case .pingRequest: header = 0xc0
        case .pingResponse: header = 0xd0
        case .disconnect: header = 0xe0
        }

        var packet = Data([header])
        var length = writer.data.count
        repeat {
            let digit = UInt8(length % 128)
            length /= 128
            packet.append(digit | (length == 0 ? 0 : 128))
        } while length != 0
        guard writer.data.count <= maximumPacketSize - packet.count else { throw Failure.packetTooLarge }
        packet.append(writer.data)
        return packet
    }

    /// Maximum size includes the fixed header. A decoding error discards the partial packet.
    /// After an error the caller should close the MQTT connection.
    public struct Decoder: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        public let maximumPacketSize: Int
        private var header: UInt8?
        private var lengthBytes = 0
        private var remainingLength = 0
        private var hasLength = false
        private var body = Data()

        public init(maximumPacketSize: Int = 1_048_576) {
            self.maximumPacketSize = maximumPacketSize
        }

        public mutating func feed(_ chunk: Data) throws -> [Packet] {
            var packets: [Packet] = []
            var position = chunk.startIndex
            do {
                while position < chunk.endIndex {
                    if header == nil {
                        let byte = chunk[position]
                        try MQTTCodec.validateHeader(byte)
                        guard maximumPacketSize >= 2 else { throw Failure.packetTooLarge }
                        header = byte
                        position += 1
                    } else if !hasLength {
                        let byte = chunk[position]
                        position += 1
                        let digit = Int(byte & 127)
                        remainingLength += digit << (7 * lengthBytes)
                        lengthBytes += 1
                        hasLength = byte & 128 == 0
                        if (!hasLength && lengthBytes == 4) || (hasLength && lengthBytes > 1 && digit == 0) {
                            throw Failure.malformedPacket
                        }
                        let minimumHeaderSize = 1 + lengthBytes + (hasLength ? 0 : 1)
                        guard remainingLength <= maximumPacketSize - minimumHeaderSize else {
                            throw Failure.packetTooLarge
                        }
                    } else {
                        let count = min(remainingLength - body.count, chunk.endIndex - position)
                        body.append(contentsOf: chunk[position..<(position + count)])
                        position += count
                    }
                    if let header, hasLength, body.count == remainingLength {
                        packets.append(try MQTTCodec.decode(header: header, body: body))
                        reset()
                    }
                }
            } catch {
                reset()
                throw error
            }
            return packets
        }

        /// Call at end of stream to detect an incomplete header or body.
        public mutating func finish() throws {
            let incomplete = header != nil
            reset()
            if incomplete { throw Failure.truncatedPacket }
        }

        private mutating func reset() {
            self = Decoder(maximumPacketSize: maximumPacketSize)
        }

        public var description: String { "MQTT decoder" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: [Mirror.Child]()) }
    }

    private static func validateHeader(_ header: UInt8) throws {
        let flags = header & 15
        switch header >> 4 {
        case 0, 15: throw Failure.malformedPacket
        case 1, 2, 4, 9, 12, 13, 14:
            guard flags == 0 else { throw Failure.malformedPacket }
        case 3:
            let qos = (flags >> 1) & 3
            guard qos != 3, qos != 0 || flags & 8 == 0 else { throw Failure.malformedPacket }
            guard qos != 2 else { throw Failure.unsupportedPacket }
        case 8:
            guard flags == 2 else { throw Failure.malformedPacket }
        default: throw Failure.unsupportedPacket
        }
    }

    private static func decode(header: UInt8, body: Data) throws -> Packet {
        var reader = Reader(data: body)
        let packet: Packet
        switch header >> 4 {
        case 1:
            guard try reader.string() == "MQTT", try reader.byte() == 4 else {
                throw Failure.malformedPacket
            }
            let flags = try reader.byte()
            let hasWill = flags & 4 != 0
            let hasUsername = flags & 128 != 0
            let hasPassword = flags & 64 != 0
            guard flags & 1 == 0, hasUsername || !hasPassword,
                  hasWill || flags & 0x38 == 0,
                  let willQoS = QoS(rawValue: (flags >> 3) & 3) else { throw Failure.malformedPacket }
            let cleanSession = flags & 2 != 0
            let keepAlive = try reader.word()
            let clientID = try reader.string()
            guard cleanSession || !clientID.isEmpty else { throw Failure.malformedPacket }
            var will: Will?
            if hasWill {
                let topic = try validTopic(reader.string(), filter: false)
                will = Will(topic: topic, payload: try reader.binary(), qos: willQoS, retain: flags & 32 != 0)
            }
            let username = hasUsername ? try reader.string() : nil
            let password = hasPassword ? try reader.binary() : nil
            packet = .connect(Connect(clientID: clientID, cleanSession: cleanSession, keepAlive: keepAlive,
                                      will: will, username: username, password: password))
        case 2:
            let flags = try reader.byte()
            guard flags <= 1, let code = ConnAckCode(rawValue: try reader.byte()),
                  flags == 0 || code == .accepted else { throw Failure.malformedPacket }
            packet = .connAck(sessionPresent: flags == 1, code: code)
        case 3:
            let topic = try validTopic(reader.string(), filter: false)
            let id = header & 2 == 0 ? nil : try reader.identifier()
            packet = .publish(topic: topic, payload: try reader.read(reader.remaining), id: id,
                              duplicate: header & 8 != 0, retain: header & 1 != 0)
        case 4:
            packet = .pubAck(id: try reader.identifier())
        case 8:
            let id = try reader.identifier()
            var subscriptions: [Subscription] = []
            while reader.remaining > 0 {
                let filter = try validTopic(reader.string(), filter: true)
                guard let qos = QoS(rawValue: try reader.byte()) else { throw Failure.malformedPacket }
                subscriptions.append(Subscription(filter: filter, qos: qos))
            }
            guard !subscriptions.isEmpty else { throw Failure.malformedPacket }
            packet = .subscribe(id: id, subscriptions: subscriptions)
        case 9:
            let id = try reader.identifier()
            var codes: [SubAckCode] = []
            while reader.remaining > 0 {
                guard let code = SubAckCode(rawValue: try reader.byte()) else { throw Failure.malformedPacket }
                codes.append(code)
            }
            guard !codes.isEmpty else { throw Failure.malformedPacket }
            packet = .subAck(id: id, codes: codes)
        case 12: packet = .pingRequest
        case 13: packet = .pingResponse
        case 14: packet = .disconnect
        default: throw Failure.unsupportedPacket
        }
        guard reader.remaining == 0 else { throw Failure.malformedPacket }
        return packet
    }

    private static func validTopic(_ topic: String, filter: Bool) throws -> String {
        guard !topic.isEmpty else { throw Failure.malformedPacket }
        if filter {
            let levels = topic.split(separator: "/", omittingEmptySubsequences: false)
            for (index, level) in levels.enumerated() {
                if level.contains("#"), level != "#" || index != levels.count - 1 {
                    throw Failure.malformedPacket
                }
                if level.contains("+"), level != "+" { throw Failure.malformedPacket }
            }
        } else if topic.contains("#") || topic.contains("+") {
            throw Failure.malformedPacket
        }
        return topic
    }

    private struct Writer {
        let limit: Int
        var data = Data()

        mutating func append(_ bytes: Data) throws {
            guard bytes.count <= limit - data.count else { throw Failure.packetTooLarge }
            data.append(bytes)
        }

        mutating func byte(_ value: UInt8) throws {
            guard data.count < limit else { throw Failure.packetTooLarge }
            data.append(value)
        }

        mutating func word(_ value: UInt16) throws {
            try byte(UInt8(value >> 8))
            try byte(UInt8(truncatingIfNeeded: value))
        }

        mutating func identifier(_ value: UInt16) throws {
            guard value != 0 else { throw Failure.malformedPacket }
            try word(value)
        }

        mutating func binary(_ value: Data) throws {
            guard let length = UInt16(exactly: value.count) else { throw Failure.malformedPacket }
            try word(length)
            try append(value)
        }

        mutating func string(_ value: String) throws {
            guard value.utf8.count <= UInt16.max, !value.utf8.contains(0) else { throw Failure.malformedPacket }
            try binary(Data(value.utf8))
        }
    }

    private struct Reader {
        let data: Data
        var position = 0
        var remaining: Int { data.count - position }

        mutating func read(_ count: Int) throws -> Data {
            guard count <= remaining else { throw Failure.malformedPacket }
            let start = data.startIndex + position
            position += count
            return Data(data[start..<(start + count)])
        }

        mutating func byte() throws -> UInt8 {
            guard remaining > 0 else { throw Failure.malformedPacket }
            let result = data[data.startIndex + position]
            position += 1
            return result
        }

        mutating func word() throws -> UInt16 {
            let high = UInt16(try byte())
            return (high << 8) | UInt16(try byte())
        }

        mutating func identifier() throws -> UInt16 {
            let value = try word()
            guard value != 0 else { throw Failure.malformedPacket }
            return value
        }

        mutating func binary() throws -> Data {
            let length = Int(try word())
            return try read(length)
        }

        mutating func string() throws -> String {
            let bytes = try binary()
            guard !bytes.contains(0), let value = String(data: bytes, encoding: .utf8) else {
                throw Failure.malformedPacket
            }
            return value
        }
    }
}
