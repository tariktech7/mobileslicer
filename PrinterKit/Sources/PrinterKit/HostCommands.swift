import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension HostClient {
    func perform(_ command: HostCommand) async throws {
        try Task.checkCancellation()
        switch (kind, command) {
        case (.prusaLink, .start(let upload)):
            try await send(request("api/v1/files/" + upload.path, "POST"), expected: 204)
        case (.prusaLink, _):
            let data = try Self.object(await send(request("api/v1/status")))
            guard let job = data["job"] as? HostJSON, let id = job["id"] as? Int, id >= 0 else {
                throw PrinterConnectionError.commandRejected
            }
            let route = "api/v1/job/\(id)"
            switch command {
            case .pause: try await send(request(route + "/pause", "PUT"))
            case .resume: try await send(request(route + "/resume", "PUT"))
            case .stop: try await send(request(route, "DELETE"))
            case .start: throw PrinterConnectionError.commandRejected
            }
        case (.duet, _):
            let code: String
            switch command {
            case .start(let upload): code = "M32 \"0:/gcodes/\(upload.path)\""
            case .pause: code = "M25"
            case .resume: code = "M24"
            case .stop: code = "M0"
            }
            if dsf {
                var req = try request("machine/code", "POST")
                req.setValue("text/plain", forHTTPHeaderField: "Content-Type")
                req.httpBody = Data(code.utf8)
                try await send(req, expected: 200)
            } else {
                let result = try Self.object(await send(request("rr_gcode", query: ["gcode": code])))
                guard let space = result["buff"] as? Int, space > 0 else {
                    throw PrinterConnectionError.commandRejected
                }
            }
        case (.repetier, .pause): try await repetier("send", parameters: ["cmd": "@pause"])
        case (.repetier, .resume): try await repetier("continueJob")
        case (.repetier, .stop): try await repetier("stopJob")
        case (.creality, .start(let upload)):
            let k1 = ["K1", "K1 SE", "K1C", "K1_CFS-C"].contains(model)
            let root = k1 ? "/usr/data" : "/mnt/UDISK"
            var params: HostJSON = ["opGcodeFile": "printprt:" + root + "/printer_data/gcodes/" + upload.path]
            if cfs { params["enableSelfTest"] = 0 }
            let req = try request("", port: 9999, socket: true)
            let message = try Self.encode(["method": "set", "params": params])
            _ = try await wire.socket(req, message: message, reply: .crealityPrint)
        case (.elegooLink, .start(let upload)) where !cc2:
            if centauri {
                let id = UUID().uuidString.lowercased()
                let params: HostJSON = ["Filename": "/local/" + upload.path, "StartLayer": 0,
                                        "Calibration_switch": 0, "PrintPlatformType": 0, "Tlp_Switch": 0]
                let envelope: HostJSON = ["Cmd": 128, "Data": params, "RequestID": id, "MainboardID": "",
                                          "TimeStamp": Int64(Date().timeIntervalSince1970 * 1000), "From": 1]
                let message = try Self.encode(["Id": "", "Data": envelope])
                let req = try request("websocket", port: 3030, socket: true)
                _ = try await wire.socket(req, message: message, reply: .elegooPrint(id))
            } else {
                var req = try request("api/files/local/" + upload.path, "POST")
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try Self.encode(["command": "select", "print": true])
                try await send(req)
            }
        case (.flashforge, .start(let upload)) where serialFlash:
            try await console([.command("~M23 0:/user/" + upload.path)])
        case (.mks, .start(let upload)), (.esp3d, .start(let upload)):
            try await Task.sleep(for: .milliseconds(1500))
            let select = "M23 " + upload.path
            if kind == .mks {
                try await console([.command(select), .command("M24")])
            } else {
                try await send(request("command", query: ["plain": select]))
                try await send(request("command", query: ["plain": "M24"]))
            }
        default: throw PrinterConnectionError.commandRejected
        }
    }
}
