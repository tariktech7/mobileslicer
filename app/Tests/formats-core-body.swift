        // Opens one file per format against the real core. The models are made here, nothing foreign lies in the project.
        // Inserted by app/check-editor.sh (MS_BODY). Not covered: FBX and DRC, they cannot be written in a few lines.
        let place = FileManager.default.temporaryDirectory.appendingPathComponent("formate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        func corners(_ x: Double, _ y: Double, _ z: Double) -> [[Double]] {
            [[0, 0, 0], [x, 0, 0], [x, y, 0], [0, y, 0], [0, 0, z], [x, 0, z], [x, y, z], [0, y, z]]
        }
        /// Corner numbers of the six sides, seen from outside against the clock.
        let sides = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]]
        let triangles = sides.flatMap { [[$0[0], $0[1], $0[2]], [$0[0], $0[2], $0[3]]] }

        func obj(colored: Bool) -> Data {
            let points = corners(20, 20, 20).enumerated().map { index, p in
                "v \(p[0]) \(p[1]) \(p[2])" + (colored ? (index < 4 ? " 1 0 0" : " 0 0 1") : "")
            }
            return Data((points + triangles.map { "f " + $0.map { "\($0 + 1)" }.joined(separator: " ") }).joined(separator: "\n").utf8)
        }
        func amf() -> Data {
            let points = corners(20, 20, 20).map { "<vertex><coordinates><x>\($0[0])</x><y>\($0[1])</y><z>\($0[2])</z></coordinates></vertex>" }.joined()
            let faces = triangles.map { "<triangle><v1>\($0[0])</v1><v2>\($0[1])</v2><v3>\($0[2])</v3></triangle>" }.joined()
            return Data("<?xml version=\"1.0\"?><amf unit=\"millimeter\"><object id=\"0\"><mesh><vertices>\(points)</vertices><volume>\(faces)</volume></mesh></object></amf>".utf8)
        }
        func glb() -> Data {
            func words(_ values: [UInt32]) -> Data { values.reduce(into: Data()) { data, value in withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } } }
            let index = words(triangles.flatMap { $0 }.map(UInt32.init))
            let binary = index + words(corners(20, 20, 20).flatMap { $0 }.map { Float($0).bitPattern })
            var json = "{\"asset\":{\"version\":\"2.0\"},\"scene\":0,\"scenes\":[{\"nodes\":[0]}],\"nodes\":[{\"mesh\":0}],"
                + "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":1},\"indices\":0}]}],\"buffers\":[{\"byteLength\":\(binary.count)}],"
                + "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":\(index.count)},{\"buffer\":0,\"byteOffset\":\(index.count),\"byteLength\":96}],"
                + "\"accessors\":[{\"bufferView\":0,\"componentType\":5125,\"count\":36,\"type\":\"SCALAR\"},"
                + "{\"bufferView\":1,\"componentType\":5126,\"count\":8,\"type\":\"VEC3\",\"min\":[0,0,0],\"max\":[20,20,20]}]}"
            while json.utf8.count % 4 != 0 { json += " " }
            return words([0x46546C67, 2, UInt32(28 + json.utf8.count + binary.count), UInt32(json.utf8.count), 0x4E4F534A]) + Data(json.utf8)
                + words([UInt32(binary.count), 0x004E4942]) + binary
        }
        /// A box as exact solid: points, edges, planes, faces, shell.
        func stepFile(_ x: Double, _ y: Double, _ z: Double) -> Data {
            var lines: [String] = []
            func add(_ text: String) -> String { lines.append("#\(lines.count + 1)=\(text);"); return "#\(lines.count)" }
            func triple(_ v: [Double]) -> String { "(" + v.map { String(format: "%.4f", $0) }.joined(separator: ",") + ")" }
            func minus(_ a: [Double], _ b: [Double]) -> [Double] { zip(a, b).map { $0 - $1 } }
            func unit(_ v: [Double]) -> [Double] { let l = (v[0] * v[0] + v[1] * v[1] + v[2] * v[2]).squareRoot(); return v.map { $0 / l } }
            func cross(_ a: [Double], _ b: [Double]) -> [Double] { [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]] }
            let p = corners(x, y, z)
            let points = p.map { add("CARTESIAN_POINT('',\(triple($0)))") }
            let vertices = points.map { add("VERTEX_POINT('',\($0))") }
            var edges: [String: String] = [:]
            for side in sides {
                for k in 0..<4 {
                    let (a, b) = (side[k], side[(k + 1) % 4])
                    guard edges["\(a)-\(b)"] == nil, edges["\(b)-\(a)"] == nil else { continue }
                    let direction = add("DIRECTION('',\(triple(unit(minus(p[b], p[a])))))")
                    let line = add("LINE('',\(points[a]),\(add("VECTOR('',\(direction),1.)")))")
                    edges["\(a)-\(b)"] = add("EDGE_CURVE('',\(vertices[a]),\(vertices[b]),\(line),.T.)")
                }
            }
            let faces = sides.map { side -> String in
                let loop = (0..<4).map { k -> String in
                    let (a, b) = (side[k], side[(k + 1) % 4])
                    if let edge = edges["\(a)-\(b)"] { return add("ORIENTED_EDGE('',*,*,\(edge),.T.)") }
                    return add("ORIENTED_EDGE('',*,*,\(edges["\(b)-\(a)"]!),.F.)")
                }
                let bound = add("FACE_OUTER_BOUND('',\(add("EDGE_LOOP('',(\(loop.joined(separator: ","))))")),.T.)")
                let along = unit(minus(p[side[1]], p[side[0]]))
                let normal = cross(along, unit(minus(p[side[3]], p[side[0]])))
                let axis = add("AXIS2_PLACEMENT_3D('',\(points[side[0]]),\(add("DIRECTION('',\(triple(normal)))")),\(add("DIRECTION('',\(triple(along)))")))")
                return add("ADVANCED_FACE('',(\(bound)),\(add("PLANE('',\(axis))")),.T.)")
            }
            let solid = add("MANIFOLD_SOLID_BREP('Quader',\(add("CLOSED_SHELL('',(\(faces.joined(separator: ","))))")))")
            let length = add("(LENGTH_UNIT()NAMED_UNIT(*)SI_UNIT(.MILLI.,.METRE.))")
            let angle = add("(NAMED_UNIT(*)PLANE_ANGLE_UNIT()SI_UNIT($,.RADIAN.))")
            let room = add("(NAMED_UNIT(*)SI_UNIT($,.STERADIAN.)SOLID_ANGLE_UNIT())")
            let exact = add("UNCERTAINTY_MEASURE_WITH_UNIT(LENGTH_MEASURE(1.E-6),\(length),'','')")
            let context = add("(GEOMETRIC_REPRESENTATION_CONTEXT(3)GLOBAL_UNCERTAINTY_ASSIGNED_CONTEXT((\(exact)))GLOBAL_UNIT_ASSIGNED_CONTEXT((\(length),\(angle),\(room)))REPRESENTATION_CONTEXT('','3D'))")
            let zero = add("AXIS2_PLACEMENT_3D('',\(points[0]),\(add("DIRECTION('',(0.,0.,1.))")),\(add("DIRECTION('',(1.,0.,0.))")))")
            let shape = add("ADVANCED_BREP_SHAPE_REPRESENTATION('',(\(zero),\(solid)),\(context))")
            let application = add("APPLICATION_CONTEXT('automotive design')")
            _ = add("APPLICATION_PROTOCOL_DEFINITION('international standard','automotive_design',2000,\(application))")
            let product = add("PRODUCT('Quader','Quader','',(\(add("PRODUCT_CONTEXT('',\(application),'mechanical')"))))")
            let formation = add("PRODUCT_DEFINITION_FORMATION('','',\(product))")
            let definition = add("PRODUCT_DEFINITION('design','',\(formation),\(add("PRODUCT_DEFINITION_CONTEXT('part definition',\(application),'design')")))")
            _ = add("SHAPE_DEFINITION_REPRESENTATION(\(add("PRODUCT_DEFINITION_SHAPE('','',\(definition))")),\(shape))")
            return Data(("ISO-10303-21;\nHEADER;\nFILE_DESCRIPTION((''),'2;1');\nFILE_NAME('','',(''),(''),'','','');\nFILE_SCHEMA(('AUTOMOTIVE_DESIGN'));\nENDSEC;\nDATA;\n"
                + lines.joined(separator: "\n") + "\nENDSEC;\nEND-ISO-10303-21;\n").utf8)
        }
        let svg = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"30mm\" height=\"20mm\" viewBox=\"0 0 30 20\"><rect x=\"0\" y=\"0\" width=\"30\" height=\"20\" fill=\"#000000\"/></svg>".utf8)

        // Answers like the app does: exact mesh for STEP, colours where the model has some.
        nonisolated(unsafe) var asked: [String] = []
        tracker.answer = {
            switch $0 {
            case .stepMesh(let linear, let angle, let split):
                asked.append("step")
                return ["ok": .bool(true), "linear": .number(linear), "angle": .number(angle), "split": .bool(split)]
            case .other("texture_import", let fields):
                asked.append("farben")
                return ["action": .string(fields["ok"] == .bool(true) ? "ok" : "skip")]
            default: return nil
            }
        }
        let all: [(String, Data, [Double]?, String?)] = [
            ("wuerfel.obj", obj(colored: false), [20, 20, 20], nil), ("bunt.OBJ", obj(colored: true), [20, 20, 20], "farben"),
            ("wuerfel.amf", amf(), [20, 20, 20], nil), ("wuerfel.glb", glb(), [20, 20, 20], nil),
            ("quader.step", stepFile(10, 20, 30), [10, 20, 30], "step"), ("quader.STP", stepFile(10, 20, 30), [10, 20, 30], "step"),
            ("rechteck.svg", svg, nil, nil)
        ]
        var broken: [String] = []
        for (name, data, size, question) in all {
            let file = place.appendingPathComponent(name)
            try data.write(to: file)
            asked = []
            _ = try await engine.discardProject()
            do {
                let project = try await engine.importModels([file])
                let got = project.objects.first?.size ?? []
                let right = project.objects.count == 1 && got.count == 3 && (size.map { zip($0, got).allSatisfy { abs($0 - $1) < 0.05 } } ?? (abs(got[0] / got[1] - 1.5) < 0.05))
                step("\(right && (question == nil || asked == [question!]) ? "OK   " : "FEHLT") \(name): \(project.objects.count) Objekt, \(got.map { String(format: "%.2f", $0) }), \(project.objects.first?.facets ?? 0) Dreiecke, gefragt: \(asked)")
                if !right || (question != nil && asked != [question!]) { broken.append(name) }
            } catch { step("FEHLT \(name): \(error)"); broken.append(name) }
        }
        try? FileManager.default.removeItem(at: place)
        guard broken.isEmpty else { fail("Formate: \(broken.joined(separator: ", "))") }
        _ = try await engine.discardProject()
