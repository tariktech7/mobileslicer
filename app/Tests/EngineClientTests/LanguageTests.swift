import XCTest
@testable import EngineClient

final class LanguageTests: XCTestCase {
    func testEnglishIsTheDefaultAndGermanStays() {
        let phrase: Phrase = "Platte \(2)"
        XCTAssertEqual(AppLanguage.current, .english)
        XCTAssertEqual(tr(phrase), "Plate 2")
        XCTAssertEqual(phrase.text(in: .german), "Platte 2")
        XCTAssertEqual(tr(name: "Bearbeiten"), "Edit")
        XCTAssertEqual(tr("Eigener Name"), "Eigener Name")
    }

    func testValuesKeepTheirPlace() {
        let phrase: Phrase = "Achse \("%@") in \("mm")"
        XCTAssertEqual(phrase.text(in: .english), "Axis %@ in mm")
        XCTAssertEqual(phrase.text(in: .german), "Achse %@ in mm")
    }

    /// Every text in the code must have a translation with the same number of values.
    func testAllTextsAreTranslated() throws {
        XCTAssertGreaterThan(AppLanguage.translations.count, 400)
        for (german, english) in AppLanguage.translations {
            XCTAssertEqual(german.components(separatedBy: "%@").count, english.components(separatedBy: "%@").count, german)
        }
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources")
        let files = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        let plain = try Regex(#"tr\("((?:[^"\\]|\\n)+)"\)"#)
        for file in files where file.pathExtension == "swift" {
            for match in try String(contentsOf: file, encoding: .utf8).matches(of: plain) {
                let key = String(match.output[1].substring ?? "").replacingOccurrences(of: "\\n", with: "\n")
                XCTAssertNotNil(AppLanguage.translations[key], "\(file.lastPathComponent): \(key)")
            }
        }
    }
}
