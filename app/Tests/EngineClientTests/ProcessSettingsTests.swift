import Foundation
import XCTest
@testable import EngineClient

final class ProcessSettingsTests: XCTestCase {
    func testEveryGeneratedKeyHasExactlyOneDesktopPosition() throws {
        let layout = try ProcessLayout.bundled()
        let keys = layout.entries.map(\.id)
        XCTAssertEqual(layout.pages.map(\.sourceTitle), ["Quality", "Strength", "Speed", "Support", "Multimaterial", "Others"])
        XCTAssertEqual(keys.count, 374)
        XCTAssertEqual(Set(keys).count, 374)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "ProcessSourceKeys", withExtension: "txt"))
        let original = try String(contentsOf: url, encoding: .utf8).split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertEqual(keys, original)
        XCTAssertEqual(keys.first, "layer_height")
        XCTAssertTrue(Set(ProcessFavorites.initial).isSubset(of: Set(keys)))
        XCTAssertTrue(keys.contains("overhang_4_4_speed"))
    }

    func testSearchUsesGermanLabelsKeysAndDesktopPaths() throws {
        let layout = try ProcessLayout.bundled()
        let schema = try definitions()
        let result = layout.search("starke wand", in: schema)
        XCTAssertTrue(result.contains(where: { $0.id == "wall_loops" }))
        XCTAssertTrue(result.first(where: { $0.id == "wall_loops" })?.path.contains("Stärke") == true)
        XCTAssertEqual(layout.search("wall_loops", in: schema).map(\.id), ["wall_loops"])
        XCTAssertEqual(layout.search("kein sinnvoller treffer", in: schema).count, 0)
    }

    func testReorderedFavoritesRoundTripAndEmptyListStayIntact() throws {
        let suite = "ProcessSettingsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var favorites = ProcessFavorites(defaults: defaults)
        XCTAssertEqual(favorites.keys, ProcessFavorites.initial)
        favorites.toggle("initial_layer_print_height")
        favorites.move("initial_layer_print_height", by: -1)
        favorites.toggle("enable_support")
        favorites.save(in: defaults)
        let reopened = ProcessFavorites(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertEqual(reopened, favorites)
        XCTAssertFalse(reopened.keys.contains("enable_support"))
        XCTAssertEqual(reopened.keys.dropLast().last, "initial_layer_print_height")
        XCTAssertEqual(ProcessFavorites(keys: ["a", "b", "a"]).keys, ["a", "b"])
        XCTAssertEqual(ProcessFavorites(keys: []).keys, [])
        ProcessFavorites(keys: []).save(in: defaults)
        XCTAssertTrue(ProcessFavorites(defaults: defaults).keys.isEmpty)
        var partial = ProcessFavorites(keys: ["a", "versteckt", "b"])
        partial.move("a", by: 1, visible: ["a", "b"])
        XCTAssertEqual(partial.keys, ["b", "versteckt", "a"])
    }

    func testSettingsReadNumericModeVisibilityAndLocksFromCore() throws {
        let engine = try configuration()
        let layout = try ProcessLayout.bundled()
        let schema = try definitions()
        XCTAssertEqual(engine.mode, .advanced)
        let wall = try XCTUnwrap(layout.entries.first { $0.id == "wall_loops" })
        let field = try XCTUnwrap(ProcessSetting(entry: wall, settings: engine, schema: schema, applyingMode: true))
        XCTAssertEqual(field.scalar, "3")
        XCTAssertTrue(field.changed)
        XCTAssertFalse(field.enabled)
        let supports = try XCTUnwrap(layout.entries.first { $0.id == "support_type" })
        XCTAssertNil(ProcessSetting(entry: supports, settings: engine, schema: schema, applyingMode: false))
        let pattern = try XCTUnwrap(layout.entries.first { $0.id == "sparse_infill_pattern" })
        XCTAssertNil(ProcessSetting(entry: pattern, settings: engine, schema: schema, applyingMode: true))
        let searchField = try XCTUnwrap(ProcessSetting(entry: pattern, settings: engine, schema: schema, applyingMode: false))
        XCTAssertEqual(searchField.choices.map(\.id), ["gyroid"])
        XCTAssertEqual(searchField.display, "Gyroid")
        XCTAssertThrowsError(try ProcessValueInput.scalar("grid", definition: searchField.definition, choices: searchField.choices))
    }

    func testNumericInputsUseEngineBoundsAndWireUnits() throws {
        let schema = try definitions()
        let height = try XCTUnwrap(schema["layer_height"])
        XCTAssertEqual(try ProcessValueInput.scalar(" 0,25 ", definition: height, choices: []), "0.25")
        XCTAssertThrowsError(try ProcessValueInput.scalar("0,8", definition: height, choices: []))
        XCTAssertThrowsError(try ProcessValueInput.scalar("NaN", definition: height, choices: []))
        let density = try XCTUnwrap(schema["sparse_infill_density"])
        XCTAssertEqual(try ProcessValueInput.scalar("15", definition: density, choices: []), "15%")
        XCTAssertThrowsError(try ProcessValueInput.scalar("105%", definition: density, choices: []))
        let width = try XCTUnwrap(schema["outer_wall_line_width"])
        XCTAssertThrowsError(try ProcessValueInput.scalar("200", definition: width, choices: []))
        XCTAssertEqual(try ProcessValueInput.scalar("200%", definition: width, choices: []), "200%")
    }

    func testWallThicknessFromActualWidthsAndNozzleOnlyWhenKnown() throws {
        let config = try configuration()
        let measured = try XCTUnwrap(ProcessValueInput.wallThickness(settings: config, nozzle: 0.4))
        XCTAssertEqual(measured, 1.24, accuracy: 1e-10)
        XCTAssertNil(ProcessValueInput.wallThickness(settings: config, nozzle: nil))
    }

    private func configuration() throws -> Settings {
        try engineDecoder().decode(Settings.self, from: Data("""
        {
            "type":"print","preset":"Test","mode":1,"dirty":["wall_loops"],"sys_diff":[],
            "enabled":{"wall_loops":false},"visible":{"support_type":false},"labels":{},
            "enums":{"sparse_infill_pattern":["gyroid"]},
            "values":{"wall_loops":"3","line_width":"100%","inner_wall_line_width":"0",
                      "outer_wall_line_width":"0.44","sparse_infill_pattern":"gyroid","support_type":"normal"}
        }
        """.utf8))
    }

    private func definitions() throws -> [String: SettingDefinition] {
        try engineDecoder().decode([String: SettingDefinition].self, from: Data("""
        {
            "wall_loops":{"label":"Wandlinien","type":"int","mode":"simple","min":0,"max":1000,
                          "full_label":"","category":"Stärke","tooltip":"","sidetext":""},
            "support_type":{"label":"Stützentyp","type":"enum","mode":"simple",
                             "full_label":"","category":"Stützen","tooltip":"","sidetext":""},
            "sparse_infill_pattern":{"label":"Füllmuster","type":"enum","mode":"expert","enum_values":["grid","gyroid"],
                                     "enum_labels":["Gitter","Gyroid"],"full_label":"","category":"","tooltip":"","sidetext":""},
            "layer_height":{"label":"Schichthöhe","type":"float","mode":"simple","min":0.05,"max":0.35,
                             "full_label":"","category":"","tooltip":"","sidetext":"mm"},
            "sparse_infill_density":{"label":"Füllung","type":"percent","mode":"simple","min":0,"max":100,
                                      "full_label":"","category":"","tooltip":"","sidetext":"%"},
            "outer_wall_line_width":{"label":"Außenwand","type":"float_or_percent","mode":"advanced",
                                     "min":0,"max":1000,"max_literal":10,
                                     "full_label":"","category":"","tooltip":"","sidetext":"mm oder %"}
        }
        """.utf8))
    }
}
