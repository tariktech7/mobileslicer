import Foundation
import XCTest
@testable import EngineClient

final class PrinterSyncTests: XCTestCase {
    func testKnownPrinterMustMatchSlicedProfileIncludingBambu() {
        for bambu in [true, false] {
            XCTAssertTrue(PrinterSync.canSend(projectModel: "MODEL-A", printerModel: "MODEL-A", isBambu: bambu))
            XCTAssertFalse(PrinterSync.canSend(projectModel: "MODEL-A", printerModel: "MODEL-B", isBambu: bambu))
            XCTAssertFalse(PrinterSync.canSend(projectModel: nil, printerModel: "MODEL-A", isBambu: bambu))
        }
    }

    func testOnlyBambuAllowsAnUnknownPrinterModel() {
        XCTAssertTrue(PrinterSync.canSend(projectModel: "MODEL-A", printerModel: nil, isBambu: true))
        XCTAssertFalse(PrinterSync.canSend(projectModel: "MODEL-A", printerModel: nil, isBambu: false))
    }

    private let green = SyncColor(red: 32, green: 128, blue: 70)
    private let red = SyncColor(red: 223, green: 40, blue: 32)

    private func ids() throws -> SyncFilamentIDs {
        try JSONDecoder().decode(SyncFilamentIDs.self, from: Data("""
        {"filaments":{"OFoiVqVM":{"bambu_id":"GFA00","name":"PLA Test"},
                      "TESTpetg":{"bambu_id":"TEST1","name":"PETG Test"}}}
        """.utf8))
    }

    private func spool(_ id: String, nozzle: Int? = 0, occupancy: SyncSpool.Occupancy = .occupied,
                       material: String? = "PLA", profile: String? = "GFA00", color: SyncColor? = nil) -> SyncSpool {
        SyncSpool(id: id, title: id, nozzleID: nozzle, occupancy: occupancy, material: material,
                  presetID: profile, color: color ?? green)
    }

    private func filament(_ id: Int = 0, profile: String? = nil, nozzle: Int? = 0, mixed: Bool = false) -> SyncProjectFilament {
        SyncProjectFilament(slot: id, profileName: profile, material: "PLA", color: green,
                            nozzleID: nozzle, mixed: mixed)
    }

    private var profiles: [SyncProfile] {
        [SyncProfile(name: "Pla Test", label: "PLA Test", presetIDs: ["OFoiVqVM"], material: "PLA"),
         SyncProfile(name: "Petg Test", label: "PETG Test", presetIDs: ["TESTpetg"], material: "PETG")]
    }

    func testMapsBambuIDsBeforeChoosingProfileAndPreservesUnknownIDs() throws {
        let map = try ids()
        XCTAssertEqual(map.candidates(for: "GFA00"), ["OFoiVqVM"])
        XCTAssertEqual(map.candidates(for: "X-unknown"), ["X-unknown"])
        let good = PrinterSync.suggestions(filaments: [filament()], spools: [spool("A1")], profiles: profiles, ids: map)
        XCTAssertEqual(good.first?.profile?.id, "Pla Test")
        XCTAssertEqual(good.first?.canApply, true)
        let bad = PrinterSync.suggestions(filaments: [filament()], spools: [spool("A1", profile: "Unknown")],
                                          profiles: profiles, ids: map)
        XCTAssertEqual(bad.first?.warnings, [.unknownProfile("Unknown")])
        XCTAssertNil(bad.first?.profile)
        XCTAssertEqual(bad.first?.canApply, false)
    }

    func testMaterialFallbackOnlyIfIDWasAbsentAndProfileIsUnambiguous() throws {
        let map = try ids()
        let input = spool("A1", material: " pla ", profile: nil)
        let selected = PrinterSync.suggestions(filaments: [filament()], spools: [input], profiles: profiles, ids: map)
        XCTAssertEqual(selected.first?.profile?.id, "Pla Test")
        let available = profiles + [SyncProfile(name: "Other", label: "PLA other", material: "PLA")]
        let conflict = PrinterSync.suggestions(filaments: [filament()], spools: [input], profiles: available, ids: map)
        XCTAssertEqual(conflict.first?.warnings, [.ambiguousProfile])
        let explicit = PrinterSync.suggestions(filaments: [filament(profile: "Other")], spools: [input],
                                               profiles: available, ids: map)
        XCTAssertEqual(explicit.first?.profile?.id, "Other")
    }

