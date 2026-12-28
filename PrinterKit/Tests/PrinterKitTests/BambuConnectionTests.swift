import Foundation
import XCTest
@testable import PrinterKit

private actor ApprovalGate {
    private var reply: CheckedContinuation<Bool, Never>?
    var waiting: Bool { reply != nil }

    func ask() async -> Bool {
        await withCheckedContinuation { reply = $0 }
    }

    func accept() {
        reply?.resume(returning: true)
        reply = nil
    }
}

private actor MemoryByteTransport: ByteTransport {
    private var fragments: [Data]
    private var reader: CheckedContinuation<Data?, any Error>?
    private var writer: CheckedContinuation<Void, any Error>?
    private var writes: [Data] = []
    private(set) var closed = false
    private(set) var finishedWriting = false
    private let certificate: PrinterFingerprint?
    private let trust: PrinterCertificateTrust?
    private var suspendAt: Int?

    init(_ fragments: [Data] = [], suspendWrites: Bool = false,
         certificate: PrinterFingerprint? = nil, trust: PrinterCertificateTrust? = nil) {
        self.fragments = fragments
        suspendAt = suspendWrites ? 2 : nil
        self.certificate = certificate
        self.trust = trust
    }

    func open() async throws {
        if let certificate { try await trust?.verify(certificate) }
    }

    func read() async throws -> Data? {
        if !fragments.isEmpty { return fragments.removeFirst() }
        if closed { return nil }
        return try await withCheckedThrowingContinuation { reader = $0 }
    }

    func write(_ data: Data) async throws {
        guard !closed else { throw PrinterConnectionError.unreachable }
        writes.append(data)
        if writes.count == suspendAt {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                writer = continuation
            }
        }
    }

    func finishWriting() { finishedWriting = true }

    func close() {
        closed = true
        reader?.resume(returning: nil)
        reader = nil
        writer?.resume(throwing: PrinterConnectionError.cancelled)
        writer = nil
    }

    func feed(_ fragment: Data) {
        if let reader {
            self.reader = nil
            reader.resume(returning: fragment)
        } else {
            fragments.append(fragment)
        }
    }

    func capturedCommands() throws -> [String] {
        var decoder = MQTTCodec.Decoder()
        return try writes.flatMap { try decoder.feed($0) }.compactMap { packet in
            guard case .publish(_, let data, _, _, _) = packet,
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return nil }
            return json.values.first?["command"] as? String
        }
    }

    func writeCount() -> Int { writes.count }

    func publishedPayloads() throws -> [Data] {
        var decoder = MQTTCodec.Decoder()
        return try writes.flatMap { try decoder.feed($0) }.compactMap { packet in
            guard case .publish(_, let payload, _, _, _) = packet else { return nil }
            return payload
        }
    }

    func report(_ json: String) throws {
        feed(try MQTTCodec.encode(.publish(topic: "device/TEST01/report", payload: Data(json.utf8))))
    }

    func lightCommands() throws -> [String] {
        var decoder = MQTTCodec.Decoder()
        return try writes.flatMap { try decoder.feed($0) }.compactMap { packet in
            guard case .publish(_, let data, _, _, _) = packet,
                  let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let command = envelope["system"] as? [String: Any], command["command"] as? String == "ledctrl",
                  let sequence = command["sequence_id"] as? String, let lamp = command["led_node"] as? String,
                  let mode = command["led_mode"] as? String else { return nil }
            return "\(sequence):\(lamp):\(mode)"
        }
    }
    func isReading() -> Bool { reader != nil }
    func suspendNextWrite() { suspendAt = writes.count + 1 }
    func isWriting() -> Bool { writer != nil }
    func writtenText() -> String { writes.map { String(decoding: $0, as: UTF8.self) }.joined() }
}

private final class TransportQueue: @unchecked Sendable {
    private var transports: [UInt16: [MemoryByteTransport]]
    private let lock = NSLock()

    init(_ transports: [UInt16: [MemoryByteTransport]]) { self.transports = transports }

    func take(_ port: UInt16) -> MemoryByteTransport {
        lock.withLock {
            guard transports[port]?.isEmpty == false else { return MemoryByteTransport() }
            return transports[port]!.removeFirst()
        }
    }
}

final class BambuConnectionTests: XCTestCase, @unchecked Sendable {
    private let h2d = """
    {"print":{"command":"push_status","msg":0,"fun":"8000000000","gcode_state":"RUNNING",
    "nozzle_temp_range":[0,350],"bed_temp_range":[0,115],"bed_temperature_limit":90,
    "bed_temper":57,"bed_target_temper":60,"support_chamber_temp_edit":true,
    "support_chamber_temp_edit_range":[0,65],"spd_lvl":2,"spd_mag":124,
    "lights_report":[{"node":"chamber_light","mode":"off"},{"node":"chamber_light2","mode":"on"}],
    "device":{"extruder":{"info":[{"id":0,"temp":14418134},{"id":1,"temp":15073502}]},
    "ctc":{"info":{"temp":3932201}},"airduct":{"parts":[
    {"id":17,"state":306,"range":6553600},{"id":34,"state":30,"range":5242880},
    {"id":51,"state":0,"range":6553600},{"id":65,"state":100,"range":6553600}]}}}}
    """

