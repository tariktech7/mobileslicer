import XCTest
@testable import EngineClient

final class FileNamingTests: XCTestCase {
    func testKeepsReadableNamesAndRemovesWhatFilesCannotContain() {
        XCTAssertEqual(FileNaming.clean("  Handyhalter Küche ", fallback: "Druck"), "Handyhalter Küche")
        XCTAssertEqual(FileNaming.clean("Halter.gcode.3mf", fallback: "Druck"), "Halter")
        XCTAssertEqual(FileNaming.clean("Halter.3MF", fallback: "Druck"), "Halter")
        XCTAssertEqual(FileNaming.clean("a/b:c\"d\r\nDELE x", fallback: "Druck"), "a-b-c-d--DELE x")
        XCTAssertEqual(FileNaming.clean("../..", fallback: "Druck"), "-")
        XCTAssertEqual(FileNaming.clean(" .. ", fallback: "Druck"), "Druck")
        XCTAssertEqual(FileNaming.clean("", fallback: "Druck"), "Druck")
        XCTAssertLessThanOrEqual(FileNaming.clean(String(repeating: "ü", count: 300), fallback: "x").utf8.count, 120)
    }
}
