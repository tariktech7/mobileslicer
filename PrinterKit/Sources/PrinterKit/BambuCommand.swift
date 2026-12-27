import Foundation

enum ChamberLamp: String, Sendable {
    case primary = "chamber_light"
    case secondary = "chamber_light2"
}

public struct BambuCommand: Sendable {
    public enum Request: Equatable, Sendable {
        case fullStatus
        case pause
        case resume
        case stop
        case chamberLight(Bool)
        case startPrint(PrintJob)
    }

    public struct Options: Equatable, Sendable {
        public var bedLeveling: Bool
        public var flowCalibration: Bool
        public var vibrationCalibration: Bool
        public var layerInspection: Bool
        public var timelapse: Bool

        public init(bedLeveling: Bool = true, flowCalibration: Bool = false,
                    vibrationCalibration: Bool = true, layerInspection: Bool = true, timelapse: Bool = false) {
            self.bedLeveling = bedLeveling
            self.flowCalibration = flowCalibration
            self.vibrationCalibration = vibrationCalibration
            self.layerInspection = layerInspection
            self.timelapse = timelapse
        }
    }

    public struct PrintJob: Equatable, Sendable {
        /// Printer-local URL of an uploaded, sliced 3MF. Its form depends on the printer model.
        public var fileURL: String
        public var name: String
        public var plate: Int
        /// Global tray IDs in project filament order. Use -1 for unused entries.
        public var amsMapping: [Int]
        public var useAMS: Bool
        public var bedType: String
        public var gcodeMD5: String?
        public var options: Options

        public init(fileURL: String, name: String, plate: Int, amsMapping: [Int],
                    useAMS: Bool = true, bedType: String = "auto", gcodeMD5: String? = nil,
                    options: Options = Options()) {
            self.fileURL = fileURL
            self.name = name
            self.plate = plate
            self.amsMapping = amsMapping
            self.useAMS = useAMS
            self.bedType = bedType
            self.gcodeMD5 = gcodeMD5
            self.options = options
        }
    }

    public enum Failure: Error, Equatable, Sendable {
        case invalidPrintJob
    }

    public private(set) var nextSequenceID: UInt32

    public init(firstSequenceID: UInt32 = 1) {
        nextSequenceID = firstSequenceID
    }

    /// Keep one encoder per printer connection to produce successive sequence IDs.
    public mutating func encode(_ request: Request) throws -> Data {
        try encode(request, lamp: .primary)
    }

    /// Only commands derived from typed settings can reach the G-code fallback.
    mutating func encode(setting: PrinterSetting, snapshot: PrinterSnapshot) throws -> (name: String, payload: Data) {
        guard !snapshot.isLocked else { throw PrinterConnectionError.authorizationRequired }
        guard let state = snapshot.bambu, snapshot.controls.contains(setting.control) else {
            throw PrinterConnectionError.commandRejected
        }
        let controls = state.controls
        let name: String
        var fields: [String: Any] = ["sequence_id": String(nextSequenceID)]
        switch setting {
        case .bed(let value):
            guard value >= 0, Double(value) <= (snapshot.bedMaximum ?? 120) else {
                throw PrinterConnectionError.commandRejected
            }
            if controls.usesBedCommand {
                name = "set_bed_temp"
                fields["temp"] = value
            } else {
                name = "gcode_line"
                fields["param"] = "M140 S\(value)\n"
            }
        case .nozzle(let value, let id):
            guard value >= 0, Double(value) <= (snapshot.nozzleMaximum ?? 300) else {
                throw PrinterConnectionError.commandRejected
            }
            if controls.usesExtruders {
                guard state.nozzles[id] != nil || (state.nozzles.isEmpty && id == 0) else {
                    throw PrinterConnectionError.commandRejected
                }
                name = "set_nozzle_temp"
                fields["extruder_index"] = id
                fields["target_temp"] = value
            } else {
                guard id == 0 else { throw PrinterConnectionError.commandRejected }
                name = "gcode_line"
                fields["param"] = "M104 S\(value)\n"
            }
        case .chamber(let value):
            guard value >= 0, Double(value) <= (snapshot.chamberMaximum ?? 60) else {
                throw PrinterConnectionError.commandRejected
            }
            name = "set_ctt"
            fields["ctt_val"] = value
        case .fan(let value, let id):
            guard (0...100).contains(value), snapshot.fans.contains(where: { $0.id == id }) else {
                throw PrinterConnectionError.commandRejected
            }
            if controls.usesAirduct {
                guard value.isMultiple(of: 10), value <= (controls.fanLimits[id] ?? 100) else {
                    throw PrinterConnectionError.commandRejected
                }
                name = "set_fan"
                fields["fan_index"] = id
                fields["speed"] = value
            } else {
                name = "gcode_line"
                fields["param"] = "M106 P\(id) S\(value * 255 / 100)\n"
            }
        case .speed(let value):
            guard let index = BambuControls.speeds.firstIndex(of: value) else {
                throw PrinterConnectionError.commandRejected
            }
            name = "print_speed"
            fields["param"] = String(index + 1)
        case .light:
            throw PrinterConnectionError.commandRejected
        }
        fields["command"] = name
        let payload = try JSONSerialization.data(withJSONObject: ["print": fields], options: .sortedKeys)
        nextSequenceID &+= 1
        return (name, payload)
    }