    private func checkSetting(_ setting: PrinterSetting, _ expected: String, on printer: BambuConnection,
                              session: MemoryByteTransport, rejection: PrinterConnectionError? = nil) async throws {
        let count = try await session.publishedPayloads().count
        let task = Task { try await printer.set(setting) }
        defer { task.cancel() }
        try await waitUntil { try await session.publishedPayloads().count > count }
        let messages = try await session.publishedPayloads()
        XCTAssertEqual(messages.count, count + 1)
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: messages[count]) as? [String: Any])
        XCTAssertEqual(Set(envelope.keys), ["print"])
        var fields = try XCTUnwrap(envelope["print"] as? [String: Any])
        let sequence = try XCTUnwrap(fields.removeValue(forKey: "sequence_id") as? String)
        XCTAssertEqual(sequence, String(count + 1))
        let actual = fields as NSDictionary
        let wanted = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(expected.utf8)) as? NSDictionary)
        XCTAssertEqual(actual, wanted)
        let name = try XCTUnwrap(fields["command"] as? String)
        let result = rejection == nil ? "success" : "fail"
        let reason = rejection == .authorizationRequired ? "permission denied" : "invalid value"
        try await session.report(#"{"print":{"command":"\#(name)","sequence_id":"\#(sequence)","result":"\#(result)","reason":"\#(reason)"}}"#)
        do {
            try await task.value
            XCTAssertNil(rejection)
        } catch {
            guard let rejection else { throw error }
            XCTAssertEqual(error as? PrinterConnectionError, rejection)
        }
    }

    private func checkBlocked(_ settings: [PrinterSetting], on printer: BambuConnection, session: MemoryByteTransport,
                              expected: PrinterConnectionError = .commandRejected) async throws {
        let count = await session.writeCount()
        for setting in settings {
            do {
                try await printer.set(setting)
                XCTFail("Accepted \(setting)")
            } catch { XCTAssertEqual(error as? PrinterConnectionError, expected, "\(setting)") }
        }
        let after = await session.writeCount()
        XCTAssertEqual(after, count)
    }

    func testOpenH2DIndexedNozzlesChamberAirductAndSpeed() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session]])
        try await printer.connect()
        var stream = await printer.states().makeAsyncIterator()
        _ = await stream.next()
        try await session.report(h2d)
        let live = await stream.next()
        XCTAssertEqual(live?.controls, [.job, .light, .bed, .nozzle, .chamber, .fan, .speed])
        XCTAssertEqual(live?.isLocked, false)
        XCTAssertEqual(live?.bambu?.nozzles[0]?.temperature.target, 220)
        XCTAssertEqual(live?.bambu?.nozzles[1]?.temperature.target, 230)
        XCTAssertEqual(live?.nozzleMaximum, 350)
        XCTAssertEqual(live?.bedMaximum, 115)
        XCTAssertEqual(live?.chamberMaximum, 65)
        XCTAssertEqual(live?.chamber.current, 41)
        XCTAssertEqual(live?.chamber.target, 60)
        XCTAssertEqual(live?.speedChoices, [50, 100, 124, 166])
        XCTAssertEqual(live?.speedPercent, 124)
        XCTAssertEqual(live?.fans, [PrinterFan(id: 1, kind: .part, percent: 50),
                                   PrinterFan(id: 2, kind: .auxiliary, percent: 30),
                                   PrinterFan(id: 3, kind: .chamber, percent: 0)])
        try await checkBlocked([.nozzle(351), .nozzle(190, id: 2), .nozzle(-1), .bed(116), .bed(-1),
                                .chamber(66), .chamber(-1), .fan(90, id: 2), .fan(45, id: 1), .fan(0, id: 4),
                                .fan(-1, id: 1), .fan(110, id: 3), .speed(150)], on: printer, session: session)
        try await checkSetting(.bed(115), #"{"command":"set_bed_temp","temp":115}"#, on: printer, session: session)
        try await checkSetting(.nozzle(350), #"{"command":"set_nozzle_temp","extruder_index":0,"target_temp":350}"#,
                               on: printer, session: session)
        try await checkSetting(.nozzle(0, id: 1), #"{"command":"set_nozzle_temp","extruder_index":1,"target_temp":0}"#,
                               on: printer, session: session)
        try await checkSetting(.chamber(65), #"{"command":"set_ctt","ctt_val":65}"#, on: printer, session: session)
        try await checkSetting(.fan(80, id: 2), #"{"command":"set_fan","fan_index":2,"speed":80}"#,
                               on: printer, session: session)
        for (index, percent) in [50, 100, 124, 166].enumerated() {
            try await checkSetting(.speed(percent), #"{"command":"print_speed","param":"\#(index + 1)"}"#,
                                   on: printer, session: session)
        }
        try await session.report(#"{"print":{"command":"push_status","msg":1,"spd_lvl":4,"device":{"airduct":{"parts":[{"id":34,"state":80}]}}}}"#)
        let delta = await stream.next()
        XCTAssertEqual(delta?.fans.map(\.percent), [50, 80, 0])
        XCTAssertEqual(delta?.fanMaximums[2], 80)
        XCTAssertEqual(delta?.speedPercent, 166)
        XCTAssertEqual(delta?.controls, live?.controls)
        try await checkBlocked([.fan(90, id: 2)], on: printer, session: session)
        await printer.disconnect()
    }

    func testLegacyPrinterWithoutFunUsesOnlyReportedHardwareAndFixedGCodes() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session]])
        try await printer.connect()
        var stream = await printer.states().makeAsyncIterator()
        _ = await stream.next()
        try await session.report(#"{"print":{"command":"push_status","msg":1,"nozzle_temper":21,"bed_temper":20,"spd_lvl":1}}"#)
        let incomplete = await stream.next()
        XCTAssertEqual(incomplete?.controls, [])
        try await checkBlocked([.bed(60), .nozzle(200), .speed(50)], on: printer, session: session)
        try await session.report(#"{"print":{"command":"push_status","gcode_state":"IDLE","nozzle_temper":25,"bed_temper":23,"chamber_temper":29,"bed_temperature_limit":100,"cooling_fan_speed":"15","big_fan1_speed":6,"big_fan2_speed":"0","spd_lvl":1}}"#)
        let legacy = await stream.next()
        XCTAssertNil(legacy?.bambu?.requiresSignedCommands)
        XCTAssertEqual(legacy?.controls, [.job, .bed, .nozzle, .fan, .speed])
        XCTAssertEqual(legacy?.fans.map(\.percent), [100, 40, 0])
        XCTAssertEqual(legacy?.speedPercent, 50)
        XCTAssertEqual(legacy?.bedMaximum, 100)
        XCTAssertNil(legacy?.nozzleMaximum)
        try await checkBlocked([.light(true), .chamber(45), .nozzle(301), .nozzle(220, id: 1), .bed(101),
                                .fan(50, id: 0), .fan(50, id: 4), .speed(101)], on: printer, session: session)
        try await checkSetting(.bed(60), #"{"command":"gcode_line","param":"M140 S60\n"}"#, on: printer, session: session)
        try await checkSetting(.nozzle(220), #"{"command":"gcode_line","param":"M104 S220\n"}"#, on: printer, session: session)
        try await checkSetting(.fan(100, id: 1), #"{"command":"gcode_line","param":"M106 P1 S255\n"}"#, on: printer, session: session)
        try await checkSetting(.fan(50, id: 2), #"{"command":"gcode_line","param":"M106 P2 S127\n"}"#, on: printer, session: session)
        try await checkSetting(.fan(0, id: 3), #"{"command":"gcode_line","param":"M106 P3 S0\n"}"#, on: printer, session: session)
        try await session.report(#"{"print":{"command":"push_status","fan_gear":16744499,"cooling_fan_speed":0}}"#)
        let packed = await stream.next()
        XCTAssertEqual(packed?.fans.map(\.percent), [20, 50, 100])
        await printer.disconnect()
    }

    func testLowReportedLimitsArePreservedForTheDeckAndCommands() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session]])
        try await printer.connect()
        var stream = await printer.states().makeAsyncIterator()
        _ = await stream.next()
        try await session.report("""
        {"print":{"command":"push_status","msg":0,"nozzle_temper":25,"nozzle_temp_range":[0,80],
        "bed_temper":22,"bed_temp_range":[0,40],"support_chamber_temp_edit":true,"chamber_temper":20,
        "support_chamber_temp_edit_range":[0,25],"device":{"airduct":{"parts":[{"id":17,"state":10,"range":1966080}]}}}}
        """)
        let live = await stream.next()
        XCTAssertEqual(live?.nozzleLimit(forTool: 0), 80)
        XCTAssertEqual(live?.bedMaximum, 40)
        XCTAssertEqual(live?.chamberMaximum, 25)
        XCTAssertEqual(live?.fanMaximums[1], 30)
        try await checkBlocked([.nozzle(81), .bed(41), .chamber(26), .fan(40, id: 1)], on: printer, session: session)
        await printer.disconnect()
    }

    func testFreshBaselineDropsOldControlsAndRespectsZeroAndFallbackLimits() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session]])
        try await printer.connect()
        var stream = await printer.states().makeAsyncIterator()
        _ = await stream.next()
        try await session.report(h2d)
        let original = await stream.next()
        XCTAssertEqual(original?.fans.count, 3)
        try await session.report(#"{"print":{"command":"push_status","msg":0,"nozzle_temper":30,"bed_temper":20,"nozzle_temp_range":[0,0],"support_chamber_temp_edit":true,"chamber_temper":25}}"#)
        let fresh = await stream.next()
        XCTAssertEqual(fresh?.controls, [.job, .bed, .nozzle, .chamber])
        XCTAssertNil(fresh?.light)
        XCTAssertEqual(fresh?.fans, [])
        XCTAssertEqual(fresh?.nozzleMaximum, 0)
        XCTAssertNil(fresh?.bedMaximum)
        XCTAssertNil(fresh?.chamberMaximum)
        try await checkBlocked([.nozzle(1), .bed(121), .chamber(61), .light(true), .fan(20, id: 1), .speed(100)],
                               on: printer, session: session)
        try await checkSetting(.chamber(60), #"{"command":"set_ctt","ctt_val":60}"#, on: printer, session: session)
        await printer.disconnect()
    }

    func testLockedH2DModeChangesAndPrinterRejections() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session]])
        try await printer.connect()
        var stream = await printer.states().makeAsyncIterator()
        _ = await stream.next()
        try await session.report(h2d.replacingOccurrences(of: "8000000000", with: "8020000000"))
        let locked = await stream.next()
        XCTAssertEqual(locked?.isLocked, true)
        XCTAssertEqual(locked?.controls, [.light])
        XCTAssertEqual(locked?.fans.count, 3)
        let settings: [PrinterSetting] = [.bed(60), .nozzle(220, id: 1), .fan(50, id: 1), .speed(100), .chamber(45)]
        try await checkBlocked(settings, on: printer, session: session, expected: .authorizationRequired)
        try await session.report(#"{"print":{"command":"push_status","msg":1,"fun":"8000000000"}}"#)
        let open = await stream.next()
        XCTAssertEqual(open?.isLocked, false)
        XCTAssertEqual(open?.controls, [.light, .job, .nozzle, .bed, .chamber, .fan, .speed])
        try await checkSetting(.bed(60), #"{"command":"set_bed_temp","temp":60}"#, on: printer,
                               session: session, rejection: .commandRejected)
        try await checkSetting(.chamber(0), #"{"command":"set_ctt","ctt_val":0}"#, on: printer,
                               session: session, rejection: .authorizationRequired)
        try await session.report(#"{"print":{"command":"push_status","msg":1,"support_chamber_temp_edit":false}}"#)
        let noChamber = await stream.next()
        XCTAssertEqual(noChamber?.controls.contains(.chamber), false)
        try await checkBlocked([.chamber(45)], on: printer, session: session)
        try await session.report(#"{"print":{"command":"push_status","msg":1,"fun":"8020000000"}}"#)
        let relocked = await stream.next()
        XCTAssertEqual(relocked?.controls, [.light])
        XCTAssertEqual(relocked?.isLocked, true)
        try await checkBlocked(settings, on: printer, session: session, expected: .authorizationRequired)
        await printer.disconnect()
    }

    func testReconnectRequiresNewReportBeforePublishingTelemetry() async throws {
        let first = try mqtt()
        let second = try mqtt()
        let printer = makePrinter([8883: [first, second]])
        try await printer.connect()
        try await first.feed(MQTTCodec.encode(.publish(
            topic: "device/TEST01/report", payload: Data(#"{"print":{"command":"push_status","mc_percent":37,"fun":"20000000"}}"#.utf8)
        )))
        try await waitUntil {
            var snapshots = await printer.states().makeAsyncIterator()
            return await snapshots.next()?.progressPercent == 37
        }
        await first.close()
        try await waitUntil { await second.isReading() }
        var snapshots = await printer.states().makeAsyncIterator()
        let connected = await snapshots.next()
        XCTAssertEqual(connected?.link, .connected)
        XCTAssertNil(connected?.bambu)
        XCTAssertNil(connected?.progressPercent)
        try await second.feed(MQTTCodec.encode(.publish(
            topic: "device/TEST01/report", payload: Data(#"{"print":{"command":"push_status","bed_temper":49}}"#.utf8)
        )))
        try await waitUntil {
            var updates = await printer.states().makeAsyncIterator()
            return await updates.next()?.bed.current == 49
        }
        var updates = await printer.states().makeAsyncIterator()
        let fresh = await updates.next()
        XCTAssertNil(fresh?.progressPercent)
        XCTAssertEqual(fresh?.bambu?.requiresSignedCommands, true)
        await printer.disconnect()
    }

    func testSignedH2DLampsUseSeparateConfirmationsAndKeepPartialReports() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session]])
        try await printer.connect()
        try await session.report(#"{"print":{"command":"push_status","fun":"20000000","layer_num":8,"total_layer_num":"96","lights_report":[{"node":"chamber_light","mode":"off"},{"node":"chamber_light2","mode":"on"},{"node":"chamber_light3","mode":"on"}]}}"#)
        try await waitUntil {
            var stream = await printer.states().makeAsyncIterator()
            return await stream.next()?.light == true
        }
        var stream = await printer.states().makeAsyncIterator()
        let snapshot = await stream.next()
        XCTAssertEqual(snapshot?.controls, [.light])
        XCTAssertEqual(snapshot?.currentLayer, 8)
        XCTAssertEqual(snapshot?.totalLayers, 96)
        XCTAssertEqual(snapshot?.fans, [])
        XCTAssertNil(snapshot?.speedPercent)
        let connection: any PrinterConnection = printer
        let change = Task { try await connection.set(.light(false)) }
        defer { change.cancel() }
        try await waitUntil { try await session.lightCommands().count == 2 }
        let commands = try await session.lightCommands()
        XCTAssertEqual(commands, ["2:chamber_light:off", "3:chamber_light2:off"])
        try await session.report(#"{"system":{"command":"ledctrl","sequence_id":"2","result":"success"}}"#)
        try await session.report(#"{"print":{"command":"push_status","lights_report":[{"node":"chamber_light2","mode":"off"}]}}"#)
        try await change.value
        let off = await stream.next()
        XCTAssertEqual(off?.light, false)
        XCTAssertEqual(off?.controls, [.light])
        try await session.report(#"{"print":{"command":"push_status","fun":"0"}}"#)
        let unsigned = await stream.next()
        XCTAssertEqual(unsigned?.controls, [.light, .job])
        await printer.disconnect()
        let disconnected = await stream.next()
        XCTAssertEqual(disconnected?.controls, [])
    }

    func testLightRejectsWrongConfirmationAndPropagatesDenial() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session]])
        try await printer.connect()
        try await session.report(#"{"print":{"command":"push_status","lights_report":[{"node":"chamber_light2","mode":"off"}]}}"#)
        try await waitUntil {
            var stream = await printer.states().makeAsyncIterator()
            return await stream.next()?.controls == [.light]
        }
        for (sequence, reason, expected) in [(2, "permission denied", PrinterConnectionError.authorizationRequired),
                                             (3, "invalid mode", .commandRejected)] {
            let change = Task { try await printer.set(.light(true)) }
            defer { change.cancel() }
            try await waitUntil { try await session.lightCommands().count == sequence - 1 }
            try await session.report(#"{"system":{"command":"ledctrl","sequence_id":99,"result":"success"}}"#)
            try await session.report(#"{"print":{"command":"push_status","lights_report":[{"node":"chamber_light2","mode":"off"}]}}"#)
            try await session.report(#"{"system":{"command":"ledctrl","sequence_id":\#(sequence),"result":"fail","reason":"\#(reason)"}}"#)
            do {
                try await change.value
                XCTFail("Ignored rejection")
            } catch { XCTAssertEqual(error as? PrinterConnectionError, expected) }
        }
        let commands = try await session.lightCommands()
        XCTAssertEqual(commands, ["2:chamber_light2:on", "3:chamber_light2:on"])
        await printer.disconnect()
    }

    func testBambuWithoutLampRejectsUnsupportedSettingsAndClearsControlsOnReconnect() async throws {
        let first = try mqtt()
        let second = try mqtt()
        let printer = makePrinter([8883: [first, second]])
        try await printer.connect()
        var stream = await printer.states().makeAsyncIterator()
        let initial = await stream.next()
        XCTAssertEqual(initial?.controls, [])
        try await first.report(#"{"print":{"command":"push_status","fun":"0","lights_report":[{"node":"other_light","mode":"on"}]}}"#)
        let snapshot = await stream.next()
        XCTAssertEqual(snapshot?.controls, [.job])
        XCTAssertNil(snapshot?.light)
        for setting in [PrinterSetting.light(true), .fan(50), .speed(120), .nozzle(200), .bed(50)] {
            do {
                try await printer.set(setting)
                XCTFail("Unsupported setting")
            } catch { XCTAssertEqual(error as? PrinterConnectionError, .commandRejected) }
        }
        let sent = try await first.capturedCommands()
        XCTAssertEqual(sent, ["pushall"])
        await first.close()
        let next = await stream.next()
        XCTAssertEqual(next?.controls, [])
        try await waitUntil { await second.isReading() }
        try await second.report(#"{"print":{"command":"push_status","bed_temper":30}}"#)
        try await waitUntil {
            var snapshots = await printer.states().makeAsyncIterator()
            return await snapshots.next()?.bed.current == 30
        }
        var updates = await printer.states().makeAsyncIterator()
        let fresh = await updates.next()
        XCTAssertEqual(fresh?.controls, [])
        XCTAssertNil(fresh?.bambu?.requiresSignedCommands)
        await printer.disconnect()
    }

    func testOneLampReportCannotConfirmBothAndRemainingLampCanReject() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session]])
        try await printer.connect()
        try await session.report(#"{"print":{"command":"push_status","fun":"20000000","lights_report":[{"node":"chamber_light","mode":"flashing"},{"node":"chamber_light2","mode":"on"}]}}"#)
        try await waitUntil {
            var snapshots = await printer.states().makeAsyncIterator()
            return await snapshots.next()?.light == true
        }
        let change = Task { try await printer.set(.light(false)) }
        defer { change.cancel() }
        try await waitUntil { try await session.lightCommands().count == 2 }
        try await session.report(#"{"print":{"command":"push_status","lights_report":[{"node":"chamber_light","mode":"off"}]}}"#)
        try await session.report(#"{"system":{"command":"ledctrl","sequence_id":"3","result":"fail","reason":"permission denied"}}"#)
        do {
            try await change.value
            XCTFail("Missing confirmation for the second lamp")
        } catch { XCTAssertEqual(error as? PrinterConnectionError, .authorizationRequired) }
        var snapshots = await printer.states().makeAsyncIterator()
        let state = await snapshots.next()
        XCTAssertEqual(state?.light, true)
        await printer.disconnect()
    }

    func testUnsignedJobCommandsAfterExplicitPermission() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session]])
        try await printer.connect()
        try await session.report(#"{"print":{"command":"push_status","fun":"0"}}"#)
        try await waitUntil {
            var snapshots = await printer.states().makeAsyncIterator()
            return await snapshots.next()?.controls == [.job]
        }
        for (index, action) in ["pause", "resume", "stop"].enumerated() {
            let task = Task {
                switch action {
                case "pause": try await printer.pause()
                case "resume": try await printer.resume()
                default: try await printer.stop()
                }
            }
            defer { task.cancel() }
            try await waitUntil { try await session.capturedCommands().last == action }
            try await session.report(#"{"print":{"command":"\#(action)","sequence_id":"\#(index + 2)","result":"success"}}"#)
            try await task.value
        }
        await printer.disconnect()
    }

    func testSignatureRequirementBlocksJobCommandsButAllowsUpload() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session], 990: [ftpControl(complete: true)], 50010: [MemoryByteTransport()]])
        try await withFixture { file in
            try await printer.connect()
            let report = Data(#"{"print":{"command":"push_status","fun":"20000000"}}"#.utf8)
            try await session.feed(MQTTCodec.encode(.publish(topic: "device/TEST01/report", payload: report)))
            try await waitUntil {
                var states = await printer.states().makeAsyncIterator()
                return await states.next()?.bambu?.requiresSignedCommands == true
            }
            let upload = try await printer.upload(file: file, progress: { _ in })
            let commands: [@Sendable () async throws -> Void] = [
                { try await printer.start(.init(upload: upload)) },
                { try await printer.pause() },
                { try await printer.resume() },
                { try await printer.stop() },
            ]
            for command in commands {
                do {
                    try await command()
                    XCTFail("Unsigned control command was accepted")
                } catch { XCTAssertEqual(error as? PrinterConnectionError, .authorizationRequired) }
            }
            let sent = try await session.capturedCommands()
            XCTAssertEqual(sent, ["pushall"])
            await printer.disconnect()
        }
    }

    func test426UsesSizeOnExistingConnectionAndRequiresExactMatch() async throws {
        for size in [70_000, 69_999] {
            let control = ftpControl(complete: false, tail: "426 Transfer closed\r\n213 \(size)\r\n")
            let printer = makePrinter([8883: [try mqtt()], 990: [control], 50010: [MemoryByteTransport()]])
            try await withFixture { file in
                try await printer.connect()
                do {
                    let upload = try await printer.upload(file: file, progress: { _ in })
                    XCTAssertEqual(size, 70_000)
                    XCTAssertEqual(upload.path, file.lastPathComponent)
                } catch {
                    XCTAssertEqual(size, 69_999)
                    XCTAssertEqual(error as? PrinterConnectionError, .uploadNotConfirmed)
                }
                let wire = await control.writtenText()
                XCTAssertTrue(wire.contains("STOR example.gcode.3mf\r\nSIZE example.gcode.3mf\r\n"))
                await printer.disconnect()
            }
        }
    }

    func testCompletionUses90SecondBudgetAndTimeoutReauthenticatesForSizeOnly() async throws {
        let original = ftpControl(complete: false)
        let recovery = ftpLogin(tail: "213 70000\r\n")
        let queue = TransportQueue([990: [original, recovery], 50010: [MemoryByteTransport()]])
        var uploader = FTPSUploader(host: "printer.invalid", accessCode: "invented",
                                    trust: PrinterCertificateTrust { _ in true },
                                    makeFactory: { { _, port, _ in queue.take(port) } })
        XCTAssertEqual(uploader.completionTimeout, 90)
        uploader.completionTimeout = 0
        try await withFixture { file in
            let path = try await uploader.upload(file: file, name: file.lastPathComponent, progress: { _ in })
            XCTAssertEqual(path, file.lastPathComponent)
        }
        let wire = await recovery.writtenText()
        XCTAssertTrue(wire.hasPrefix("USER bblp\r\n"))
        XCTAssertTrue(wire.hasSuffix("TYPE I\r\nSIZE example.gcode.3mf\r\n"))
        XCTAssertFalse(wire.contains("STOR"))
    }

    func test426ReauthenticatesIfSizeConnectionIsClosed() async throws {
        let control = ftpControl(complete: false, tail: "426 Transfer closed\r\n421 Closing\r\n")
        let recovery = ftpLogin(tail: "213 70000\r\n")
        let printer = makePrinter([8883: [try mqtt()], 990: [control, recovery], 50010: [MemoryByteTransport()]])
        try await withFixture { file in
            try await printer.connect()
            let receipt = try await printer.upload(file: file, progress: { _ in })
            XCTAssertEqual(receipt.path, file.lastPathComponent)
            await printer.disconnect()
        }
        let wire = await recovery.writtenText()
        XCTAssertTrue(wire.hasSuffix("TYPE I\r\nSIZE example.gcode.3mf\r\n"))
        XCTAssertFalse(wire.contains("STOR"))
    }

    func test426CannotVerifyAnUploadWhenThePreflightSizeWasUnavailable() async throws {
        let control = ftpControl(complete: false, sizeProbe: "502 SIZE unavailable\r\n",
                                 tail: "426 Transfer closed\r\n213 70000\r\n")
        let printer = makePrinter([8883: [try mqtt()], 990: [control], 50010: [MemoryByteTransport()]])
        try await withFixture { file in
            try await printer.connect()
            do {
                _ = try await printer.upload(file: file, progress: { _ in })
                XCTFail("Post-transfer size alone confirmed a possibly pre-existing file")
            } catch { XCTAssertEqual(error as? PrinterConnectionError, .uploadNotConfirmed) }
            let wire = await control.writtenText()
            XCTAssertEqual(wire.components(separatedBy: "SIZE ").count, 2)
            await printer.disconnect()
        }
    }

    func testSameNameAndSizeUsesNewPathForTransferAndConfirmation() async throws {
        let control = ftpControl(complete: false, sizeProbe: "213 70000\r\n550 Not found\r\n",
                                 tail: "426 Transfer closed\r\n213 70000\r\n")
        let printer = makePrinter([8883: [try mqtt()], 990: [control], 50010: [MemoryByteTransport()]])
        try await withFixture { file in
            try await printer.connect()
            let receipt = try await printer.upload(file: file, progress: { _ in })
            XCTAssertEqual(receipt.path, "example 2.gcode.3mf")
            let wire = await control.writtenText()
            XCTAssertTrue(wire.contains("SIZE example.gcode.3mf\r\nSIZE \(receipt.path)\r\n"))
            XCTAssertTrue(wire.contains("STOR \(receipt.path)\r\nSIZE \(receipt.path)\r\n"))
            await printer.disconnect()
        }
    }

    func testNeverReplacesAnotherFileWithTheSameName() async throws {
        let control = ftpControl(complete: true, sizeProbe: "213 12\r\n213 999\r\n550 Not found\r\n")
        let printer = makePrinter([8883: [try mqtt()], 990: [control], 50010: [MemoryByteTransport()]])
        try await withFixture { file in
            try await printer.connect()
            let receipt = try await printer.upload(file: file, progress: { _ in })
            XCTAssertEqual(receipt.path, "example 3.gcode.3mf")
            let wire = await control.writtenText()
            XCTAssertFalse(wire.contains("STOR example.gcode.3mf"))
            XCTAssertFalse(wire.contains("STOR example 2.gcode.3mf"))
            await printer.disconnect()
        }
    }

    func testUploadingSameSourceAgainExpiresReceiptWithGeneratedRemoteName() async throws {
        let session = try mqtt()
        let first = ftpControl(complete: true, sizeProbe: "213 70000\r\n550 Not found\r\n")
        let printer = makePrinter([8883: [session], 990: [first, ftpControl(complete: true)],
                                   50010: [MemoryByteTransport(), MemoryByteTransport()]])
        try await withFixture { file in
            try await printer.connect()
            let original = try await printer.upload(file: file, progress: { _ in })
            XCTAssertNotEqual(original.path, file.lastPathComponent)
            let replacement = try await printer.upload(file: file, progress: { _ in })
            XCTAssertNotEqual(original.path, replacement.path)
            await assertExpired(original, on: printer)
            let commands = try await session.capturedCommands()
            XCTAssertEqual(commands, ["pushall"])
            await printer.disconnect()
        }
    }

    func testCancellationWhileWaitingFor226NeverChecksSizeOrReturnsReceipt() async throws {
        let control = ftpControl(complete: false)
        let recovery = ftpLogin(tail: "213 70000\r\n")
        let data = MemoryByteTransport()
        let printer = makePrinter([8883: [try mqtt()], 990: [control, recovery], 50010: [data]])
        try await withFixture { file in
            try await printer.connect()
            let upload = Task { try await printer.upload(file: file, progress: { _ in }) }
            defer { upload.cancel() }
            try await waitUntil {
                guard await data.finishedWriting else { return false }
                return await control.isReading()
            }
            await printer.cancelUpload()
            do {
                _ = try await upload.value
                XCTFail("Cancelled transfer returned a receipt")
            } catch { XCTAssertEqual(error as? PrinterConnectionError, .cancelled) }
            let wire = await control.writtenText()
            let recoveryWrites = await recovery.writeCount()
            XCTAssertEqual(wire.components(separatedBy: "SIZE ").count, 2)
            XCTAssertEqual(recoveryWrites, 0)
            await printer.disconnect()
        }
    }

    func testSTOR553ReportsMissingStorage() async throws {
        let control = ftpControl(complete: false, sendOpening: false, tail: "553 Cannot create file\r\n")
        let printer = makePrinter([8883: [try mqtt()], 990: [control], 50010: [MemoryByteTransport()]])
        try await withFixture { file in
            try await printer.connect()
            do {
                _ = try await printer.upload(file: file, progress: { _ in })
                XCTFail("Expected missing storage")
            } catch {
                XCTAssertEqual(error as? PrinterConnectionError, .storageUnavailable)
                XCTAssertEqual(error.localizedDescription,
                               "No usable storage. Is there a USB drive or memory card in the printer?")
            }
            await printer.disconnect()
        }
    }

    private func answerStartProbe(_ session: MemoryByteTransport, state: String = "IDLE", blockStart: Bool = false) async throws {
        try await waitUntil { try await session.capturedCommands().filter { $0 == "pushall" }.count == 2 }
        if blockStart { await session.suspendNextWrite() }
        try await session.report(#"{"print":{"command":"push_status","msg":0,"gcode_state":"\#(state)"}}"#)
    }

    func testStartRequiresFreshJobStateNotCachedIdleOrTemperatureDelta() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session], 990: [ftpControl(complete: true)], 50010: [MemoryByteTransport()]])
        try await withFixture { file in
            try await printer.connect()
            var states = await printer.states().makeAsyncIterator()
            _ = await states.next()
            try await session.report(#"{"print":{"command":"push_status","msg":0,"gcode_state":"IDLE"}}"#)
            _ = await states.next()
            let upload = try await printer.upload(file: file) { _ in }
            let start = Task { try await printer.start(.init(upload: upload)) }
            defer { start.cancel() }
            try await waitUntil { try await session.capturedCommands().count == 2 }
            try await session.report(#"{"print":{"command":"push_status","msg":1,"nozzle_temper":32}}"#)
            _ = await states.next()
            try await answerStartProbe(session, state: "RUNNING")
            do {
                try await start.value
                XCTFail("Started over a busy printer")
            } catch { XCTAssertEqual(error as? PrinterConnectionError, .printerBusy) }
            let commands = try await session.capturedCommands()
            XCTAssertEqual(commands, ["pushall", "pushall"])
            await printer.disconnect()
        }
    }

    func testCancellingStartInterruptsBlockedMQTTWrite() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session], 990: [ftpControl(complete: true)], 50010: [MemoryByteTransport()]])
        try await withFixture { file in
            try await printer.connect()
            let upload = try await printer.upload(file: file, progress: { _ in })
            let start = Task { try await printer.start(.init(upload: upload)) }
            defer { start.cancel() }
            try await answerStartProbe(session, blockStart: true)
            try await waitUntil { await session.isWriting() }
            start.cancel()
            do {
                try await start.value
                XCTFail("Cancelled write reported success")
            } catch { XCTAssertEqual(error as? PrinterConnectionError, .printStartUnconfirmed) }
            try await waitUntil { await session.closed }
            let writing = await session.isWriting()
            XCTAssertFalse(writing)
            await printer.disconnect()
        }
    }

    func testDisconnectDuringConnectCancelsTheOutstandingRead() async throws {
        let connecting = MemoryByteTransport()
        let printer = makePrinter([8883: [connecting, try mqtt()]])
        let connect = Task { try await printer.connect() }
        try await waitUntil { await connecting.isReading() }
        await printer.disconnect()
        try await printer.connect()
        do {
            try await connect.value
            XCTFail("Disconnected handshake succeeded")
        } catch { XCTAssertEqual(error as? PrinterConnectionError, .cancelled) }
        var updates = await printer.states().makeAsyncIterator()
        let latest = await updates.next()
        XCTAssertEqual(latest?.link, .connected)
        await printer.disconnect()
    }

    func testDisconnectDuringApprovalDiscardsLateAnswerBeforeSendingCredentials() async throws {
        let gate = ApprovalGate()
        let trust = PrinterCertificateTrust { _ in await gate.ask() }
        let fingerprint = try XCTUnwrap(PrinterFingerprint(sha256: Data(repeating: 7, count: 32)))
        let session = MemoryByteTransport(certificate: fingerprint, trust: trust)
        let printer = BambuConnection(host: "printer.invalid", serial: "TEST01", accessCode: "invented",
                                      trust: trust, transport: { _, _, _ in session })
        let connect = Task { try await printer.connect() }
        try await waitUntil { await gate.waiting }
        await printer.disconnect()
        await gate.accept()
        do {
            try await connect.value
            XCTFail("Late approval opened a closed connection")
        } catch { XCTAssertEqual(error as? PrinterConnectionError, .cancelled) }
        let pin = await trust.fingerprint
        let count = await session.writeCount()
        XCTAssertNil(pin)
        XCTAssertEqual(count, 0)
    }

    func testAbandoningConnectionReleasesMonitorAndClosesTransport() async throws {
        let session = try mqtt()
        var printer: BambuConnection? = makePrinter([8883: [session]])
        try await printer?.connect()
        try await waitUntil { await session.isReading() }
        printer = nil
        try await waitUntil { await session.closed }
    }

    func testInternalFTPSDescriptionRedactsCredentials() {
        let uploader = FTPSUploader(host: "printer.invalid", accessCode: "invented",
                                    trust: PrinterCertificateTrust { _ in false },
                                    makeFactory: { { _, _, _ in MemoryByteTransport() } })
        XCTAssertFalse(String(describing: uploader).contains("invented"))
        XCTAssertFalse(String(reflecting: uploader).contains("invented"))
        XCTAssertTrue(Mirror(reflecting: uploader).children.isEmpty)
    }

    func testBambuReceiptCannotStartTwiceEvenAfterSuccessfulReply() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session], 990: [ftpControl(complete: true)], 50010: [MemoryByteTransport()]])
        try await withFixture { file in
            try await printer.connect()
            let upload = try await printer.upload(file: file, progress: { _ in })
            let start = Task { try await printer.start(.init(upload: upload)) }
            defer { start.cancel() }
            try await answerStartProbe(session)
            try await waitUntil { try await session.capturedCommands().contains("project_file") }
            let reply = Data(#"{"print":{"command":"project_file","sequence_id":"3","result":"SUCCESS"}}"#.utf8)
            try await session.feed(MQTTCodec.encode(.publish(topic: "device/TEST01/report", payload: reply)))
            try await start.value
            await assertExpired(upload, on: printer)
            await printer.disconnect()
        }
    }

    func testInterruptedCaseVariantUploadInvalidatesOldSDCardFile() async throws {
        let session = try mqtt()
        let replacement = MemoryByteTransport(suspendWrites: true)
        let printer = makePrinter([8883: [session], 990: [ftpControl(complete: true), ftpControl(complete: false)],
                                   50010: [MemoryByteTransport(), replacement]])
        try await withFixture { file in
            try await printer.connect()
            let receipt = try await printer.upload(file: file, progress: { _ in })
            let folder = file.deletingLastPathComponent().appendingPathComponent("replacement")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let other = folder.appendingPathComponent(file.lastPathComponent.uppercased())
            try Data(repeating: 66, count: 70_000).write(to: other)
            let upload = Task { try await printer.upload(file: other, progress: { _ in }) }
            defer { upload.cancel() }
            try await waitUntil { await replacement.writeCount() == 2 }
            await printer.cancelUpload()
            do {
                _ = try await upload.value
                XCTFail("Expected upload cancellation")
            } catch { XCTAssertEqual(error as? PrinterConnectionError, .cancelled) }
            await assertExpired(receipt, on: printer)
            await printer.disconnect()
        }
    }

    func testMQTTLossCancelsFTPSUploadBeforeReconnect() async throws {
        let session = try mqtt()
        let data = MemoryByteTransport(suspendWrites: true)
        let control = ftpControl(complete: false)
        let printer = makePrinter([8883: [session, try mqtt()], 990: [control], 50010: [data]])
        try await withFixture { file in
            try await printer.connect()
            let upload = Task { try await printer.upload(file: file, progress: { _ in }) }
            defer { upload.cancel() }
            try await waitUntil { await data.isWriting() }
            await session.close()
            try await waitUntil { await data.closed }
            do {
                _ = try await upload.value
                XCTFail("Upload survived MQTT connection loss")
            } catch { XCTAssertEqual(error as? PrinterConnectionError, .cancelled) }
            let closed = await control.closed
            XCTAssertTrue(closed)
            await printer.disconnect()
        }
    }

    func testReconnectInvalidatesUnusedReceipt() async throws {
        let first = try mqtt()
        let second = try mqtt()
        let printer = makePrinter([8883: [first, second], 990: [ftpControl(complete: true)], 50010: [MemoryByteTransport()]])
        try await withFixture { file in
            try await printer.connect()
            let receipt = try await printer.upload(file: file, progress: { _ in })
            await first.close()
            try await waitUntil {
                guard try await second.capturedCommands().contains("pushall") else { return false }
                var states = await printer.states().makeAsyncIterator()
                return await states.next()?.link == .connected
            }
            await assertExpired(receipt, on: printer)
            await printer.disconnect()
        }
    }

    private func assertExpired(_ receipt: PrinterUpload, on printer: BambuConnection) async {
        do {
            try await printer.start(.init(upload: receipt))
            XCTFail("Reused an expired receipt")
        } catch { XCTAssertEqual(error as? PrinterConnectionError, .uploadNotConfirmed) }
    }

    func testConnectSubscribesRequestsFullStatusAndEmitsReport() async throws {
        let session = try mqtt()
        let printer = makePrinter([8883: [session]])
        try await printer.connect()
        let commands = try await session.capturedCommands()
        XCTAssertEqual(commands, ["pushall"])
        var states = await printer.states().makeAsyncIterator()
        let connected = await states.next()
        XCTAssertEqual(connected?.link, .connected)
        try await session.feed(MQTTCodec.encode(.publish(
            topic: "device/TEST01/report", payload: Data(#"{"print":{"command":"push_status","mc_percent":"31"}}"#.utf8)
        )))
        try await waitUntil {
            var stream = await printer.states().makeAsyncIterator()
            let update = await stream.next()
            return update?.progressPercent == 31
        }
        await printer.disconnect()
        let closed = await session.closed
        XCTAssertTrue(closed)
    }

    func testWrongCodeIsReportedWithoutRetry() async throws {
        let denied = try mqtt(result: .badCredentials)
        let printer = makePrinter([8883: [denied]])
        do {
            try await printer.connect()
            XCTFail("Expected invalid credentials")
        } catch {
            XCTAssertEqual(error as? PrinterConnectionError, .invalidAccessCode)
        }
        let count = await denied.writeCount()
        XCTAssertEqual(count, 1)
    }

    func testChangedCertificateStopsConnectionBeforeCredentials() async throws {
        let pinned = try XCTUnwrap(PrinterFingerprint(sha256: Data(repeating: 1, count: 32)))
        let changed = try XCTUnwrap(PrinterFingerprint(sha256: Data(repeating: 2, count: 32)))
        let trust = PrinterCertificateTrust { _ in true }
        try await trust.verify(pinned)
        let session = MemoryByteTransport(certificate: changed, trust: trust)
        let printer = BambuConnection(host: "printer.invalid", serial: "TEST01", accessCode: "invented",
                                      trust: trust, transport: { _, _, _ in session })
        do {
            try await printer.connect()
            XCTFail("Expected changed certificate")
        } catch {
            XCTAssertEqual(error as? PrinterConnectionError, .certificateChanged)
        }
        let count = await session.writeCount()
        XCTAssertEqual(count, 0)
    }

    func testRejectedFirstCertificateIsNeverPinned() async throws {
        let fingerprint = try XCTUnwrap(PrinterFingerprint(sha256: Data(repeating: 3, count: 32)))
        let trust = PrinterCertificateTrust { _ in false }
        do {
            try await trust.verify(fingerprint)
            XCTFail("Expected rejection")
        } catch {
            XCTAssertEqual(error as? PrinterConnectionError, .certificateUntrusted)
        }
        let saved = await trust.fingerprint
        XCTAssertNil(saved)
    }

    func testChangedDataCertificateInterruptsControlWaitingFor150() async throws {
        let pinned = try XCTUnwrap(PrinterFingerprint(sha256: Data(repeating: 1, count: 32)))
        let changed = try XCTUnwrap(PrinterFingerprint(sha256: Data(repeating: 2, count: 32)))
        let trust = PrinterCertificateTrust(savedFingerprint: pinned) { _ in false }
        let session = try mqtt()
        let control = ftpControl(complete: false, sendOpening: false)
        let data = MemoryByteTransport(certificate: changed, trust: trust)
        let queue = TransportQueue([8883: [session], 990: [control], 50010: [data]])
        let printer = BambuConnection(host: "printer.invalid", serial: "TEST01", accessCode: "invented",
                                      trust: trust, transport: { _, port, _ in queue.take(port) })
        try await withFixture { file in
            try await printer.connect()
            let upload = Task { try await printer.upload(file: file, progress: { _ in }) }
            defer { upload.cancel() }
            try await waitUntil { await control.closed }
            do {
                _ = try await upload.value
                XCTFail("Accepted different data certificate")
            } catch { XCTAssertEqual(error as? PrinterConnectionError, .certificateChanged) }
            let count = await data.writeCount()
            let disconnected = await session.closed
            XCTAssertEqual(count, 0)
            XCTAssertTrue(disconnected)
        }
    }

    func testSplitFTPSRepliesAndReconnectNeverReplaysPrintStart() async throws {
        let first = try mqtt()
        let second = try mqtt()
        let control = ftpControl(complete: true)
        let data = MemoryByteTransport()
        let printer = makePrinter([8883: [first, second], 990: [control], 50010: [data]])
        try await withFixture { file in
            try await printer.connect()
            let upload = try await printer.upload(file: file, progress: { _ in })
            let ftp = await control.writtenText()
            XCTAssertTrue(ftp.contains("PBSZ 0\r\nPROT P\r\n"))
            XCTAssertTrue(ftp.contains("EPSV\r\nSTOR example.gcode.3mf\r\n"))
            let finished = await data.finishedWriting
            XCTAssertTrue(finished)

            let start = Task { try await printer.start(.init(upload: upload)) }
            defer { start.cancel() }
            try await answerStartProbe(first)
            try await waitUntil { try await first.capturedCommands().contains("project_file") }
            await first.close()
            do {
                try await start.value
                XCTFail("Expected an unconfirmed start")
            } catch {
                XCTAssertEqual(error as? PrinterConnectionError, .printStartUnconfirmed)
            }
            try await waitUntil { try await second.capturedCommands().contains("pushall") }
            let commands = try await second.capturedCommands()
            XCTAssertEqual(commands, ["pushall"])
            let original = try await first.capturedCommands()
            XCTAssertEqual(original.filter { $0 == "project_file" }.count, 1)
            await printer.disconnect()
        }
    }

    func testCancelledUploadClosesDataAndControlWithoutStartingPrint() async throws {
        let session = try mqtt()
        let control = ftpControl(complete: false)
        let data = MemoryByteTransport(suspendWrites: true)
        let printer = makePrinter([8883: [session], 990: [control], 50010: [data]])
        try await withFixture { file in
            try await printer.connect()
            let upload = Task { try await printer.upload(file: file, progress: { _ in }) }
            defer { upload.cancel() }
            try await waitUntil { await data.writeCount() == 2 }
            await printer.cancelUpload()
            do {
                _ = try await upload.value
                XCTFail("Expected cancellation")
            } catch {
                XCTAssertEqual(error as? PrinterConnectionError, .cancelled)
            }
            let dataClosed = await data.closed
            let controlClosed = await control.closed
            XCTAssertTrue(dataClosed)
            XCTAssertTrue(controlClosed)
            do {
                try await printer.start(.init(upload: PrinterUpload(path: file.lastPathComponent)))
                XCTFail("Expected an unconfirmed upload")
            } catch {
                XCTAssertEqual(error as? PrinterConnectionError, .uploadNotConfirmed)
            }
            let commands = try await session.capturedCommands()
            XCTAssertEqual(commands, ["pushall"])
            await printer.disconnect()
        }
    }

    func testPrintStartUsesMatchingApplicationReplyAndRecognizesAuthorization() async throws {
        let session = try mqtt()
        let control = ftpControl(complete: true)
        let data = MemoryByteTransport()
        let printer = makePrinter([8883: [session], 990: [control], 50010: [data]])
        try await withFixture { file in
            try await printer.connect()
            let upload = try await printer.upload(file: file, progress: { _ in })
            let start = Task { try await printer.start(.init(upload: upload)) }
            defer { start.cancel() }
            try await answerStartProbe(session)
            try await waitUntil { try await session.capturedCommands().contains("project_file") }
            let response = Data(#"{"print":{"command":"project_file","sequence_id":"3","result":"FAIL","reason":"Authorization required"}}"#.utf8)
            try await session.feed(MQTTCodec.encode(.publish(topic: "device/TEST01/report", payload: response)))
            do {
                try await start.value
                XCTFail("Expected authorization error")
            } catch {
                XCTAssertEqual(error as? PrinterConnectionError, .authorizationRequired)
            }
            await printer.disconnect()
        }
    }

    func testFTPSReportsFullStorageWithoutIssuingAReceipt() async throws {
        let session = try mqtt()
        let control = ftpControl(complete: false)
        await control.feed(Data("552 Disk full\r\n".utf8))
        let data = MemoryByteTransport()
        let printer = makePrinter([8883: [session], 990: [control], 50010: [data]])
        try await withFixture { file in
            try await printer.connect()
            do {
                _ = try await printer.upload(file: file, progress: { _ in })
                XCTFail("Expected full storage")
            } catch {
                XCTAssertEqual(error as? PrinterConnectionError, .storageFull)
            }
            await printer.disconnect()
        }
    }

    func testFTPDecoderAndSSDPParsing() throws {
        var decoder = FTPReplyDecoder()
        XCTAssertEqual(try decoder.feed(Data("220-Welcome\r".utf8)), [])
        XCTAssertEqual(try decoder.feed(Data("\n banner\r\n220 Ready\r\n331 Pass".utf8)),
                       [FTPReply(code: 220, message: "Ready")])
        XCTAssertEqual(try decoder.feed(Data("word\r\n".utf8)), [FTPReply(code: 331, message: "Password")])
        let notice = [
            "NOTIFY * HTTP/1.1", "NT: urn:bambulab-com:device:3dprinter:1",
            "USN: uuid:TEST01", "Location: 192.0.2.1", "DevName.bambu.com: Test Printer", "", "",
        ].joined(separator: "\r\n")
        let found = BambuAdvertisement.parse(Data(notice.utf8), from: "192.0.2.2")
        XCTAssertEqual(found?.host, "192.0.2.2")
        XCTAssertEqual(found?.serial, "TEST01")
        XCTAssertEqual(found?.name, "Test Printer")
        XCTAssertFalse(String(reflecting: found).contains("TEST01"))
    }

    private func makePrinter(_ endpoints: [UInt16: [MemoryByteTransport]]) -> BambuConnection {
        let queue = TransportQueue(endpoints)
        return BambuConnection(host: "printer.invalid", serial: "TEST01", accessCode: "invented",
                               trust: PrinterCertificateTrust { _ in true },
                               transport: { _, port, _ in queue.take(port) }, firstRetry: .milliseconds(5))
    }

    private func mqtt(result: MQTTCodec.ConnAckCode = .accepted) throws -> MemoryByteTransport {
        let ack = try MQTTCodec.encode(.connAck(sessionPresent: false, code: result))
        let sub = try MQTTCodec.encode(.subAck(id: 1, codes: [.qos1]))
        return MemoryByteTransport(result == .accepted ? [ack.prefix(1), ack.dropFirst(), sub] : [ack])
    }

    private func ftpLogin(tail: String) -> MemoryByteTransport {
        MemoryByteTransport((ftpGreeting + tail).utf8.map { Data([$0]) })
    }

    private var ftpGreeting: String {
        let greeting = """
        220-Welcome
        banner
        220 Ready
        331 Password
        230 OK
        200 OK
        """
        return greeting.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n"
    }

    private func ftpControl(complete: Bool, sendOpening: Bool = true,
                            sizeProbe: String = "550 File not found\r\n", tail: String = "") -> MemoryByteTransport {
        ftpLogin(tail: "200 OK\r\n200 OK\r\n" + sizeProbe + "229 Entering Extended Passive Mode (|||50010|)\r\n"
                 + (sendOpening ? "150 Opening\r\n" : "") + (complete ? "226 Complete\r\n" : "") + tail)
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTFail("Timed out waiting for the test transport")
        throw PrinterConnectionError.unreachable
    }

    private func withFixture(_ operation: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("example.gcode.3mf")
        try Data(repeating: 0x41, count: 70_000).write(to: file)
        try await operation(file)
    }
}
