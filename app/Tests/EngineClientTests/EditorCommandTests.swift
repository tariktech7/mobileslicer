import Foundation
import XCTest
@testable import EngineClient

final class EditorCommandTests: XCTestCase {
    func testLockedScalePreservesProportionsAndAcceptsDecimalComma() throws {
        let scale = try TransformTool.scale.values(["125", "300,5", "75"], initial: [125, 150.25, 75],
                                                  axis: .y, locked: true)
        XCTAssertEqual(scale.x, 2.5, accuracy: 1e-10)
        XCTAssertEqual(scale.y, 3.005, accuracy: 1e-10)
        XCTAssertEqual(scale.z, 1.5, accuracy: 1e-10)
    }

    func testMillimetresBecomePercentages() throws {
        // 35.2 mm at 100 % and 70.4 mm at 200 % are the same shape.
        let percent = try TransformTool.percentages(["17,6", "70.4", "35.2"], size: [35.2, 70.4, 35.2], scale: [100, 200, 100])
        XCTAssertEqual(percent.compactMap(Double.init), [50, 200, 100])
        XCTAssertThrowsError(try TransformTool.percentages(["0", "1", "1"], size: [1, 1, 1], scale: [100, 100, 100]))
        XCTAssertThrowsError(try TransformTool.percentages(["1", "1", "1"], size: [0, 1, 1], scale: [100, 100, 100]))
    }

    func testEditedScaleSurvivesBothUnitChanges() throws {
        let size = [20.0, 40, 60], scale = [100.0, 200, 150]
        let mm = try TransformTool.millimetres(["150", "200", "150"], size: size, scale: scale, lockedAxis: .x)
        XCTAssertEqual(mm.compactMap(Double.init), [30, 60, 90])
        let percent = try TransformTool.percentages(mm, size: size, scale: scale, lockedAxis: .x)
        XCTAssertEqual(percent.compactMap(Double.init), [150, 300, 225])
        let result = try TransformTool.scale.values(percent, initial: scale, axis: .x, locked: true)
        XCTAssertEqual(result, SIMD3<Double>(1.5, 3, 2.25))
    }

    func testFreeScaleAxesConvertIndependently() throws {
        let size = [20.0, 40, 60], scale = [100.0, 200, 150]
        let percent = try TransformTool.percentages(["30", "10", "15,0"], size: size, scale: scale)
        XCTAssertEqual(percent.compactMap(Double.init), [150, 50, 37.5])
        let mm = try TransformTool.millimetres(percent, size: size, scale: scale)
        XCTAssertEqual(mm.compactMap(Double.init), [30, 10, 15])
        let locked = try TransformTool.millimetres(["100", "300", "150"], size: size, scale: scale, lockedAxis: .y)
        XCTAssertEqual(locked.compactMap(Double.init), [30, 60, 90])
    }

    func testScaleConversionRejectsIncompleteNumbersAndInvalidReferenceSizes() {
        let scale = [100.0, 100, 100], fields = ["100", "100", "100"]
        for invalid in ["", "-", "0", "nan", "inf"] {
            XCTAssertThrowsError(try TransformTool.millimetres([invalid, "100", "100"], size: scale, scale: scale))
        }
        XCTAssertThrowsError(try TransformTool.millimetres(fields, size: scale, scale: [0, 100, 100]))
        XCTAssertThrowsError(try TransformTool.millimetres(fields, size: [20, 20], scale: scale))
        XCTAssertThrowsError(try TransformTool.percentages(fields, size: [20, .infinity, 20], scale: scale))
    }

    func testTransformsRejectInvalidValues() {
        for invalid in ["NaN", "inf", "0", "-1", "abc"] {
            XCTAssertThrowsError(try TransformTool.scale.values([invalid, "100", "100"], initial: [100, 100, 100],
                                                                axis: .x, locked: false))
        }
    }

    func testViewportHitRetainsInstanceAndFace() throws {
        let hit = try ViewportPick(json: #"{"hit":true,"obj":2,"inst":1,"plate":3,"flatten":{"obj":2,"inst":1,"normal":[0,0,-1]}}"#)
        XCTAssertEqual(hit.selection, Selection(object: 2, instance: 1))
        XCTAssertEqual(hit.plate, 3)
        XCTAssertEqual(hit.face?.normal, [0, 0, -1])
        XCTAssertNil(try ViewportPick(json: #"{"hit":false}"#).selection)
    }

    func testPreviewDecodesCoreRangesAndLegend() throws {
        let json = #"{"loaded":true,"plate":0,"layers":[0.2,0.4],"layer_range":[0,1],"view_range":[2,4],"full_range":[0,9],"legend":{"view_types":[{"id":2,"name":"Speed"}],"sections":[{"rows":[{"cols":["Perimeter"]}]}]}}"#
        let preview = try ToolpathPreview.decode(Data(json.utf8))
        XCTAssertEqual(preview.layerRange, [0, 1])
        XCTAssertEqual(preview.legend?.viewTypes.first?.id, 2)
        XCTAssertEqual(preview.legend?.sections.first?.rows?.first?.cols, ["Perimeter"])

        let command = try XCTUnwrap(try ViewportAction.moves(2...4).previewJSON())
        XCTAssertEqual(try JSONDecoder().decode([String: [Int]].self, from: Data(command.utf8)), ["view_range": [2, 4]])
    }
}
