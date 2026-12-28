import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

extension HostClient {
    func checkStartStatus() async throws {
        // These hosts never tell what they do. The app says so and the user looks at the printer before confirming.
        guard kind.reportsStatus else { return }
        let fresh: PrinterSnapshot
        do { fresh = try await status() }
        catch { throw PrinterConnectionError.startStatusUnavailable }
        try PrinterSnapshot.requireReadyToStart(fresh.status)
        try Task.checkCancellation()
    }

    private func duetCode(_ code: String) async throws {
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
    }

    private func stopDuet() async throws {
        do {
            let current = try await duetSnapshot()
            switch current.status {
            case .running: try await duetCode("M25")
            case .paused: break
            default: throw PrinterConnectionError.stopUnconfirmed
            }
            // "pausing" (legacy D) still runs the pause macro. M0 there can be ignored.
            if current.status != .paused || current.duetTransition {
                try await waitForDuet(.paused)
            }
            try await duetCode("M0")
            // A buffer acknowledgement does not prove that the print stopped.
            try await waitForDuet(.idle)
        } catch {
            throw PrinterConnectionError.stopUnconfirmed
        }
    }

    private func waitForDuet(_ target: BambuState.PrintStatus) async throws {
        // Include the in-flight status request in the deadline.
        try await withThrowingTaskGroup(of: Void.self) { tasks in
            defer { tasks.cancelAll() }
            tasks.addTask {
                try await Task.sleep(for: .seconds(15))
                throw PrinterConnectionError.stopUnconfirmed
            }
            tasks.addTask {
                while true {
                    let current = try await duetSnapshot()
                    if current.status == target && !current.duetTransition { return }
                    guard current.duetTransition || current.status == .paused ||
                        (target == .paused && current.status == .running) else {
                        throw PrinterConnectionError.stopUnconfirmed
                    }
                    try await Task.sleep(for: .milliseconds(300))
                }
            }
            _ = try await tasks.next()
        }
    }

    func perform(_ command: HostCommand, expectedJobID: Int? = nil) async throws {
        try Task.checkCancellation()
        if case .start = command { try await checkStartStatus() }
        switch (kind, command) {
        case (.prusaLink, .start(let upload)):
            try await send(request("api/v1/files/" + upload.path, "POST"), expected: 204)
        case (.prusaLink, _):
            guard let id = expectedJobID, try await prusaSnapshot().jobID == id else {
                throw PrinterConnectionError.jobChanged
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
            case .stop: return try await stopDuet()
            }
            try await duetCode(code)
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
