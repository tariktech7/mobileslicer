import Foundation
import XCTest
@testable import PrinterKit

final class BambuStateTests: XCTestCase {
    func testSpoolReplacementDoesNotInheritThePreviousProfileOrColor() throws {
        var state = BambuState()
        try state.apply(report: data(#"{"print":{"command":"push_status","vt_tray":{"tray_type":"PLA","tray_color":"FF0000FF","tray_info_idx":"PLA-Test","remain":36}}}"#))
        try state.apply(report: data(#"{"print":{"command":"push_status","vt_tray":{"tray_type":"PETG"}}}"#))
        XCTAssertEqual(state.externalSpool?.material, "PETG")
        XCTAssertNil(state.externalSpool?.presetID)
        XCTAssertNil(state.externalSpool?.color)
        XCTAssertNil(state.externalSpool?.remainingPercent)
        try state.apply(report: data(#"{"print":{"command":"push_status","vt_tray":{"tray_info_idx":"PETG-Test","tray_color":"FFFF00FF"}}}"#))
        XCTAssertEqual(state.externalSpool?.material, "PETG")
        try state.apply(report: data(#"{"print":{"command":"push_status","vt_tray":{"tray_type":""}}}"#))
        XCTAssertNil(state.externalSpool?.presetID)
        XCTAssertNil(state.externalSpool?.material)
    }

    func testMaskOnlyReportHandlesSpoolInsertionAndRemoval() throws {
        var state = BambuState()
        try state.apply(report: data(#"{"print":{"command":"push_status","ams":{"ams_exist_bits":"11","tray_exist_bits":"10002"}}}"#))
        XCTAssertEqual(state.amsUnits[0]?.trays[1]?.isEmpty, false)
        XCTAssertEqual(state.amsUnits[128]?.trays[0]?.isEmpty, false)
        try state.apply(report: data(#"{"print":{"command":"push_status","ams":{"tray_exist_bits":"0"}}}"#))
        XCTAssertEqual(state.amsUnits[0]?.trays[1]?.isEmpty, true)
        XCTAssertEqual(state.amsUnits[128]?.trays[0]?.isEmpty, true)
    }

    func testNozzleRemovalWithoutInfoClearsActiveTrayAndIgnoresResidualTelemetry() throws {
        var state = BambuState()
        try state.apply(report: data(#"{"print":{"command":"push_status","device":{"nozzle":{"exist":3,"info":[{"id":0,"diameter":0.4},{"id":1,"diameter":0.6}]},"extruder":{"state":18,"info":[{"id":1,"snow":2}]}}}}"#))
        XCTAssertEqual(state.activeTray, .ams(2))
        try state.apply(report: data(#"{"print":{"command":"push_status","device":{"nozzle":{"exist":1},"extruder":{"info":[{"id":1,"temp":44}]}}}}"#))
        XCTAssertNil(state.nozzles[1])
        XCTAssertNil(state.activeNozzleID)
        XCTAssertNil(state.activeTray)
        XCTAssertEqual(state.nozzles[0]?.diameter, 0.4)
    }

    func testPartialReportKeepsValidSiblingsAndClearsInvalidRemainder() throws {
        var state = BambuState()
        try state.apply(report: data(#"{"print":{"command":"push_status","ams":{"ams":[{"id":0,"tray":[{"id":0,"remain":30}]}]}}}"#))
        try state.apply(report: data(#"{"print":{"command":"push_status","ams":{"ams":[null,{"id":0,"tray":[null,{"id":0,"tray_type":"PLA","remain":255}]}]},"device":{"extruder":{"state":"2","info":[{"id":"0","temp":"202","snow":"2"},{"id":1,"temp":"?"}]}}}}"#))
        XCTAssertEqual(state.amsUnits[0]?.trays[0]?.material, "PLA")
        XCTAssertNil(state.amsUnits[0]?.trays[0]?.remainingPercent)
        XCTAssertEqual(state.nozzles[0]?.temperature.current, 202)
        XCTAssertEqual(state.activeTray, .ams(2))
    }

    func testSwitchToNozzleWithoutTrayReportDoesNotKeepPreviousTray() throws {
        var state = BambuState()
        try state.apply(report: data(#"{"print":{"command":"push_status","device":{"extruder":{"state":2,"info":[{"id":0,"snow":2}]}}}}"#))
        try state.apply(report: data(#"{"print":{"command":"push_status","device":{"extruder":{"state":18}}}}"#))
        XCTAssertEqual(state.activeNozzleID, 1)
        XCTAssertNil(state.activeTray)
    }

    func testNewPrintDoesNotShowOldProgressUntilItsOwnUpdate() throws {
        var state = BambuState()
        try state.apply(report: data(#"{"print":{"command":"push_status","gcode_state":"FINISH","mc_percent":100,"mc_remaining_time":0,"layer_num":98,"total_layer_num":98}}"#))
        try state.apply(report: data(#"{"print":{"command":"push_status","gcode_state":"RUNNING"}}"#))
        XCTAssertNil(state.progressPercent)
        XCTAssertNil(state.remainingMinutes)
        XCTAssertNil(state.currentLayer)
        XCTAssertNil(state.totalLayers)
        try state.apply(report: data(#"{"print":{"command":"push_status","mc_percent":5,"mc_remaining_time":10}}"#))
        try state.apply(report: data(#"{"print":{"command":"push_status","gcode_state":"PAUSE"}}"#))
        XCTAssertEqual(state.progressPercent, 5)
        XCTAssertEqual(state.remainingMinutes, 10)
    }

    func testSignedCommandsFlagUsesBit29OfHexUInt64AndSurvivesPartialReports() throws {
        var state = BambuState()
        XCTAssertNil(state.requiresSignedCommands)
        try state.apply(report: data(#"{"print":{"command":"push_status","fun":"8000000020000000"}}"#))
        XCTAssertEqual(state.requiresSignedCommands, true)
        try state.apply(report: data(#"{"print":{"command":"push_status","fun":"10000000000000000"}}"#))
        try state.apply(report: data(#"{"print":{"command":"push_status"}}"#))
        XCTAssertEqual(state.requiresSignedCommands, true)
        try state.apply(report: data(#"{"print":{"command":"push_status","fun":"0x8000000040000000"}}"#))
        XCTAssertEqual(state.requiresSignedCommands, false)
    }

    func testPartialReportsAndNumericStrings() throws {
        var state = BambuState()
        XCTAssertTrue(try state.apply(report: data("""
        {"print":{"command":"push_status","gcode_state":"RUNNING","mc_percent":"31","mc_remaining_time":"42",
        "layer_num":"7","total_layer_num":80,"nozzle_temper":"214.5","nozzle_target_temper":215,
        "bed_temper":60,"bed_target_temper":"61","chamber_temper":"29.5","print_error":"0x0300800C",
        "ams":{"tray_now":"5","ams":[{"id":"1","tray":[{"id":"1","tray_type":"PLA","tray_color":"C8A26BFE","remain":"68"}]}]},
        "vt_tray":{"id":"254","tray_type":"PETG","tray_color":"FFFFFFFF","remain":-1,"remain_g":"120"}}}
        """)))
        XCTAssertEqual(state.printStatus, .running)
        XCTAssertEqual(state.progressPercent, 31)
        XCTAssertEqual(state.remainingMinutes, 42)
        XCTAssertEqual(state.currentLayer, 7)
        XCTAssertEqual(state.totalLayers, 80)
        XCTAssertEqual(state.nozzle.current, 214.5)
        XCTAssertEqual(state.nozzle.target, 215)
        XCTAssertEqual(state.bed.current, 60)
        XCTAssertEqual(state.bed.target, 61)
        XCTAssertEqual(state.chamber.current, 29.5)
        XCTAssertEqual(state.errorCode, 0x0300800c)
        XCTAssertEqual(state.activeTray, .ams(5))
        XCTAssertEqual(state.amsUnits[1]?.trays[1]?.remainingPercent, 68)
        XCTAssertEqual(state.amsUnits[1]?.trays[1]?.color, .init(red: 200, green: 162, blue: 107, alpha: 254))
        XCTAssertEqual(state.externalSpool?.material, "PETG")
        XCTAssertNil(state.externalSpool?.remainingPercent)
        XCTAssertEqual(state.externalSpool?.remainingGrams, 120)

        try state.apply(report: data("""
        {"print":{"command":"push_status","gcode_state":"PAUSE","mc_percent":32,"mc_remaining_time":null,
        "nozzle_temper":"NaN","print_error":0,"ams":{"tray_now":254,"ams":[{"id":1,"tray":[{"id":1,"remain":"0"}]}]},
        "vt_tray":{"remain":"37"}}}
        """))
        XCTAssertEqual(state.printStatus, .paused)
        XCTAssertEqual(state.progressPercent, 32)
        XCTAssertEqual(state.remainingMinutes, 42)
        XCTAssertEqual(state.currentLayer, 7)
        XCTAssertEqual(state.nozzle.current, 214.5)
        XCTAssertEqual(state.errorCode, 0)
        XCTAssertEqual(state.activeTray, .external)
        XCTAssertEqual(state.amsUnits[1]?.trays[1]?.material, "PLA")
        XCTAssertNotNil(state.amsUnits[1]?.trays[1]?.color)
        XCTAssertEqual(state.amsUnits[1]?.trays[1]?.remainingPercent, 0)
        XCTAssertEqual(state.externalSpool?.material, "PETG")
        XCTAssertEqual(state.externalSpool?.remainingPercent, 37)

        try state.apply(report: data(#"{"print":{"command":"push_status","ams":{"tray_now":"255"}}}"#))
        XCTAssertEqual(state.activeTray, BambuState.ActiveTray.none)
    }

    func testMissingAndEmptyAMSListsPreserveExistingTrays() throws {
        var state = BambuState()
        try state.apply(report: data("""
        {"print":{"command":"push_status","ams":{"ams":[{"id":0},{"id":"1","tray":[]}]}}}
        """))
        XCTAssertEqual(state.amsUnits[0]?.trays.count, 0)
        XCTAssertEqual(state.amsUnits[1]?.trays.count, 0)

        try state.apply(report: data("""
        {"print":{"command":"push_status","ams":{"ams":[{"id":"0","tray":[{"id":1,"tray_type":"PLA"}]}]}}}
        """))
        try state.apply(report: data("""
        {"print":{"command":"push_status","ams":{"ams":[{"id":0,"tray":[]}]}}}
        """))
        XCTAssertEqual(state.amsUnits[0]?.trays[1]?.material, "PLA")
        XCTAssertNotNil(state.amsUnits[1])

        try state.apply(report: data("""
        {"print":{"command":"push_status","ams":{"ams_exist_bits":"1","tray_exist_bits":"0"}}}
        """))
        XCTAssertEqual(state.amsUnits[0]?.trays[1]?.isEmpty, true)
        XCTAssertNil(state.amsUnits[0]?.trays[1]?.material)
        XCTAssertNil(state.amsUnits[1])
    }

    func testOtherMessagesAndInvalidJSON() throws {
        var state = BambuState()
        XCTAssertFalse(try state.apply(report: data(#"{"print":{"command":"push_status"}}"#)))
        XCTAssertFalse(try state.apply(report: data(#"{"print":{"command":"push_status","ams":{"ams":[null,{}]},"vt_tray":{},"device":{"extruder":{"info":[{}]}}}}"#)))
        XCTAssertNil(state.externalSpool)
        var idle = BambuState()
        XCTAssertTrue(try idle.apply(report: data(#"{"print":{"command":"push_status","bed_temper":22}}"#)))
        XCTAssertTrue(try idle.apply(report: data(#"{"print":{"command":"push_status","wifi_signal":"-51dBm"}}"#)))
        XCTAssertEqual(idle.bed.current, 22)
        XCTAssertFalse(try state.apply(report: data(#"{"print":{"command":"push_status","mc_percent":null,"nozzle_temper":"NaN"}}"#)))
        XCTAssertFalse(try state.apply(report: data(#"{"print":{"command":"pause","gcode_state":"PAUSE"}}"#)))
        XCTAssertFalse(try state.apply(report: data(#"{"print":{"gcode_state":"RUNNING"}}"#)))
        XCTAssertThrowsError(try state.apply(report: data("{"))) {
            XCTAssertEqual($0 as? BambuState.ReportError, .invalidJSON)
        }
        XCTAssertEqual(state, BambuState())
        XCTAssertNil(FilamentColor(hex: "-1000000"))
    }

    private func data(_ text: String) -> Data { Data(text.utf8) }
}

final class AMSMatcherTests: XCTestCase {
    func testMaterialDistanceTieEmptyAndOverrides() throws {
        var state = BambuState()
        try state.apply(report: Data("""
        {"print":{"command":"push_status","ams":{"ams":[
        {"id":0,"tray":[{"id":0,"tray_type":"PETG","tray_color":"FF0000FF"},
        {"id":1,"tray_type":"PLA","tray_color":"FE0000FF","remain":0},
        {"id":2,"tray_type":"PLA","tray_color":"F80000FF","remain":50},
        {"id":3,"tray_type":"TPU","tray_color":"FF0000FF","remain":0}]},
        {"id":1,"tray":[{"id":0,"tray_type":"PLA","tray_color":"F80000FF","remain":90},
        {"id":1,"tray_type":"PLA","tray_color":"0000FFFF"}]}]}}}
        """.utf8))
        let red = FilamentColor(red: 255, green: 0, blue: 0)
        let blue = FilamentColor(red: 0, green: 0, blue: 255)
        let pla = AMSMatcher.Filament(material: " pla ", color: red)
        let results = AMSMatcher.suggest([
            pla, .init(material: "PLA", color: blue),
            .init(material: "TPU", color: red), .init(material: "ABS", color: red),
        ], from: state)
        XCTAssertEqual(results.map(\.slot), [.init(unit: 0, tray: 2), .init(unit: 1, tray: 1),
                                             .init(unit: 0, tray: 3), nil])
        XCTAssertEqual(results.map(\.warnings), [[], [], [.emptySlot], [.missingMaterial]])
        XCTAssertEqual(results[1].slot?.globalTrayID, 5)
        let petg = AMSMatcher.Slot(unit: 0, tray: 0)
        let replacement = AMSMatcher.overriding(pla, with: petg, from: state)
        XCTAssertEqual(replacement.slot, petg)
        XCTAssertEqual(replacement.warnings, [.incompatibleMaterial])
        XCTAssertEqual(AMSMatcher.overriding(pla, with: .init(unit: 0, tray: 1), from: state).warnings, [.emptySlot])
        XCTAssertEqual(AMSMatcher.overriding(pla, with: .init(unit: 2, tray: 1), from: state).warnings, [.unknownSlot])
        XCTAssertEqual(AMSMatcher.suggest([pla], from: BambuState()).first?.warnings, [.missingMaterial])
    }

    func testPresentSpoolWithZeroRemainIsNotEmpty() throws {
        var state = BambuState()
        let report = #"{"print":{"command":"push_status","ams":{"ams_exist_bits":"1","tray_exist_bits":"1","ams":[{"id":"0","tray":[{"id":"0","tray_type":"PLA","tray_color":"FF0000FF","remain":0}]}]}}}"#
        XCTAssertTrue(try state.apply(report: Data(report.utf8)))
        XCTAssertNil(state.amsUnits[0]?.trays[0]?.remainingPercent)
        let red = AMSMatcher.Filament(material: "PLA", color: FilamentColor(red: 255, green: 0, blue: 0))
        let result = AMSMatcher.suggest([red], from: state)
        XCTAssertEqual(result.first?.slot, AMSMatcher.Slot(unit: 0, tray: 0))
        XCTAssertEqual(result.first?.warnings, [])

        try state.apply(report: Data(#"{"print":{"command":"push_status","ams":{"ams":[{"id":"0","tray":[{"id":"0","remain_g":"0"}]}]}}}"#.utf8))
        XCTAssertNil(state.amsUnits[0]?.trays[0]?.remainingPercent)
        XCTAssertNil(state.amsUnits[0]?.trays[0]?.remainingGrams)
    }

    // Read from an H2D that printed TPU from the right external spool: tray_now is misleading there.
    func testTwoNozzleActiveTray() throws {
        var state = BambuState()
        func apply(_ right: Int, _ left: Int, state system: Int) throws {
            try state.apply(report: Data("""
            {"print":{"command":"push_status","ams":{"tray_now":"0"},"device":{"ctc":{"info":{"temp":34}},"extruder":{"state":\(system),"info":[
            {"id":0,"snow":\(right),"temp":15728818},{"id":1,"snow":\(left),"temp":38}]}}}}
            """.utf8))
        }
        try apply(65280, 65279, state: 524290)
        XCTAssertEqual(state.activeNozzleID, 0)
        XCTAssertEqual(state.activeTray, .external)
        XCTAssertEqual(state.nozzles[1]?.activeTray, BambuState.ActiveTray.none)
        XCTAssertEqual(state.nozzles[0]?.temperature.current, 178)
        XCTAssertEqual(state.nozzles[0]?.temperature.target, 240)
        XCTAssertEqual(state.chamber.current, 34)
        try state.apply(report: Data(#"{"print":{"command":"push_status","ams":{"tray_now":"3"}}}"#.utf8))
        XCTAssertEqual(state.activeTray, .external)
        try apply(65535, 0x0002, state: 0x12)
        XCTAssertEqual(state.activeNozzleID, 1)
        XCTAssertEqual(state.activeTray, .ams(2))
        try apply(0x0203, 0x0002, state: 0x02)
        XCTAssertEqual(state.activeTray, .ams(11))
        try state.apply(report: Data(#"{"print":{"command":"push_status","device":{"extruder":{"info":[{"id":0,"snow":65535}]}}}}"#.utf8))
        XCTAssertEqual(state.activeTray, BambuState.ActiveTray.none)
    }

    // Field layout as read from an H2D with firmware 01.04.20.00 in cloud mode.
    func testH2DSyncInfo() throws {
        var state = BambuState()
        try state.apply(report: Data(#"""
        {"print":{"command":"push_status",
        "device":{"nozzle":{"exist":3,"info":[{"id":0,"diameter":0.4,"type":"HS01"},{"id":1,"diameter":0.6,"type":"HH05"},{"id":16,"diameter":0.2,"type":"HS00"}]},
        "plate":{"cur_id":"00000"}},
        "ams":{"ams_exist_bits":"3","tray_exist_bits":"11","ams":[
        {"id":"0","info":"11001103","humidity_raw":"38","tray":[{"id":"0","tray_type":"PLA","tray_info_idx":"GFA00","tray_color":"F98C36FF","remain":0,"remain_g":0}]},
        {"id":"1","info":"10001E03","tray":[{"id":"0","tray_type":"PLA","remain":40,"remain_g":0}]}]},
        "vir_slot":[{"id":"254","tray_type":"","remain":0},{"id":"255","tray_type":"TPU","tray_color":"00000000"}]}}
        """#.utf8))
        XCTAssertEqual(state.nozzles.count, 2)
        XCTAssertEqual(state.nozzles[0]?.flow, .standard)
        XCTAssertEqual(state.nozzles[0]?.material, .hardenedSteel)
        XCTAssertEqual(state.nozzles[1]?.diameter, 0.6)
        XCTAssertEqual(state.nozzles[1]?.flow, .high)
        XCTAssertNil(state.plateCode)
        XCTAssertEqual(state.amsUnits[0]?.nozzleID, 1)
        XCTAssertEqual(state.amsUnits[0]?.humidityPercent, 38)
        XCTAssertEqual(state.amsUnits[0]?.trays[0]?.presetID, "GFA00")
        XCTAssertNil(state.amsUnits[0]?.trays[0]?.remainingPercent)
        XCTAssertNil(state.amsUnits[1]?.nozzleID)
        XCTAssertEqual(state.amsUnits[1]?.trays[0]?.remainingPercent, 40)
        XCTAssertNil(state.amsUnits[1]?.trays[0]?.remainingGrams)
        XCTAssertEqual(state.externalSpools[0]?.material, "TPU")
        XCTAssertNil(state.externalSpools[1]?.material)

        try state.apply(report: Data(#"{"print":{"command":"push_status","device":{"nozzle":{"info":[{"id":0,"diameter":0.8}]},"plate":{"cur_id":"A1B2"}}}}"#.utf8))
        XCTAssertEqual(state.nozzles[0]?.diameter, 0.8)
        XCTAssertEqual(state.nozzles[0]?.material, .hardenedSteel)
        XCTAssertEqual(state.nozzles[1]?.diameter, 0.6)
        XCTAssertEqual(state.plateCode, "A1B2")
    }
}
