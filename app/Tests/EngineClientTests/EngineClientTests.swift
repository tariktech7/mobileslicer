import Foundation
import XCTest
@testable import EngineClient

private struct TestCore: EngineTransport {
    let respond: @Sendable (String, [String: JSONValue]) throws -> String
    func initialize(resources: String, data: String, language: String, host: EngineHost) throws -> Data {
        XCTAssertFalse(Thread.isMainThread)
        return Data(#"{"ok":{"version":"test","language":"de","first_run":false,"error":""}}"#.utf8)
    }
    func call(_ command: String, arguments: Data) throws -> Data {
        XCTAssertFalse(Thread.isMainThread)
        return Data(try respond(command, JSONDecoder().decode([String: JSONValue].self, from: arguments)).utf8)
    }
}

final class EngineClientTests: XCTestCase, @unchecked Sendable {
    private func client(_ respond: @escaping @Sendable (String, [String: JSONValue]) throws -> String) async throws -> EngineClient {
        let root = URL(fileURLWithPath: "/test")
        return try await EngineClient(transport: TestCore(respond: respond), resources: root, data: root,
                                      host: EngineHost(event: { _ in }, ask: { _ in [:] }))
    }

    func testLoadSaveAndHistory() async throws {
        let engine = try await client { command, args in
            switch command {
            case "project.load":
                XCTAssertEqual(args["paths"], .array([.string("/test/Teil.3MF")]))
                XCTAssertEqual(args["names"], .array([.string("Teil.3MF")]))
                XCTAssertEqual(args["new_project"], args["load_config"])
            case "project.save": XCTAssertEqual(args["name"], .string("Teil.3MF"))
            case "plate.select": XCTAssertEqual(args["plate"], .integer(0))
            case "project.undo": XCTAssertTrue(args.isEmpty)
            default: XCTFail(command)
            }
            return #"{"ok":{"project":"Teil","objects":[],"selection":[],"plates":[{"name":"A","count":0,"locked":false,"sliced":false,"outside":false}],"current_plate":0,"dirty":false,"can_undo":true,"can_redo":false,"undo_name":"Move","redo_name":"","only_gcode":false}}"#
        }
        let file = URL(fileURLWithPath: "/test/Teil.3MF")
        let project = try await engine.open(file)
        XCTAssertEqual(project.plates.first?.name, "A")
        _ = try await engine.importModels([file])
        _ = try await engine.selectPlate(0)
        _ = try await engine.save(to: file)
        _ = try await engine.undo()
    }

    func testModelFormatsRecognizeLocalFilesCaseInsensitively() {
        let expected: [(String, ModelFormat)] = [
            ("stl", .stl), ("3MF", .threeMF), ("STEP", .step), ("stp", .step), ("obj", .obj),
            ("AMF", .amf), ("gLb", .glb), ("FBX", .fbx), ("drc", .drc), ("SvG", .svg)
        ]
        let file = URL(fileURLWithPath: "/test/Teil")
        for (ext, format) in expected {
            XCTAssertEqual(ModelFormat(file: file.appendingPathExtension(ext)), format)
            XCTAssertTrue(ModelFormat.fileExtensions.contains(ext.lowercased()))
        }
        XCTAssertNil(ModelFormat(file: file.appendingPathExtension("pdf")))
        XCTAssertNil(ModelFormat(file: file))
        XCTAssertNil(URL(string: "https://example.invalid/part.glb").flatMap(ModelFormat.init(file:)))
    }

    func testOpenPropagatesCoreLoadError() async throws {
        let engine = try await client { command, _ in
            XCTAssertEqual(command, "project.load")
            return #"{"error":"Testdatei nicht lesbar"}"#
        }
        do {
            _ = try await engine.open(URL(fileURLWithPath: "/test/defekt.stl"))
            XCTFail("Fehlgeschlagener Import übernommen")
        } catch { XCTAssertEqual(error as? EngineError, .core("Testdatei nicht lesbar")) }
    }

    func testActivePrinterModelRequiresInstalledProfile() async throws {
        for installed in [true, false] {
            let engine = try await client { command, _ in
                switch command {
                case "presets.state":
                    let printer = #"{"name":"Test","label":"Test","compatible":true,"dirty":false,"system":true,"user":false,"project":false,"printer_model":"MODEL-A"}"#
                    return #"{"ok":{"printer":\#(printer),"print":\#(printer),"filament":\#(printer),"filaments":[],"technology":"FFF","extruders":1}}"#
                case "guide.open": return #"{"ok":{}}"#
                case "guide.message":
                    let selected = installed ? "0.4" : ""
                    let script = #"HandleStudio({"response":{"model":[{"model":"MODEL-A","vendor":"Test","nozzle_diameter":"0.4","nozzle_selected":"\#(selected)"}],"filament":{}}})"#
                    let data = try JSONEncoder().encode(["ok": ["scripts": [script]]])
                    return String(decoding: data, as: UTF8.self)
                default: throw EngineError.invalidArgument
                }
            }
            let model = try await engine.activePrinterModel()
            XCTAssertEqual(model, installed ? "MODEL-A" : nil)
        }
    }