    mutating func encode(_ request: Request, lamp: ChamberLamp) throws -> Data {
        let sequence = String(nextSequenceID)
        let group: String
        var command: [String: Any] = ["sequence_id": sequence]
        switch request {
        case .fullStatus:
            group = "pushing"
            command["command"] = "pushall"
            command["version"] = 1
            command["push_target"] = 1
        case .pause, .resume, .stop:
            group = "print"
            switch request {
            case .pause: command["command"] = "pause"
            case .resume: command["command"] = "resume"
            default: command["command"] = "stop"
            }
            command["param"] = ""
        case .chamberLight(let on):
            group = "system"
            command["command"] = "ledctrl"
            command["led_node"] = lamp.rawValue
            command["led_mode"] = on ? "on" : "off"
            command["led_on_time"] = 500
            command["led_off_time"] = 500
            command["loop_times"] = 1
            command["interval_time"] = 1000
        case .startPrint(let job):
            group = "print"
            guard job.plate > 0, !job.name.isEmpty, !job.bedType.isEmpty,
                  let url = URLComponents(string: job.fileURL),
                  url.scheme == "file" || url.scheme == "ftp",
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  url.path.hasPrefix("/"), url.path.lowercased().hasSuffix(".3mf"),
                  job.amsMapping.allSatisfy({ (-1...254).contains($0) }),
                  job.useAMS ? job.amsMapping.contains(where: { $0 >= 0 }) : job.amsMapping.allSatisfy({ $0 == -1 })
            else { throw Failure.invalidPrintJob }
            if let md5 = job.gcodeMD5 {
                guard md5.utf8.count == 32, md5.utf8.allSatisfy({
                    (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
                }) else { throw Failure.invalidPrintJob }
                command["md5"] = md5
            }
            command["command"] = "project_file"
            command["url"] = job.fileURL
            command["param"] = "Metadata/plate_\(job.plate).gcode"
            command["subtask_name"] = job.name
            command["project_id"] = "0"
            command["profile_id"] = "0"
            command["task_id"] = "0"
            command["subtask_id"] = "0"
            command["bed_type"] = job.bedType
            command["use_ams"] = job.useAMS
            command["ams_mapping"] = job.amsMapping.isEmpty ? [-1] : job.amsMapping
            command["bed_leveling"] = job.options.bedLeveling
            command["flow_cali"] = job.options.flowCalibration
            command["vibration_cali"] = job.options.vibrationCalibration
            command["layer_inspect"] = job.options.layerInspection
            command["timelapse"] = job.options.timelapse
        }
        let data = try JSONSerialization.data(withJSONObject: [group: command], options: .sortedKeys)
        nextSequenceID &+= 1
        return data
    }
}
