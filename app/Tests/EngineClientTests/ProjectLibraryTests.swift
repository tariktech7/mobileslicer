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
        XCTAssertTrue(slices.hasToolpaths(on: 1, in: a))
        XCTAssertFalse(slices.hasToolpaths(on: 0, in: b))
        XCTAssertFalse(slices.hasToolpaths(on: 2, in: b))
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
        XCTAssertFalse(slices.hasToolpaths(on: 1, in: project(sliced: false, onlyGcode: true)))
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

    func testStorePreservesCompleteOldStateOnEveryFailure() async throws {
        let initial = ProjectLibrary(folder: folder)
        let id = UUID()
        let old = SavedProject(id: id, name: "Alt", printer: "H2D", plates: 1, changed: Date(timeIntervalSince1970: 100))
        try await initial.store(old) { file, picture in
            try Data("alt-3mf".utf8).write(to: file)
            try Data("alt-png".utf8).write(to: picture)
        }
        let next = SavedProject(id: id, name: "Neu", printer: "X1C", plates: 2, changed: Date(timeIntervalSince1970: 200))
        let home = initial.file(id).deletingLastPathComponent()

        func assertOldIntact() throws {
            let reopened = ProjectLibrary(folder: folder)
            XCTAssertEqual(reopened.projects(), [old])
            XCTAssertEqual(try String(contentsOf: reopened.file(id), encoding: .utf8), "alt-3mf")
            XCTAssertEqual(try String(contentsOf: reopened.picture(id), encoding: .utf8), "alt-png")
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path).sorted(),
                           ["info.json", "picture.png", "project.3mf"])
        }

        // 1. Error while writing 3MF and picture (partial files).
        do {
            try await initial.store(next) { file, picture in
                try Data("halb".utf8).write(to: file)
                try Data("kaputt".utf8).write(to: picture)
                throw Failed()
            }
            XCTFail("Fehler beim Schreiben verschluckt")
        } catch is Failed {}
        try assertOldIntact()

        // 2. Out-of-space error is preserved and leaves the old project untouched.
        do {
            try await initial.store(next) { file, _ in
                try Data("voll".utf8).write(to: file)
                throw CocoaError(.fileWriteOutOfSpace)
            }
            XCTFail("Speicher-voll-Fehler verschluckt")
        } catch let error as CocoaError {
            XCTAssertEqual(error.code, .fileWriteOutOfSpace)
        }
        try assertOldIntact()

        // 3. Empty 3MF file must fail instead of replacing the valid project.
        do {
            try await initial.store(next) { file, picture in
                try Data().write(to: file)
                try Data("neu-png".utf8).write(to: picture)
            }
            XCTFail("Leere 3MF wurde übernommen")
        } catch {}
        try assertOldIntact()

        // 4. Failure right before replacing project.3mf.
        do {
            try await initial.store(next, beforeStep: { if $0 == .beforeMoveFile { throw Failed() } }, write: write("neu-3mf"))
            XCTFail("Fehler vor project.3mf-Umbenennung verschluckt")
        } catch is Failed {}
        try assertOldIntact()

        // 5. Failure right before replacing info.json (after project.3mf was moved) rolls back completely.
        do {
            try await initial.store(next, beforeStep: { if $0 == .beforeMoveInfo { throw Failed() } }, write: write("neu-3mf"))
            XCTFail("Fehler vor info.json-Umbenennung verschluckt")
        } catch is Failed {}
        try assertOldIntact()

        // 6. Failure only while updating the picture keeps the save successful and preserves the old picture.
        try await initial.store(next, beforeStep: { if $0 == .beforeMovePicture { throw Failed() } }) { file, picture in
            try Data("neu-3mf".utf8).write(to: file)
            try Data("neu-png".utf8).write(to: picture)
        }
        let reopenedAfterPictureFailure = ProjectLibrary(folder: folder)
        XCTAssertEqual(reopenedAfterPictureFailure.projects(), [next])
        XCTAssertEqual(try String(contentsOf: reopenedAfterPictureFailure.file(id), encoding: .utf8), "neu-3mf")
        XCTAssertEqual(try String(contentsOf: reopenedAfterPictureFailure.picture(id), encoding: .utf8), "alt-png")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path).sorted(),
                       ["info.json", "picture.png", "project.3mf"])

        // 7. Empty picture write preserves the existing thumbnail while committing the new project.
        let newest = SavedProject(id: id, name: "Neust", printer: "X1C", plates: 2, changed: Date(timeIntervalSince1970: 300))
        try await reopenedAfterPictureFailure.store(newest) { file, picture in
            try Data("neust-3mf".utf8).write(to: file)
            try Data().write(to: picture)
        }
        let reopenedAfterEmptyPicture = ProjectLibrary(folder: folder)
        XCTAssertEqual(reopenedAfterEmptyPicture.projects(), [newest])
        XCTAssertEqual(try String(contentsOf: reopenedAfterEmptyPicture.file(id), encoding: .utf8), "neust-3mf")
        XCTAssertEqual(try String(contentsOf: reopenedAfterEmptyPicture.picture(id), encoding: .utf8), "alt-png")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path).sorted(),
                       ["info.json", "picture.png", "project.3mf"])

        // 8. Brand-new project failing before commit leaves no folder behind.
        let freshID = UUID()
        let fresh = SavedProject(id: freshID, name: "Frisch", printer: nil, plates: 1, changed: Date(timeIntervalSince1970: 400))
        do {
            try await reopenedAfterEmptyPicture.store(fresh, beforeStep: { if $0 == .beforeMoveInfo { throw Failed() } }, write: write("frisch"))
            XCTFail("Fehler bei neuem Projekt verschluckt")
        } catch is Failed {}
        let freshHome = reopenedAfterEmptyPicture.file(freshID).deletingLastPathComponent()
        XCTAssertFalse(FileManager.default.fileExists(atPath: freshHome.path))
        XCTAssertEqual(ProjectLibrary(folder: folder).projects(), [newest])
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