    func testCutAsPartsOnlyWithBothHalves() async throws {
        for (upper, lower, parts) in [(true, true, true), (true, true, false), (true, false, true), (false, true, true)] {
            let engine = try await client { command, args in
                if command == "gizmo.cut_set" { return #"{"ok":{"valid":true,"z":10}}"# }
                XCTAssertEqual(command, "gizmo.cut_perform")
                XCTAssertEqual(args["keep_upper"], .bool(upper))
                XCTAssertEqual(args["keep_lower"], .bool(lower))
                XCTAssertEqual(args["keep_as_parts"], .bool(upper && lower && parts))
                return #"{"ok":{"project":"Test","objects":[],"selection":[],"plates":[],"current_plate":0,"dirty":true,"can_undo":true,"can_redo":false,"undo_name":"Cut","redo_name":"","only_gcode":false}}"#
            }
            _ = try await engine.cut(height: 10, upper: upper, lower: lower, asParts: parts)
        }
    }

    func testPlateMetadataPreservesSlice() async throws {
        let engine = try await client { command, args in
            XCTAssertEqual(command, "plate.set")
            XCTAssertEqual(args["plate"], .integer(0))
            XCTAssertEqual(args["locked"], .bool(true))
            XCTAssertEqual(args["name"], .string("Testplatte"))
            return #"{"ok":{"project":"Test","objects":[],"selection":[],"plates":[{"name":"Testplatte","count":1,"locked":true,"sliced":true,"outside":false}],"current_plate":0,"dirty":true,"can_undo":true,"can_redo":false,"undo_name":"Rename","redo_name":"","only_gcode":false}}"#
        }
        let updated = try await engine.updatePlate(0, name: "Testplatte", locked: true)
        XCTAssertTrue(PlateSlices().hasToolpaths(in: updated))
    }

    func testProfileSettingsAndIndexedChange() async throws {
        let engine = try await client { cmd, args in
            if cmd == "config.schema" {
                return #"{"ok":{"layer_height":{"type":"float","label":"Schicht","full_label":"","category":"Qualität","tooltip":"","sidetext":"mm","mode":"simple","min":0.05,"max":0.3}}}"#
            }
            XCTAssertEqual(args["type"], .string("print"))
            XCTAssertEqual(args["key"], .string("layer_height"))
            if cmd == "config.set" { XCTAssertEqual(args["value"], .string("0.2")) }
            else { XCTAssertEqual(cmd, "config.reset"); XCTAssertEqual(args["to"], .string("saved")) }
            return #"{"ok":{"type":"print","preset":"P","mode":"simple","dirty":["line_width#0"],"sys_diff":[],"values":{"layer_height":"0.2","line_width":["0.4"]},"enabled":{},"visible":{},"labels":{}}}"#
        }
        let schema = try await engine.schema()
        XCTAssertEqual(schema["layer_height"]?.type, .float)
        XCTAssertEqual(schema["layer_height"]?.max, 0.3)
        let settings = try await engine.set(.process, key: "layer_height", value: .scalar("0.2"))
        XCTAssertTrue(settings.isChanged("line_width", index: 0))
        XCTAssertEqual(settings.values["line_width"] ?? nil, .vector(["0.4"]))
        _ = try await engine.reset(.process, key: "layer_height")
    }

    func testSettingsModeAndObjectSettingsUseCoreArguments() async throws {
        let engine = try await client { command, args in
            if command == "config.set_mode" {
                XCTAssertEqual(args, ["mode": .string("expert")])
                return #"{"ok":true}"#
            }
            XCTAssertEqual(args["obj"], .integer(2))
            XCTAssertEqual(args["vol"], .integer(0))
            switch command {
            case "objconfig.get":
                XCTAssertNil(args["key"])
            case "objconfig.set":
                XCTAssertEqual(args["key"], .string("wall_loops"))
                XCTAssertEqual(args["value"], .string("3"))
            case "objconfig.reset":
                XCTAssertEqual(args["key"], .string("wall_loops"))
            default:
                XCTFail(command)
            }
            return #"{"ok":{"type":"print","preset":"P","mode":2,"item":"part","dirty":[],"sys_diff":["wall_loops"],"values":{"wall_loops":"3"},"enabled":{},"visible":{},"labels":{}}}"#
        }
        try await engine.setSettingsMode(.expert)
        let part = Selection(object: 2, volume: 0)
        let current = try await engine.objectSettings(part)
        XCTAssertEqual(current.mode, .expert)
        XCTAssertEqual(current.item, "part")
        _ = try await engine.setObjectSetting(part, key: "wall_loops", value: .scalar("3"))
        _ = try await engine.resetObjectSetting(part, key: "wall_loops")
    }

    func testPrinterSyncReadsPlateOverrideAndManualNozzleMapFromEngine() async throws {
        let engine = try await client { command, args in
            switch command {
            case "project.state":
                return #"{"ok":{"project":"Test","objects":[],"selection":[],"plates":[{"name":"Platte 1","count":0,"locked":false,"sliced":false,"outside":false}],"current_plate":0,"dirty":false,"can_undo":false,"can_redo":false,"undo_name":"","redo_name":"","only_gcode":false}}"#
            case "presets.state":
                let printer = #"{"name":"Drucker Test","label":"Drucker Test","compatible":true,"dirty":false,"system":true,"user":false,"project":false,"printer_model":"MODEL-TEST","bed_type":{"value":1,"types":[{"value":1,"label":"Glatt"},{"value":2,"label":"Texturiert"}],"enabled":true}}"#
                return ##"{"ok":{"printer":\##(printer),"print":\##(printer),"filament":\##(printer),"filaments":[{"name":"PLA","label":"PLA","type":"PLA","color":"#25804A","compatible":true,"mixed":false}],"technology":"FFF","extruders":2}}"##
            case "config.get":
                XCTAssertEqual(args["type"], .string("printer"))
                return #"{"ok":{"type":"printer","preset":"P","mode":1,"dirty":[],"sys_diff":[],"values":{"nozzle_diameter":["0.4","0.2"],"physical_extruder_map":["1","0"]},"enabled":{},"visible":{},"labels":{}}}"#
            case "plate.get":
                XCTAssertEqual(args["plate"], .integer(0))
                return #"{"ok":{"config":{"curr_bed_type":"Test Textured","filament_map_mode":"Manual","filament_map":"1","filament_nozzle_map":"0"}}}"#
            case "config.schema":
                return #"{"ok":{"curr_bed_type":{"type":"enum","label":"Platte","full_label":"","category":"","tooltip":"","sidetext":"","mode":"simple","enum_values":["Test Smooth","Test Textured"]}}}"#
            default:
                throw EngineError.invalidArgument
            }
        }
        let state = try await engine.syncProject()
        XCTAssertEqual(state.bed, 2)
        // H2D-Mapping: physical_extruder_map = [1, 0] -> Orca 0 (links) = Drucker 1, Orca 1 (rechts) = Drucker 0
        XCTAssertEqual(state.nozzleDiameters, [1: 0.4, 0: 0.2])
        XCTAssertEqual(state.filaments.first?.nozzleID, 1)
        XCTAssertEqual(state.printer.printerModel, "MODEL-TEST")
    }

    func testSliceEventsAndExport() async throws {
        let engine = try await client { cmd, args in
            switch cmd {
            case "slice.start": return args["plate"] == .integer(-1) ? #"{"ok":{"canceled":true}}"# : #"{"ok":true}"#
            case "slice.cancel": return #"{"ok":true}"#
            case "project.export_sliced":
                XCTAssertEqual(args["plate"], .integer(1))
                XCTAssertEqual(args["path"], .string("/a.gcode.3mf"))
                return #"{"ok":null}"#
            default: throw EngineError.invalidArgument
            }
        }
        let start = try await engine.slice(plate: 1)
        XCTAssertEqual(start, .started)
        let progress = Data(#"{"plate":1,"state":"progress","percent":42,"text":"Wände"}"#.utf8)
        guard case .sliceProgress(1, 42, _) = try EngineEvent(kind: "slice", data: progress) else { return XCTFail() }
        let done = Data(#"{"plate":1,"state":"done","time":65,"weight":2.4,"filament_m":0.8,"cost":0.1}"#.utf8)
        guard case .sliceDone(let result) = try EngineEvent(kind: "slice", data: done) else { return XCTFail() }
        XCTAssertEqual(result.filamentM, 0.8)
        try await engine.export(.sliced3MF(plate: 1), to: URL(fileURLWithPath: "/a.gcode.3mf"))
        let canceled = try await engine.slice(plate: nil)
        XCTAssertEqual(canceled, .canceled)
        _ = try await engine.cancelSlice()
    }

    func testSeparateQuestionAndErrorChannels() async throws {
        let host = EngineHost(event: { _ in }, ask: { question in
            guard case .message(let dialog) = question else { XCTFail(); return [:] }
            XCTAssertEqual(dialog.checkbox, "Ablegen")
            return ["id": .integer(7)]
        })
        let question = Data(#"{"kind":"message","message":"Weiter?","checkbox":"Ablegen","buttons":[{"id":7,"label":"Ja"}]}"#.utf8)
        XCTAssertEqual(try host.answer(json: question), Data(#"{"id":7}"#.utf8))
        let engine = try await client { _, _ in #"{"error":"Dateifehler"}"# }
        do {
            _ = try await engine.project()
            XCTFail()
        } catch { XCTAssertEqual(error as? EngineError, .core("Dateifehler")) }
    }
}
