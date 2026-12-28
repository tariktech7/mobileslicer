import Foundation

extension HostClient {
    private static func state(_ raw: Any?) -> BambuState.PrintStatus? {
        switch (raw as? String)?.lowercased() {
        case "idle", "ready", "stopped", "i": .idle
        case "printing", "processing", "resuming", "simulating", "changingtool", "p", "r", "m", "t": .running
        // rr_status sends S for paused and A for canceling (RepRap.cpp), only M408 has other letters.
        case "paused", "pausing", "s", "d": .paused
        case "finished": .finished
        case "error", "halted", "h": .failed
        case "starting", "preparing": .preparing
        default: nil
        }
    }

    private static func percent(_ value: Any?) -> Double? {
        guard let number = value as? Double, (0...100).contains(number) else { return nil }
        return number
    }

    func prusaSnapshot() async throws -> PrinterSnapshot {
        let info = try Self.object(await send(request("api/v1/status")))
        guard let printer = info["printer"] as? HostJSON, printer["state"] is String else {
            throw PrinterConnectionError.invalidResponse
        }
        var snapshot = PrinterSnapshot()
        snapshot.link = .connected
        snapshot.status = Self.state(printer["state"])
        snapshot.nozzle = .init(current: printer["temp_nozzle"] as? Double, target: printer["target_nozzle"] as? Double)
        if snapshot.nozzle.current != nil || snapshot.nozzle.target != nil {
            snapshot.tools = [PrinterTool(id: 0, name: nil, temperature: snapshot.nozzle, diameter: nil, active: true)]
        }
        snapshot.bed = .init(current: printer["temp_bed"] as? Double, target: printer["target_bed"] as? Double)
        if let job = info["job"] as? HostJSON {
            snapshot.progressPercent = Self.percent(job["progress"])
            if let time = job["time_remaining"] as? Int, time >= 0 { snapshot.remainingSeconds = time }
            if let id = job["id"] as? Int, id >= 0 {
                snapshot.jobID = id
                snapshot.controls.insert(.job)
            }
            if snapshot.status == .idle || snapshot.status == .finished { snapshot.status = .running }
        }
        return snapshot
    }

    func duetSnapshot() async throws -> PrinterSnapshot {
        let model: HostJSON
        if dsf {
            model = try Self.object(await send(request("machine/status")))
        } else {
            do {
                let response = try Self.object(await send(request("rr_model", query: ["key": "", "flags": "d4"])))
                guard let result = response["result"] as? HostJSON else { throw PrinterConnectionError.invalidResponse }
                model = result
            } catch PrinterConnectionError.httpStatus(404) {
                let old = try Self.object(await send(request("rr_status", query: ["type": "3"])))
                return try Self.legacyDuet(old)
            }
        }
        guard let state = model["state"] as? HostJSON, state["status"] is String else {
            throw PrinterConnectionError.invalidResponse
        }
        var snapshot = PrinterSnapshot()
        snapshot.link = .connected
        snapshot.controls = [.job]
        snapshot.status = Self.state(state["status"])
        snapshot.duetTransition = ["pausing", "cancelling", "busy"].contains((state["status"] as? String)?.lowercased() ?? "")
        if let heat = model["heat"] as? HostJSON, let heaters = heat["heaters"] as? [Any] {
            func temperature(_ indices: Any?) -> PrinterSnapshot.Temperature {
                guard let index = (indices as? [Int])?.first, heaters.indices.contains(index),
                      let h = heaters[index] as? HostJSON else { return .init() }
                return .init(current: h["current"] as? Double, target: h["active"] as? Double)
            }
            snapshot.bed = temperature(heat["bedHeaters"])
            snapshot.chamber = temperature(heat["chamberHeaters"])
            let tools = model["tools"] as? [HostJSON] ?? []
            let active = state["currentTool"] as? Int ?? -1
            var builtTools: [PrinterTool] = []
            for (index, entry) in tools.enumerated() {
                let number = entry["number"] as? Int ?? index
                guard number >= 0 else { continue }
                let temp = temperature(entry["heaters"])
                let rawName = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let customName: String? = if let rawName, !rawName.isEmpty,
                                             !(rawName.count >= 2 && (rawName.first == "T" || rawName.first == "t") &&
                                               rawName.dropFirst().utf8.allSatisfy({ (48...57).contains($0) })) {
                    rawName
                } else { nil }
                builtTools.append(PrinterTool(id: number, name: customName, temperature: temp, diameter: nil, active: number == active))
            }
            builtTools.sort { $0.id < $1.id }
            snapshot.tools = builtTools
            let activeTool = builtTools.first(where: \.active) ?? builtTools.first
            snapshot.nozzle = activeTool?.temperature ?? .init()
        }
        if let job = model["job"] as? HostJSON,
           let size = (job["file"] as? HostJSON)?["size"] as? Double, size > 0,
           let position = job["filePosition"] as? Double {
            snapshot.progressPercent = Self.percent(100 * position / size)
            let left = job["timesLeft"] as? HostJSON
            if let seconds = left?["file"] as? Double, seconds >= 0 {
                snapshot.remainingSeconds = Int(exactly: seconds.rounded())
            }
        }
        return snapshot
    }

