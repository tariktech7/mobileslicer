import Foundation

/// One picture of a video. The units have no start codes and no lengths.
public struct H264Frame: Equatable, Sendable {
    public let units: [[UInt8]]
    public let sequenceSet, pictureSet: [UInt8]
    public let isComplete: Bool
}

/// Puts the pictures of a video together from RTP packets (RFC 3550, RFC 6184).
struct H264Assembler {
    private var units: [[UInt8]] = []
    private var fragment: [UInt8] = []
    private var sequenceSet: [UInt8] = []
    private var pictureSet: [UInt8] = []
    private var timestamp: UInt32?
    private var lastNumber: UInt16?
    /// Later pictures build on a complete one. Before the first there is nothing to show.
    private var needsComplete = true

    init(parameterSets: [[UInt8]] = []) {
        for unit in parameterSets { collect(unit) }
    }

    mutating func add(_ packet: [UInt8]) -> [H264Frame] {
        guard packet.count > 12, packet[0] >> 6 == 2 else { return [] }
        let number = UInt16(packet[2]) << 8 | UInt16(packet[3])
        let time = packet[4..<8].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        var start = 12 + Int(packet[0] & 15) * 4
        if packet[0] & 0x10 != 0 {
            guard packet.count >= start + 4 else { return [] }
            start += 4 + (Int(packet[start + 2]) << 8 | Int(packet[start + 3])) * 4
        }
        let end = packet.count - (packet[0] & 0x20 != 0 ? Int(packet[packet.count - 1]) : 0)
        guard start < end else { return [] }

        var frames: [H264Frame] = []
        if let timestamp, timestamp != time { frames += finish() }
        timestamp = time
        if let lastNumber, number != lastNumber &+ 1 {
            units = []
            fragment = []
            needsComplete = true
        }
        lastNumber = number
        unpack(packet[start..<end])
        if packet[1] & 0x80 != 0 { frames += finish() }
        return frames
    }

    private mutating func unpack(_ payload: ArraySlice<UInt8>) {
        let first = payload.startIndex
        switch payload[first] & 31 {
        case 1...23: collect(Array(payload))
        case 24: // several units in one packet
            var position = first + 1
            while position + 2 <= payload.endIndex {
                let size = Int(payload[position]) << 8 | Int(payload[position + 1])
                position += 2
                guard size > 0, position + size <= payload.endIndex else { return }
                collect(Array(payload[position..<position + size]))
                position += size
            }
        case 28 where payload.count > 2: // one unit in several packets
            let mark = payload[first + 1]
            if mark & 0x80 != 0 { fragment = [payload[first] & 0xE0 | mark & 31] }
            guard !fragment.isEmpty, fragment.count < 10_000_000 else { return }
            fragment += payload[(first + 2)...]
            if mark & 0x40 != 0 {
                collect(fragment)
                fragment = []
            }
        default: break
        }
    }

    private mutating func collect(_ unit: [UInt8]) {
        guard let type = unit.first.map({ $0 & 31 }) else { return }
        switch type {
        case 1...5: units.append(unit)
        case 7: sequenceSet = unit
        case 8: pictureSet = unit
        default: break
        }
    }

    private mutating func finish() -> [H264Frame] {
        defer { units = [] }
        let complete = units.contains { $0[0] & 31 == 5 }
        guard !units.isEmpty, !sequenceSet.isEmpty, !pictureSet.isEmpty, complete || !needsComplete else { return [] }
        needsComplete = false
        return [H264Frame(units: units, sequenceSet: sequenceSet, pictureSet: pictureSet, isComplete: complete)]
    }
}
