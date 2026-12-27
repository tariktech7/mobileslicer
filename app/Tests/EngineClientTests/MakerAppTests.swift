import XCTest
@testable import EngineClient

final class MakerAppTests: XCTestCase {
    func testEveryPrinterGetsItsMakersApp() {
        for (model, name) in ["Bambu Lab H2D": "Bambu Handy", "Prusa XL 5T": "Prusa", "Anycubic Kobra S1": "Anycubic",
                              "Creality K1 Max": "Creality Cloud", "Elegoo Centauri Carbon 2": "ELEGOO Matrix",
                              "Flashforge Creator 5": "Flash Studio", "Snapmaker U1": "Snapmaker", "Qidi Q2": "QIDI Maker",
                              "Anker M5C": "Anker Make", "Raise3D Pro3": "RaiseCloud"] {
            XCTAssertEqual(MakerApp.app(forModel: model)?.name, name, model)
        }
    }

    func testNoButtonWithoutAMatchingApp() {
        for model in [nil, "", "Voron 2.4 300", "Sovol SV08", "Elegoo Neptune 4", "Anycubic Kobra 2 Neo", "Prusament"] {
            XCTAssertNil(MakerApp.app(forModel: model), model ?? "nil")
        }
    }

    func testAddresses() {
        XCTAssertEqual(MakerApp.bambu.bundleID, "bbl.intl.bambulab.com")
        XCTAssertEqual(MakerApp.bambu.store.absoluteString, "https://apps.apple.com/app/id1625671285")
        XCTAssertEqual(MakerApp.bambu.universalLinks.first?.absoluteString, "https://bambulab.com/en/bambuhandy/applink/")
        XCTAssertTrue(MakerApp.bambu.universalLinks.allSatisfy { $0.scheme == "https" })
        XCTAssertEqual(MakerApp.app(forModel: "Anycubic Kobra X")?.universalLinks.first?.absoluteString, "https://cloud-universe.anycubic.com/download/")
    }
}