    private static func legacyDuet(_ data: HostJSON) throws -> PrinterSnapshot {
        guard data["status"] is String else { throw PrinterConnectionError.invalidResponse }
        var snapshot = PrinterSnapshot()
        snapshot.link = .connected
        snapshot.controls = [.job]
        snapshot.status = state(data["status"])
        snapshot.duetTransition = ["D", "A", "B"].contains((data["status"] as? String)?.uppercased() ?? "")
        snapshot.progressPercent = percent(data["fractionPrinted"])
        if let temps = data["temps"] as? HostJSON {
            let bed = temps["bed"] as? HostJSON
            snapshot.bed = .init(current: bed?["current"] as? Double, target: bed?["active"] as? Double)
            let heads = temps["heads"] as? HostJSON
            let currentHeads = heads?["current"] as? [Double] ?? []
            let activeHeads = heads?["active"] as? [Double] ?? []
            let selected = currentHeads.count == 1 ? 0 : data["currentTool"] as? Int
            if !currentHeads.isEmpty {
                snapshot.tools = currentHeads.enumerated().map { idx, temp in
                    let target = activeHeads.indices.contains(idx) ? activeHeads[idx] : nil
                    return PrinterTool(id: idx, name: nil, temperature: .init(current: temp, target: target), diameter: nil, active: idx == selected)
                }
                snapshot.nozzle = (snapshot.tools.first(where: \.active) ?? snapshot.tools.first)?.temperature ?? .init()
            }
            if let temperatures = temps["current"] as? [Double], temperatures.indices.contains(1),
               (bed?["heater"] as? Int) == 0, let tools = temps["tools"] as? HostJSON {
                snapshot.nozzle.current = temperatures[1]
                snapshot.nozzle.target = (tools["active"] as? [[Double]])?.first?.first
                if snapshot.tools.isEmpty {
                    snapshot.tools = [PrinterTool(id: 0, name: nil, temperature: snapshot.nozzle, diameter: nil, active: true)]
                }
            }
        }
        return snapshot
    }

    func listPrinters() async throws -> [HostJSON] {
        let response = try Self.object(await send(request("printer/list")))
        guard let list = response["data"] as? [HostJSON] else { throw PrinterConnectionError.invalidResponse }
        return list
    }

    @discardableResult
    func repetier(_ action: String, parameters: HostJSON = [:]) async throws -> HostJSON {
        let data = String(decoding: try Self.encode(parameters), as: UTF8.self)
        let req = try request("printer/api/" + slug, query: ["a": action, "data": data])
        let response = try Self.object(await send(req))
        let result = response["data"] as? HostJSON ?? response
        guard !Self.rejected(result) else { throw PrinterConnectionError.commandRejected }
        return result
    }

    func repetierSnapshot(_ printers: [HostJSON]) async throws -> PrinterSnapshot {
        guard let printer = printers.first(where: { $0["slug"] as? String == slug }) else {
            throw PrinterConnectionError.invalidResponse
        }
        var snapshot = PrinterSnapshot()
        snapshot.link = .connected
        guard let online = Self.number(printer["online"]), online > 0, printer["active"] as? Bool != false else { return snapshot }
        let status = try await repetier("stateList", parameters: ["includeHistory": false])
        guard let state = status[slug] as? HostJSON else { throw PrinterConnectionError.invalidResponse }
        snapshot.controls = [.job]
        if printer["paused"] as? Bool == true || state["paused"] as? Bool == true {
            snapshot.status = .paused
        } else if let current = state["job"] as? String, !current.isEmpty, current != "none" {
            snapshot.status = .running
        } else if let job = printer["job"] as? String, !job.isEmpty {
            snapshot.status = job == "none" ? .idle : .running
        }
        if snapshot.status == .running || snapshot.status == .paused {
            snapshot.progressPercent = Self.percent(printer["done"] ?? state["done"])
        }
        func temperatures(_ value: Any?, index: Int = 0) -> PrinterSnapshot.Temperature {
            let list = value as? [HostJSON] ?? []
            let object = list.indices.contains(index) ? list[index] : value as? HostJSON
            return .init(current: object?["tempRead"] as? Double, target: object?["tempSet"] as? Double)
        }
        let extruders = state["extruder"] as? [HostJSON] ?? []
        let activeIndex = state["activeExtruder"] as? Int ?? 0
        if !extruders.isEmpty {
            snapshot.tools = extruders.enumerated().map { idx, entry in
                PrinterTool(id: idx, name: nil,
                            temperature: .init(current: entry["tempRead"] as? Double, target: entry["tempSet"] as? Double),
                            diameter: nil, active: idx == activeIndex)
            }
            let activeTool = snapshot.tools.first(where: \.active) ?? snapshot.tools.first
            snapshot.nozzle = activeTool?.temperature ?? .init()
        } else {
            snapshot.nozzle = temperatures(state["extruder"], index: activeIndex)
            if snapshot.nozzle.current != nil || snapshot.nozzle.target != nil {
                snapshot.tools = [PrinterTool(id: 0, name: nil, temperature: snapshot.nozzle, diameter: nil, active: true)]
            }
        }
        snapshot.bed = temperatures(state["heatedBed"])
        snapshot.chamber = temperatures(state["heatedChamber"])
        return snapshot
    }
}