    func testProjectColorAndNozzleRankOnlyOccupiedFittingMaterial() throws {
        let spools = [
            spool("A1", nozzle: 1), spool("A2", occupancy: .empty), spool("A3", occupancy: .unknown),
            spool("A4", material: "PETG", profile: "TEST1"), spool("B1", color: red), spool("B2"),
        ]
        let result = PrinterSync.suggestions(filaments: [filament(), filament(1)], spools: spools,
                                             profiles: profiles, ids: try ids())
        XCTAssertEqual(result.map { $0.spool?.id }, ["B2", "B2"])
        XCTAssertTrue(result.allSatisfy(\.canApply))
    }

    func testReportedMaterialMustAgreeWithIdentifiedProfile() throws {
        let mismatch = spool("A1", material: "PLA", profile: "TEST1")
        let result = PrinterSync.suggestions(filaments: [filament()], spools: [mismatch],
                                             profiles: profiles, ids: try ids())
        XCTAssertEqual(result.first?.warnings, [.differentMaterial])
        XCTAssertEqual(result.first?.canApply, false)
        let alternatives = PrinterSync.suggestions(filaments: [filament()], spools: [mismatch, spool("A2", color: red)],
                                                   profiles: profiles, ids: try ids())
        XCTAssertEqual(alternatives.first?.spool?.id, "A2")
        XCTAssertEqual(alternatives.first?.canApply, true)
    }

    func testSupportMaterialMatchesItsProfile() throws {
        let support = SyncProjectFilament(slot: 0, profileName: nil, material: "PETG-S", color: green, nozzleID: 0)
        let result = PrinterSync.suggestions(filaments: [support], spools: [spool("A1", material: "PETG-S", profile: "TEST1")],
                                             profiles: profiles, ids: try ids())
        XCTAssertEqual(result.first?.profile?.id, "Petg Test")
    }

    func testIncompleteFilamentMapKeepsSlotPositions() {
        let map = PrinterSync.filamentMap("2,,invalid,1,3")
        let nozzles = (0..<5).map { slot in
            PrinterSync.resolveFilamentNozzleID(slot: slot, extruderCount: 2, sliced: true,
                                                 filamentMapMode: "Manual", filamentMap: map,
                                                 physicalExtruderMap: [1, 0])
        }
        XCTAssertEqual(nozzles, [0, nil, nil, 1, nil])
    }

    func testMissingColorDoesNotHideUsableAlternative() throws {
        let incomplete = SyncSpool(id: "A1", title: "A1", nozzleID: 0, occupancy: .occupied,
                                   material: "PLA", presetID: "GFA00", color: nil)
        let uncolored = SyncProjectFilament(slot: 0, profileName: nil, material: "PLA", color: nil, nozzleID: 0)
        let rows = PrinterSync.suggestions(filaments: [uncolored], spools: [incomplete, spool("A2")],
                                           profiles: profiles, ids: try ids())
        XCTAssertEqual(rows.first?.spool?.id, "A2")
        XCTAssertEqual(rows.first?.canApply, true)
    }

    func testUserChoiceRetainsWarningForWrongNozzleMaterialAndEmptySlot() throws {
        let spools = [spool("A1", nozzle: 1, occupancy: .empty, material: "PETG", profile: "TEST1")]
        let result = PrinterSync.suggestions(filaments: [filament()], spools: spools,
                                             profiles: profiles, ids: try ids(), selections: [0: "A1"])
        XCTAssertEqual(result.first?.warnings, [.emptySlot, .differentMaterial, .differentNozzle])
        XCTAssertEqual(result.first?.canApply, false)
    }

