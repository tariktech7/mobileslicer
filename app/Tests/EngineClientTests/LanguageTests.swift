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

    func testLicenseComesWithTheApp() {
        XCTAssertTrue(LicenseFile.text.contains("GNU AFFERO GENERAL PUBLIC LICENSE"))
        XCTAssertTrue(LicenseFile.text.contains("END OF TERMS AND CONDITIONS"))
    }

    func testProfileNamesOfAllMakers() {
        let x1 = ["Bambu Lab X1 0.2 nozzle", "Bambu Lab X1 0.4 nozzle"]
        XCTAssertEqual(BambuModel.profile(for: "Bambu Lab X1", nozzle: 0.4, among: x1), x1[1])
        XCTAssertEqual(BambuModel.profile(for: "Creality K1", nozzle: 0.6, among: ["Creality K1 (0.4 nozzle)", "Creality K1 (0.6 nozzle)"]), "Creality K1 (0.6 nozzle)")
        XCTAssertEqual(BambuModel.profile(for: "Prusa MK4S HF", nozzle: 0.4, among: ["Prusa MK4S HF0.6 nozzle", "Prusa MK4S HF0.4 nozzle"]), "Prusa MK4S HF0.4 nozzle")
        XCTAssertEqual(BambuModel.profile(for: "SH65 IDRE", nozzle: 0.4, among: ["SH65 IDRE COPY MODE (0.4 nozzle)", "SH65 IDRE (0.4 nozzle)"]), "SH65 IDRE (0.4 nozzle)")
        XCTAssertNil(BambuModel.profile(for: "X", nozzle: 0.4, among: []))
    }
}
