import Foundation
import XCTest
@testable import PrinterKit

final class BambuCommandTests: XCTestCase {
    func testCommandsAndSequence() throws {
        var encoder = BambuCommand(firstSequenceID: 42)
        let status = try body(encoder.encode(.fullStatus), "pushing")
        XCTAssertEqual(status["command"] as? String, "pushall")
        XCTAssertEqual(status["sequence_id"] as? String, "42")
        XCTAssertEqual(status["version"] as? Int, 1)
        XCTAssertEqual(status["push_target"] as? Int, 1)

        for (request, name) in [(BambuCommand.Request.pause, "pause"), (.resume, "resume"), (.stop, "stop")] {
            let print = try body(encoder.encode(request), "print")
            XCTAssertEqual(print["command"] as? String, name)
            XCTAssertEqual(print["param"] as? String, "")
        }

        let light = try body(encoder.encode(.chamberLight(true)), "system")
        XCTAssertEqual(light["command"] as? String, "ledctrl")
        XCTAssertEqual(light["led_node"] as? String, "chamber_light")
        XCTAssertEqual(light["led_mode"] as? String, "on")
        XCTAssertEqual(light["sequence_id"] as? String, "46")
        XCTAssertEqual(try body(encoder.encode(.chamberLight(false)), "system")["led_mode"] as? String, "off")
    }

    func testPrintOptionsAndInvalidJob() throws {
        var encoder = BambuCommand()
        var job = BambuCommand.PrintJob(fileURL: "file:///sdcard/test%20job.gcode.3mf", name: "test job", plate: 2,
                                        amsMapping: [5, -1, 0], gcodeMD5: String(repeating: "a", count: 32),
                                        options: .init(bedLeveling: false, flowCalibration: true, timelapse: true))
        let print = try body(encoder.encode(.startPrint(job)), "print")
        XCTAssertEqual(print["command"] as? String, "project_file")
        XCTAssertEqual(print["sequence_id"] as? String, "1")
        XCTAssertEqual(print["param"] as? String, "Metadata/plate_2.gcode")
        XCTAssertEqual(print["url"] as? String, job.fileURL)
        XCTAssertEqual(print["md5"] as? String, job.gcodeMD5)
        XCTAssertEqual(print["subtask_name"] as? String, job.name)
        XCTAssertEqual(print["ams_mapping"] as? [Int], [5, -1, 0])
        XCTAssertEqual(print["use_ams"] as? Bool, true)
        XCTAssertEqual(print["bed_leveling"] as? Bool, false)
        XCTAssertEqual(print["flow_cali"] as? Bool, true)
        XCTAssertEqual(print["timelapse"] as? Bool, true)

        job.plate = 0
        XCTAssertThrowsError(try encoder.encode(.startPrint(job))) {
            XCTAssertEqual($0 as? BambuCommand.Failure, .invalidPrintJob)
        }
        XCTAssertEqual(encoder.nextSequenceID, 2)
        job.plate = 1
        job.useAMS = false
        job.amsMapping = []
        let external = try body(encoder.encode(.startPrint(job)), "print")
        XCTAssertEqual(external["use_ams"] as? Bool, false)
        XCTAssertEqual(external["ams_mapping"] as? [Int], [-1])
    }

    private func body(_ data: Data, _ key: String) throws -> [String: Any] {
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(root[key] as? [String: Any])
    }
}
