import XCTest
@testable import EngineClient

final class ProjectLibraryTests: XCTestCase {
    private struct Failed: Error {}
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("library-\(UUID().uuidString)")
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func project(name: String = "Test", object: String? = "Block", plate: Int = 0,
                         sliced: Bool = true, onlyGcode: Bool = false, canceled: Bool = false) -> Project {
        let objects = object.map {
            [Project.Object(name: $0, printable: true, instances: [], volumes: [], size: [10, 10, 10],
                            extruder: 1, facets: 12)]
        } ?? []
        let plates = ["A", "B"].map {
            Project.Plate(name: $0, count: objects.count, locked: false, outside: false, sliced: sliced)
        }
        return Project(project: name, objects: objects, selection: [], plates: plates, currentPlate: plate,
                       dirty: false, canUndo: false, canRedo: false, onlyGcode: onlyGcode,
                       undoName: "", redoName: "", canceled: canceled)
    }

    func testCanceledOpenOnlyKeepsIdentityForTheSameDocument() {
        let before = project()
        XCTAssertTrue(project(plate: 1, sliced: false, canceled: true).matchesDocument(before))
        XCTAssertFalse(project(object: nil, canceled: true).matchesDocument(before))
        XCTAssertFalse(project(name: "Anderes Projekt").matchesDocument(before))
        XCTAssertFalse(project(object: "Ring").matchesDocument(before))
        XCTAssertFalse(before.matchesDocument(nil))
    }

    func testOnlyPreviouslySavedDocumentsAreSavedEmpty() {
        let empty = project(object: nil)
        XCTAssertFalse(empty.shouldAutosave(alreadySaved: false))
        XCTAssertTrue(empty.shouldAutosave(alreadySaved: true))
        XCTAssertTrue(project().shouldAutosave(alreadySaved: false))
        XCTAssertFalse(project(onlyGcode: true).shouldAutosave(alreadySaved: true))
    }

    func testSlicingBAfterAnEditDoesNotReleaseOldToolpathsForA() {
        var slices = PlateSlices()
        let a = project(plate: 0), b = project(plate: 1)
        XCTAssertTrue(slices.hasToolpaths(in: a))
        XCTAssertTrue(slices.hasToolpaths(in: b))
        slices.invalidate()
        XCTAssertFalse(slices.hasToolpaths(in: a))
        XCTAssertFalse(slices.hasToolpaths(in: b))
        slices.finished(1)
        XCTAssertTrue(slices.hasToolpaths(in: b))
        XCTAssertFalse(slices.hasToolpaths(in: a))
        slices.finished(0)
        XCTAssertTrue(slices.hasToolpaths(in: a))
        XCTAssertTrue(slices.hasToolpaths(in: b))
        slices.invalidate()
        XCTAssertFalse(slices.hasToolpaths(in: b))
    }

    func testCoreAndLocalSliceMustBothBeCurrent() {
        var slices = PlateSlices()
        XCTAssertTrue(slices.hasToolpaths(in: project(sliced: false, onlyGcode: true)))
        XCTAssertFalse(slices.hasToolpaths(in: project(plate: 3)))
        slices.invalidate()
        slices.finished(0)
        XCTAssertFalse(slices.hasToolpaths(in: project(sliced: false)))
        XCTAssertTrue(PlateSlices().hasToolpaths(in: project(plate: 1)))
    }

    private func write(_ text: String) -> (URL, URL) async throws -> Void {
        { file, picture in
            try Data(text.utf8).write(to: file)
            try Data("png".utf8).write(to: picture)
        }
    }

    func testKeepsTheLastGoodVersionAndSortsByDate() async throws {
        let library = ProjectLibrary(folder: folder)
        XCTAssertEqual(library.projects(), [])
        let old = SavedProject(id: UUID(), name: "Alt", printer: nil, plates: 1, changed: Date(timeIntervalSince1970: 100))
        var new = SavedProject(id: UUID(), name: "Neu", printer: "H2D", plates: 2, changed: Date(timeIntervalSince1970: 200))
        try await library.store(new, write: write("eins"))
        try await library.store(old, write: write("alt"))
        XCTAssertEqual(library.projects(), [new, old])

        new.changed = Date(timeIntervalSince1970: 300)
        try await library.store(new, write: write("zwei"))
        XCTAssertEqual(try String(contentsOf: library.file(new.id), encoding: .utf8), "zwei")
        XCTAssertTrue(FileManager.default.fileExists(atPath: library.picture(new.id).path))

        // Writing fails half way: the last good file and its date stay.
        do {
            try await library.store(SavedProject(id: new.id, name: "Kaputt", printer: nil, plates: 1)) { file, _ in
                try Data("halb".utf8).write(to: file)
                throw Failed()
            }
            XCTFail("Fehler verschluckt")
        } catch is Failed {}
        XCTAssertEqual(library.projects(), [new, old])
        XCTAssertEqual(try String(contentsOf: library.file(new.id), encoding: .utf8), "zwei")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: library.file(new.id).deletingLastPathComponent().path).sorted(),
                       ["info.json", "picture.png", "project.3mf"])

        try library.setName(of: new.id, to: "Halter")
        XCTAssertEqual(library.projects().map(\.name), ["Halter", "Alt"])
        XCTAssertEqual(library.projects().first?.changed, new.changed)
        XCTAssertEqual(FileNaming.unused("Neu", among: ["Alt"]), "Neu")
        XCTAssertEqual(FileNaming.unused("Neu", among: ["Neu", "Neu 2"]), "Neu 3")

        try library.delete(new.id)
        XCTAssertEqual(library.projects(), [old])
    }

    func testASliceWarningTellsWhetherSupportHelps() throws {
        for (json, expected) in [(#"{"state":"warning","plate":1,"text":"x","level":0,"needs_support":true}"#, true),
                                 (#"{"state":"warning","plate":1,"text":"x"}"#, false)] {
            guard case .sliceWarning(let plate, let text, let support) = try EngineEvent(kind: "slice", data: Data(json.utf8)) else {
                return XCTFail("Kein Hinweis")
            }
            XCTAssertEqual(plate, 1); XCTAssertEqual(text, "x"); XCTAssertEqual(support, expected)
        }
    }
}
