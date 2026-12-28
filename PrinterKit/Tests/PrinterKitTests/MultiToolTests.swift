import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import PrinterKit

private final class StubMultiToolHTTP: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var recorded: [String: [(String, Data)]] = [:]

    static func reset(_ host: String) { lock.withLock { recorded[host] = [] } }
    static func requests(_ host: String) -> [(String, Data)] { lock.withLock { recorded[host] ?? [] } }

    private func record(_ host: String, _ path: String) {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buf = [UInt8](repeating: 0, count: 512)
            while true {
                let n = stream.read(&buf, maxLength: 512)
                if n <= 0 { break }
                data.append(contentsOf: buf.prefix(n))
            }
        }
        Self.lock.withLock { Self.recorded[host, default: []].append((path, data)) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = url.host, let client else { return }
        let (status, body): (Int, String)
        switch (host, request.httpMethod, url.path) {
        case ("toolchanger.invalid", "GET", "/printer/objects/list"):
            (status, body) = (200, #"{"result":{"objects":["print_stats","virtual_sdcard","heater_bed","fan","gcode_move","toolhead","toolchanger","configfile","extruder","extruder1","extruder2","tool T0","tool Brass","tool Shared","tool Detail","tool bad;G28","fan_generic pfan_t0","fan_generic pfan_brass","fan_generic pfan_bad;x"]}}"#)
        case ("toolchanger.invalid", "GET", "/printer/objects/query"):
            (status, body) = (200, #"""
            {"result":{"status":{
              "configfile":{"settings":{
                "extruder":{"max_temp":300,"nozzle_diameter":0.4},
                "extruder1":{"max_temp":260,"nozzle_diameter":0.6},
                "extruder2":{"max_temp":320,"nozzle_diameter":0.25},
                "heater_bed":{"max_temp":110}
              }},
              "print_stats":{"state":"standby"},
              "virtual_sdcard":{"progress":0},
              "toolhead":{"extruder":"extruder1"},
              "toolchanger":{"tool_number":1,"tool_numbers":[0,1,2,3]},
              "extruder":{"temperature":205,"target":210},
              "extruder1":{"temperature":230,"target":240},
              "extruder2":{"temperature":180,"target":0},
              "heater_bed":{"temperature":60,"target":60},
              "fan":{"speed":0.25},
              "fan_generic pfan_t0":{"speed":0.5},
              "fan_generic pfan_brass":{"speed":0.8},
              "gcode_move":{"speed_factor":1.0},
              "tool T0":{"tool_number":0,"name":"T0","extruder":"extruder","fan":"fan_generic pfan_t0","active":false},
              "tool Brass":{"tool_number":1,"name":"Brass","extruder":"extruder1","fan":"fan_generic pfan_brass","active":true},
              "tool Shared":{"tool_number":2,"name":"Shared","extruder":"extruder","fan":"fan_generic pfan_bad;x","active":false},
              "tool Detail":{"tool_number":3,"name":"Detail","extruder":"extruder2","active":false}
            }}}
            """#)
        case ("toolchanger.invalid", "GET", "/server/webcams/list"):
            (status, body) = (200, #"{"result":{"webcams":[]}}"#)
        case ("toolchanger.invalid", "POST", "/printer/gcode/script"):
            record(host, url.path)
            (status, body) = (200, #"{"result":"ok"}"#)

        case ("octo5.invalid", "GET", "/api/job"):
            (status, body) = (200, #"{"state":"Operational","progress":{"completion":0}}"#)
        case ("octo5.invalid", "GET", "/api/printer"):
            (status, body) = (200, #"""
            {"temperature":{
              "tool0":{"actual":200,"target":205},
              "tool1":{"actual":210,"target":215},
              "tool2":{"actual":220,"target":225},
              "tool3":{"actual":230,"target":235},
              "tool4":{"actual":240,"target":245},
              "bed":{"actual":60,"target":60}
            },"state":{"flags":{"operational":true}}}
            """#)
        case ("octo5.invalid", "GET", "/api/settings"):
            (status, body) = (200, #"{"webcam":{}}"#)
        case ("octo5.invalid", "POST", "/api/printer/tool"):
            record(host, url.path)
            (status, body) = (204, "")
        default:
            (status, body) = (404, "{}")
        }

        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client.urlProtocol(self, didLoad: Data(body.utf8))
        client.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class MultiToolTests: XCTestCase {
    private func config() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [StubMultiToolHTTP.self]
        return c
    }

    func testKlipperToolchangerFourToolsSharedHeaterActiveToolFansAndSanitization() async throws {
        StubMultiToolHTTP.reset("toolchanger.invalid")
        let conn = try HTTPPrinterConnection(kind: .moonraker, baseURL: URL(string: "http://toolchanger.invalid:7125")!,
                                             configuration: config(), pollInterval: .seconds(60))
        defer { Task { await conn.disconnect() } }
        let stream = await conn.states()
        try await conn.connect()
        var snapshot = PrinterSnapshot()
        for await state in stream {
            if state.link == .connected { snapshot = state; break }
        }

        // Four valid tools (unsafe "tool bad;G28" ignored), sorted by id
        XCTAssertEqual(snapshot.tools.map(\.id), [0, 1, 2, 3])
        // Generic "T0" is nil; custom names preserved
        XCTAssertNil(snapshot.tools[0].name)
        XCTAssertEqual(snapshot.tools[1].name, "Brass")
        XCTAssertEqual(snapshot.tools[2].name, "Shared")
        XCTAssertEqual(snapshot.tools[3].name, "Detail")

        // Active tool is id 1 ("Brass"), and snapshot.nozzle matches it
        XCTAssertEqual(snapshot.tools.map(\.active), [false, true, false, false])
        XCTAssertEqual(snapshot.nozzle.current, 230)
        XCTAssertEqual(snapshot.nozzle.target, 240)

        // Shared heater: tools 0 and 2 both report extruder (205 / 210)
        XCTAssertEqual(snapshot.tools[0].temperature, PrinterSnapshot.Temperature(current: 205, target: 210))
        XCTAssertEqual(snapshot.tools[2].temperature, PrinterSnapshot.Temperature(current: 205, target: 210))

        // Diameters from configfile
        XCTAssertEqual(snapshot.tools[0].diameter, 0.4)
        XCTAssertEqual(snapshot.tools[1].diameter, 0.6)
        XCTAssertEqual(snapshot.tools[3].diameter, 0.25)

        // Toolchanger fan IDs match tool IDs with no duplicates; fallback plain `fan` gets unused ID
        let fanIDs = snapshot.fans.map(\.id)
        XCTAssertEqual(Set(fanIDs).count, fanIDs.count)
        XCTAssertEqual(snapshot.fans.first(where: { $0.id == 0 })?.percent, 50)
        XCTAssertEqual(snapshot.fans.first(where: { $0.id == 1 })?.percent, 80)
        XCTAssertNil(snapshot.fans.first(where: { $0.id == 2 })) // bad fan name rejected
        XCTAssertEqual(snapshot.fans.first(where: { $0.id != 0 && $0.id != 1 })?.percent, 25)

        // Per-tool max temp respected (extruder1 max is 260)
        do {
            try await conn.set(.nozzle(280, id: 1))
            XCTFail("Expected commandRejected above extruder1 max_temp")
        } catch let err as PrinterConnectionError {
            XCTAssertEqual(err, .commandRejected)
        }

        // Valid heater and fan commands target exact tool/fan
        try await conn.set(.nozzle(250, id: 1))
        try await conn.set(.nozzle(195, id: 3))
        try await conn.set(.fan(60, id: 1))
        let plainFanID = try XCTUnwrap(snapshot.fans.first(where: { $0.id != 0 && $0.id != 1 })?.id)
        try await conn.set(.fan(100, id: plainFanID))

        let scripts = StubMultiToolHTTP.requests("toolchanger.invalid").compactMap { _, body -> String? in
            (try? JSONSerialization.jsonObject(with: body) as? [String: Any])?["script"] as? String
        }
        XCTAssertEqual(scripts, [
            "SET_HEATER_TEMPERATURE HEATER=extruder1 TARGET=250",
            "SET_HEATER_TEMPERATURE HEATER=extruder2 TARGET=195",
            "SET_FAN_SPEED FAN=pfan_brass SPEED=0.60",
            "M106 S255"
        ])
    }

    func testOctoPrintFiveToolsAndTargetedSet() async throws {
        StubMultiToolHTTP.reset("octo5.invalid")
        let conn = try HTTPPrinterConnection(kind: .octoPrint, baseURL: URL(string: "http://octo5.invalid")!,
                                             configuration: config(), pollInterval: .seconds(60))
        defer { Task { await conn.disconnect() } }
        let stream = await conn.states()
        try await conn.connect()
        var snapshot = PrinterSnapshot()
        for await state in stream {
            if state.link == .connected { snapshot = state; break }
        }

        XCTAssertEqual(snapshot.tools.map(\.id), [0, 1, 2, 3, 4])
        XCTAssertEqual(snapshot.tools[3].temperature, PrinterSnapshot.Temperature(current: 230, target: 235))
        XCTAssertFalse(snapshot.tools.contains(where: \.active))
        XCTAssertTrue(snapshot.controls.contains(.nozzle))

        try await conn.set(.nozzle(215, id: 3))
        let sent = StubMultiToolHTTP.requests("octo5.invalid")
        XCTAssertEqual(sent.count, 1)
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: sent[0].1) as? [String: Any])
        XCTAssertEqual(json["command"] as? String, "target")
        XCTAssertEqual((json["targets"] as? [String: Int])?["tool3"], 215)
    }

    func testBambuH2CRackParsingAndRemoval() throws {
        var state = BambuState()
        let report = Data(#"""
        {"print":{"command":"push_status","msg":0,"device":{
          "nozzle":{"exist":3,"info":[
            {"id":0,"diameter":0.4,"type":"HS01"},
            {"id":1,"diameter":0.6,"type":"HH00"},
            {"id":16,"diameter":0.2,"type":"HS00","color_m":"FF0000FF"},
            {"id":17,"diameter":0.4,"type":"HS01"},
            {"id":18,"diameter":0.4,"type":"HH01"},
            {"id":19,"diameter":0.6,"type":"HH01"},
            {"id":20,"diameter":0.8,"type":"HS01"},
            {"id":21,"diameter":0.4,"type":"HS05"}
          ]},
          "extruder":{"state":18,"info":[{"id":0,"temp":13762770},{"id":1,"temp":13107400}]}
        }}}
        """#.utf8)
        try state.apply(report: report)
        XCTAssertEqual(state.rack.count, 6)
        XCTAssertEqual(state.rack[0]?.diameter, 0.2)
        XCTAssertEqual(state.rack[0]?.material, .stainlessSteel)
        XCTAssertEqual(state.rack[0]?.flow, .standard)
        XCTAssertEqual(state.rack[5]?.material, .tungstenCarbide)

        // `exist` only covers the tool head and must not empty the rack.
        try state.apply(report: Data(#"{"print":{"command":"push_status","device":{"nozzle":{"exist":3}}}}"#.utf8))
        XCTAssertEqual(state.rack.count, 6)
        XCTAssertNotNil(state.rack[0]?.color)

        // Slot 2 is no longer listed.
        try state.apply(report: Data(#"{"print":{"command":"push_status","device":{"nozzle":{"exist":3,"info":[{"id":0},{"id":1},{"id":16},{"id":17},{"id":19},{"id":20},{"id":21}]}}}}"#.utf8))
        XCTAssertEqual(state.rack.count, 5)
        XCTAssertNil(state.rack[2])
    }

    func testToolLimitsFollowTheHeaterNotTheActiveTool() throws {
        var objects = try MoonrakerObjects(["extruder", "extruder1", "extruder2", "toolhead", "heater_bed", "configfile"])
        for active in ["extruder", "extruder1"] {
            var snapshot = PrinterSnapshot()
            objects.read([
                "toolhead": ["extruder": active],
                "extruder": ["temperature": 25], "extruder1": ["temperature": 26],
                "extruder2": ["temperature": 27], "heater_bed": ["temperature": 20],
                "configfile": ["settings": ["extruder": ["max_temp": 75.5], "extruder1": ["max_temp": 260.0],
                                             "heater_bed": ["max_temp": 45.0]]]
            ], into: &snapshot)
            XCTAssertEqual(snapshot.nozzleMaximum, active == "extruder" ? 75.5 : 260)
            XCTAssertEqual(snapshot.nozzleLimit(forTool: 0), 75.5)
            XCTAssertEqual(snapshot.nozzleLimit(forTool: 1), 260)
            XCTAssertEqual(snapshot.nozzleLimit(forTool: 2), 300)
            XCTAssertEqual(snapshot.bedMaximum, 45)
            XCTAssertThrowsError(try objects.script(.nozzle(76, id: 0)))
            XCTAssertNoThrow(try objects.script(.nozzle(260, id: 1)))
            XCTAssertThrowsError(try objects.script(.bed(46)))
        }
    }

    func testReportedZeroIsNotReplacedByDefaultHeatLimits() throws {
        var objects = try MoonrakerObjects(["extruder", "heater_bed", "configfile"])
        var snapshot = PrinterSnapshot()
        objects.read(["extruder": ["temperature": 20], "heater_bed": ["temperature": 20],
                      "configfile": ["settings": ["extruder": ["max_temp": 0], "heater_bed": ["max_temp": 0]]]],
                     into: &snapshot)
        XCTAssertEqual(snapshot.nozzleLimit(forTool: 0), 0)
        XCTAssertEqual(snapshot.bedMaximum, 0)
        XCTAssertThrowsError(try objects.script(.nozzle(1)))
        XCTAssertThrowsError(try objects.script(.bed(1)))
    }

    func testMoonrakerSingleExtruderStillPopulatesTools() throws {
        var objects = try MoonrakerObjects(["print_stats", "virtual_sdcard", "extruder", "heater_bed", "fan"])
        var snapshot = PrinterSnapshot()
        objects.read([
            "print_stats": ["state": "standby"],
            "extruder": ["temperature": 25.0, "target": 0.0],
            "heater_bed": ["temperature": 24.0, "target": 0.0],
            "fan": ["speed": 0.0]
        ], into: &snapshot)
        XCTAssertEqual(snapshot.tools.count, 1)
        XCTAssertEqual(snapshot.tools[0].id, 0)
        XCTAssertNil(snapshot.tools[0].name)
        XCTAssertTrue(snapshot.tools[0].active)
        XCTAssertEqual(snapshot.nozzle.current, 25.0)
    }
}