    func testMixedFilamentIsKeptAndUnknownNozzleCannotBeSilentlyAssigned() throws {
        let results = PrinterSync.suggestions(filaments: [filament(), filament(1, mixed: true)],
                                              spools: [spool("B1", nozzle: nil)], profiles: profiles, ids: try ids())
        XCTAssertEqual(results.map(\.warnings), [[.unknownNozzle], [.mixedFilament]])
        XCTAssertTrue(results.allSatisfy { !$0.canApply })
    }

    func testMachineWarningsCompareInstalledBedModelAndEachNozzle() {
        let warnings = PrinterSync.machineWarnings(projectModel: "MODEL-A", printerModel: "MODEL-B",
                                                  projectNozzles: [0: 0.4, 1: 0.4, 2: 0.6],
                                                  printerNozzles: [0: 0.4, 1: 0.2], projectBed: 3, installedBed: 4)
        XCTAssertEqual(warnings, [.model(expected: "MODEL-A", installed: "MODEL-B"),
                                  .nozzleDiameter(id: 1, expected: 0.4, installed: 0.2),
                                  .nozzleMissing(id: 2), .bed(expected: 3, installed: 4)])
        let absent = PrinterSync.machineWarnings(projectModel: nil, printerModel: nil,
                                                 projectNozzles: [0: 0.4], printerNozzles: [:],
                                                 projectBed: 3, installedBed: nil)
        XCTAssertTrue(absent.isEmpty)
    }

    func testCacheRoundTripPreservesUnknownRestAndStableIdentity() throws {
        let original = spool("A1")
        let decoded = try JSONDecoder().decode(SyncSpool.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(decoded, original)
        XCTAssertNil(decoded.grams)
        XCTAssertNil(decoded.percent)
    }

    func testH2DPhysicalExtruderMapForNozzlesAndDiameters() {
        // H2D: Orca 0 (filament_map 1) = left = printer nozzle 1
        //      Orca 1 (filament_map 2) = right = printer nozzle 0
        let pem = [1, 0]
        let diameters = PrinterSync.mapNozzleDiameters(["0.2", "0.4"], physicalExtruderMap: pem)
        XCTAssertEqual(diameters, [1: 0.2, 0: 0.4])

        // Sliced Auto mode with filament_map = [2, 1] -> slot 0 right (0), slot 1 left (1)
        XCTAssertEqual(PrinterSync.resolveFilamentNozzleID(
            slot: 0, extruderCount: 2, sliced: true,
            filamentMapMode: "Auto For Flush", filamentMap: [2, 1], physicalExtruderMap: pem
        ), 0)
        XCTAssertEqual(PrinterSync.resolveFilamentNozzleID(
            slot: 1, extruderCount: 2, sliced: true,
            filamentMapMode: "Auto For Flush", filamentMap: [2, 1], physicalExtruderMap: pem
        ), 1)

        // Unsliced Auto mode must stay unknown on multi-nozzle printers
        XCTAssertNil(PrinterSync.resolveFilamentNozzleID(
            slot: 0, extruderCount: 2, sliced: false,
            filamentMapMode: "Auto For Flush", filamentMap: [2, 1], physicalExtruderMap: pem
        ))

        // Manual mode is trusted even before slicing
        XCTAssertEqual(PrinterSync.resolveFilamentNozzleID(
            slot: 0, extruderCount: 2, sliced: false,
            filamentMapMode: "Manual", filamentMap: [1], physicalExtruderMap: pem
        ), 1)
        XCTAssertEqual(PrinterSync.resolveFilamentNozzleID(
            slot: 0, extruderCount: 2, sliced: false,
            filamentMapMode: "Manual", filamentMap: [2], physicalExtruderMap: pem
        ), 0)

        // Single-nozzle printer always resolves to physical 0
        XCTAssertEqual(PrinterSync.mapNozzleDiameters(["0.4"], physicalExtruderMap: [0]), [0: 0.4])
        XCTAssertEqual(PrinterSync.resolveFilamentNozzleID(
            slot: 0, extruderCount: 1, sliced: false,
            filamentMapMode: "Auto For Flush", filamentMap: nil, physicalExtruderMap: [0]
        ), 0)
        // Printer without explicit physical_extruder_map falls back to identity
        XCTAssertEqual(PrinterSync.mapNozzleDiameters(["0.6", "0.4"], physicalExtruderMap: []), [0: 0.6, 1: 0.4])
        XCTAssertEqual(PrinterSync.resolveFilamentNozzleID(
            slot: 1, extruderCount: 2, sliced: true,
            filamentMapMode: "Manual", filamentMap: [1, 2], physicalExtruderMap: []
        ), 1)
        // Nozzle Manual without filament_map stays unknown on multi-nozzle printers
        // (filament_nozzle_map is 0-based nozzle-group index, not 1-based extruder)
        XCTAssertNil(PrinterSync.resolveFilamentNozzleID(
            slot: 0, extruderCount: 2, sliced: false,
            filamentMapMode: "Nozzle Manual", filamentMap: nil, physicalExtruderMap: pem
        ))
    }

    func testModelFromSerialNumber() {
        XCTAssertEqual(BambuModel.name(serial: "094TEST"), "Bambu Lab H2D")
        XCTAssertEqual(BambuModel.name(serial: "00mTEST"), "Bambu Lab X1 Carbon")
        XCTAssertNil(BambuModel.name(serial: "ZZZTEST"))
        XCTAssertNil(BambuModel.name(serial: ""))
    }

    func testModelsNameTheirConnectionOrNothing() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func host(_ model: String) throws -> String? {
            try decoder.decode(PrinterModelInfo.self, from: Data("""
            {"model":"\(model)","vendor":"Test","nozzle_diameter":"0.4","nozzle_selected":""}
            """.utf8)).host
        }
        XCTAssertEqual(try host("Snapmaker U1"), "moonraker")
        XCTAssertEqual(try host("Prusa MK4S"), "prusaLink")
        XCTAssertNil(try host("Bambu Lab H2D"))
        XCTAssertNil(try host("Invented Printer"))
    }

