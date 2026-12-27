import XCTest
@testable import PrinterKit

final class HostFilamentsTests: XCTestCase {
    func testLaneNumbersAndUnknownMaterial() {
        let lanes: HostJSON = [
            "a": ["lane": "3", "material": "PETG", "color": "#223344"],
            "b": ["lane": "0", "material": ""],
            "c": ["lane": "2", "color": "oops"],
            "bad": ["lane": "-2", "material": "PLA"]
        ]
        let slots = HostFilaments.lanes(["result": ["value": lanes]])
        XCTAssertEqual(slots.map(\.index), [0, 2, 3])
        XCTAssertEqual(slots.map(\.loaded), [false, nil, true])
        XCTAssertEqual(slots.last?.color, FilamentColor(hex: "223344FF"))
        XCTAssertNil(slots[1].color)
    }

    func testHappyHareOptionalArraysAndUnknownGate() throws {
        let mmu: HostJSON = ["num_gates": 4, "gate": 1, "gate_status": [-1, 2, 0],
                             "gate_color": ["", "FF0000"], "gate_material": ["", "PLA", "stale"]]
        var objects = try MoonrakerObjects(["print_stats", "mmu"])
        XCTAssertTrue(objects.query.contains { $0.name == "mmu" })
        var s = PrinterSnapshot()
        objects.read(["mmu": mmu], into: &s)
        XCTAssertEqual(s.slots.map(\.loaded), [nil, true, false, nil])
        XCTAssertEqual(s.slots.filter(\.active).map(\.index), [1])
        XCTAssertEqual(s.slots[1].material, "PLA")
        XCTAssertNil(s.slots[2].material)
        XCTAssertTrue(HostFilaments.happyHare(["num_gates": Int.max]).isEmpty)
    }

    func testQidiDictionaryAndInvertedButton() throws {
        var objects = try MoonrakerObjects(["print_stats", "save_variables", "box_stepper slot0", "box_stepper slot1"])
        objects.dictionary = .init("[colordict]\n5 = 003399FF\n[fila41]\nfilament = QIDI PETG\n")
        XCTAssertTrue(objects.query.contains { $0.name == "box_stepper slot0" && $0.value == "runout_button" })
        let status: HostJSON = [
            "save_variables": ["variables": ["box_count": 2, "color_slot0": 5, "filament_slot0": 41]],
            "box_stepper slot0": ["runout_button": 0], "box_stepper slot1": ["runout_button": 1]
        ]
        var s = PrinterSnapshot()
        objects.read(status, into: &s)
        XCTAssertEqual(s.slots.count, 8)
        XCTAssertEqual(s.slots.first?.material, "PETG")
        XCTAssertEqual(s.slots.first?.color, FilamentColor(hex: "003399FF"))
        XCTAssertEqual(s.slots.first?.loaded, true)
        XCTAssertEqual(s.slots[1].loaded, false)
        XCTAssertNil(s.slots[2].loaded)
        XCTAssertEqual(s.slots[4].unit, 1)
    }

    func testSnapmakerSubtypesAndRGBA() throws {
        var objects = try MoonrakerObjects(["print_stats", "print_task_config", "filament_detect"])
        var s = PrinterSnapshot()
        let config: HostJSON = ["filament_exist": [true, false, true, true], "filament_type": ["pa", "abs", "PLA"],
                                "filament_sub_type": ["CF", "NONE", "SNAPSPEED"], "filament_color_rgba": ["#FFCC0080"]]
        objects.read(["print_task_config": config], into: &s)
        XCTAssertEqual(s.slots.map(\.material), ["PA-CF", nil, "PLA HIGH SPEED", nil])
        XCTAssertEqual(s.slots.first?.color, FilamentColor(hex: "FFCC0080"))
        XCTAssertNil(s.slots.last?.color)
    }
}