    func testMultiToolDirectFilamentMappingAndExcessUsedFilaments() {
        // Without single_extruder_multi_material, filament n maps directly to tool n; beyond tool count is nil.
        XCTAssertEqual(PrinterSync.resolveFilamentNozzleID(
            slot: 0, extruderCount: 4, sliced: false, filamentMapMode: nil,
            filamentMap: nil, physicalExtruderMap: [], singleExtruderMultiMaterial: false
        ), 0)
        XCTAssertEqual(PrinterSync.resolveFilamentNozzleID(
            slot: 3, extruderCount: 4, sliced: false, filamentMapMode: nil,
            filamentMap: nil, physicalExtruderMap: [], singleExtruderMultiMaterial: false
        ), 3)
        XCTAssertNil(PrinterSync.resolveFilamentNozzleID(
            slot: 4, extruderCount: 4, sliced: false, filamentMapMode: nil,
            filamentMap: nil, physicalExtruderMap: [], singleExtruderMultiMaterial: false
        ))

        let filaments = (0..<6).map {
            SyncProjectFilament(slot: $0, profileName: nil, material: "PLA", color: nil, nozzleID: $0 < 4 ? $0 : nil)
        }
        let project = Project(
            project: "Test", objects: [], selection: [], plates: [], currentPlate: 0,
            dirty: false, canUndo: false, canRedo: false, onlyGcode: false,
            undoName: "", redoName: "", canceled: nil
        )
        let preset = Preset(
            name: "Toolchanger", label: "Toolchanger", compatible: true, dirty: false,
            system: true, user: false, project: false, selected: true,
            vendor: nil, color: nil, filamentType: nil, printerModel: "Toolchanger",
            nozzleDiameter: nil, bedType: nil
        )
        let ctx = SyncEngineProject(
            project: project, printer: preset, sourceFilaments: [], filaments: filaments,
            nozzleDiameters: [:], bed: nil, bedOverride: nil,
            singleExtruderMultiMaterial: false, toolCount: 4, usedFilamentSlots: [0, 2, 4, 5]
        )
        XCTAssertEqual(ctx.excessFilaments, [4, 5])
        XCTAssertEqual(ctx.excessUsedFilaments, [4, 5])
    }
}
