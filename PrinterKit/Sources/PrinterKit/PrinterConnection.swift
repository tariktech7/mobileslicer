import Foundation

// Keep synthesized descriptions and recursive dumps away from stored credentials.
protocol RedactedPrinterClient: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {}

extension RedactedPrinterClient {
    var description: String { String(describing: Self.self) }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: [Mirror.Child]()) }
}

public enum PrinterConnectionError: Error, Equatable, Sendable, LocalizedError {
    case unreachable
    case invalidAccessCode
    case certificateUntrusted
    case certificateChanged
    case authorizationRequired
    case storageFull
    case storageUnavailable
    case ftpsSessionRejected
    case cancelled
    case busy
    case invalidFile
    case uploadNotConfirmed
    case invalidResponse
    case commandRejected
    case jobChanged
    case stopUnconfirmed
    case printerBusy
    case startStatusUnavailable
    case printStartUnconfirmed
    case cameraOff
    case cameraMissing
    case httpStatus(Int)

    /// The app stores the language chosen by the user under this key.
    public var errorDescription: String? { UserDefaults.standard.string(forKey: "language") == "de" ? german : english }

    private var english: String {
        switch self {
        case .unreachable: "The printer cannot be reached."
        case .invalidAccessCode: "The access code or API key was rejected."
        case .certificateUntrusted: "The printer's certificate was not confirmed."
        case .certificateChanged: "The printer's certificate has changed."
        case .authorizationRequired: "The printer does not accept this command from this app. Please do it on the printer itself."
        case .storageFull: "The printer's storage is full."
        case .storageUnavailable: "No usable storage. Is there a USB drive or memory card in the printer?"
        case .ftpsSessionRejected: "The printer rejected the TLS session of the FTPS data channel."
        case .cancelled: "The action was canceled."
        case .busy: "Another action is still running."
        case .invalidFile: "The selected file or file name is invalid."
        case .uploadNotConfirmed: "There is no confirmed upload for this file."
        case .invalidResponse: "The printer's answer is invalid."
        case .commandRejected: "The printer rejected the command."
        case .jobChanged: "The print job has changed. Check the current job before trying again."
        case .stopUnconfirmed: "The stop was not confirmed. Check the printer before continuing."
        case .printerBusy: "The printer is busy. No print was started."
        case .startStatusUnavailable: "Could not verify that the printer is ready. No print was started."
        case .printStartUnconfirmed: "The start of the print is not confirmed. Please check the printer."
        case .cameraOff: "The printer does not share its camera. Turn on “LAN Only Liveview” in the printer's settings, then try again."
        case .cameraMissing: "The printer reports no camera with a usable picture."
        case .httpStatus(let code): "The printer answered with HTTP \(code)."
        }
    }

    private var german: String {
        switch self {
        case .unreachable: "Der Drucker ist nicht erreichbar."
        case .invalidAccessCode: "Der Zugangscode oder API-Schlüssel wurde abgelehnt."
        case .certificateUntrusted: "Das Druckerzertifikat wurde nicht bestätigt."
        case .certificateChanged: "Das Druckerzertifikat hat sich geändert."
        case .authorizationRequired: "Der Drucker nimmt diesen Befehl von dieser App nicht an. Bitte direkt am Drucker ausführen."
        case .storageFull: "Der Druckerspeicher ist voll."
        case .storageUnavailable: "Kein nutzbarer Speicher. Steckt ein USB-Stick oder eine Speicherkarte im Drucker?"
        case .ftpsSessionRejected: "Der Drucker hat die TLS-Sitzung des FTPS-Datenkanals abgelehnt."
        case .cancelled: "Der Vorgang wurde abgebrochen."
        case .busy: "Es läuft bereits ein Vorgang."
        case .invalidFile: "Die ausgewählte Datei oder der Dateiname ist ungültig."
        case .uploadNotConfirmed: "Für diese Datei liegt kein bestätigter Upload vor."
        case .invalidResponse: "Die Druckerantwort ist ungültig."
        case .commandRejected: "Der Drucker hat den Befehl abgelehnt."
        case .jobChanged: "Der Druckauftrag hat sich geändert. Prüfe den aktuellen Auftrag und versuche es erneut."
        case .stopUnconfirmed: "Der Abbruch ist unbestätigt. Prüfe den Drucker, bevor du fortfährst."
        case .printerBusy: "Der Drucker ist beschäftigt. Es wurde kein Druck gestartet."
        case .startStatusUnavailable: "Die Druckbereitschaft lässt sich nicht prüfen. Es wurde kein Druck gestartet."
        case .printStartUnconfirmed: "Der Druckstart ist unbestätigt. Bitte den Zustand am Drucker prüfen."
        case .cameraOff: "Der Drucker gibt seine Kamera nicht frei. Schalte in den Einstellungen am Drucker „LAN Only Liveview“ ein und versuche es erneut."
        case .cameraMissing: "Der Drucker meldet keine Kamera mit nutzbarem Bild."
        case .httpStatus(let code): "Der Drucker antwortete mit HTTP \(code)."
        }
    }

    static func network(_ error: any Error) -> Self {
        if let error = error as? Self { return error }
        if error is CancellationError || (error as? URLError)?.code == .cancelled { return .cancelled }
        return .unreachable
    }
}

public struct PrinterCapabilities: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let ams = Self(rawValue: 1)
    public static let camera = Self(rawValue: 2)
    public static let light = Self(rawValue: 4)
}

public enum PrinterControl: Hashable, Sendable {
    case light, nozzle, bed, chamber, fan, speed
    /// Pause, resume and stop
    case job
}

/// One change to the printer. Temperatures in °C with 0 for off, the others in percent.
public enum PrinterSetting: Equatable, Sendable {
    case light(Bool)
    /// `id` as in `BambuState.nozzles`, 0 for printers with one nozzle
    case nozzle(Int, id: Int = 0)
    case bed(Int), chamber(Int)
    /// `id` as in `PrinterSnapshot.fans`
    case fan(Int, id: Int = 0)
    case speed(Int)

    public var control: PrinterControl {
        switch self {
        case .light: .light
        case .nozzle: .nozzle
        case .bed: .bed
        case .chamber: .chamber
        case .fan: .fan
        case .speed: .speed
        }
    }
}

public struct PrinterFan: Equatable, Identifiable, Sendable {
    public enum Kind: Sendable { case part, auxiliary, chamber }

    public let id: Int
    public let kind: Kind
    public let percent: Int

    public init(id: Int = 0, kind: Kind = .part, percent: Int) {
        self.id = id
        self.kind = kind
        self.percent = percent
    }
}

public struct PrinterSnapshot: Equatable, Sendable {
    public enum Link: Equatable, Sendable {
        case disconnected, connecting, connected, reconnecting
        case failed(PrinterConnectionError)
    }

    public struct Temperature: Equatable, Sendable {
        public var current: Double?
        public var target: Double?

        public init(current: Double? = nil, target: Double? = nil) {
            self.current = current
            self.target = target
        }
    }

    public var link: Link = .disconnected
    public var status: BambuState.PrintStatus?
    public var jobID: Int?
    var duetTransition = false

    /// Bambu Lab and Klipper keep reporting a failed or canceled print until the next one starts.
    static func requireReadyToStart(_ status: BambuState.PrintStatus?, afterFailure: Bool = false) throws {
        switch status {
        case .failed where afterFailure: return
        case .idle, .finished: return
        case .running, .paused, .preparing, .slicing: throw PrinterConnectionError.printerBusy
        default: throw PrinterConnectionError.startStatusUnavailable
        }
    }

    public var progressPercent: Double?
    public var remainingSeconds: Int?
    public var nozzle = Temperature()
    public var bed = Temperature()
    public var chamber = Temperature()
    public var bambu: BambuState?
    /// nil if the printer has no lamp that can be switched
    public var light: Bool?
    public var fans: [PrinterFan] = []
    public var slots: [PrinterSlot] = []
    /// Every hotend that can be heated, sorted by number. `nozzle` stays the active one.
    public var tools: [PrinterTool] = []
    /// Nozzles in the magazine of a nozzle changer
    public var rack: [PrinterRackNozzle] = []
    public var speedPercent: Int?
    /// The only speeds the printer knows, from slow to fast. Empty if any percentage works.
    public var speedChoices: [Int] = []
    public var currentLayer: Int?
    public var totalLayers: Int?
    /// Highest target the printer accepts, if it says so
    public var nozzleMaximum: Double?
    public var bedMaximum: Double?
    public var chamberMaximum: Double?
    public var fanMaximums: [Int: Int] = [:]
    /// Moonraker reports limits per heater. The active nozzle's limit does not apply to a different tool.
    var nozzleMaximums: [Int: Double] = [:]

    public func nozzleLimit(forTool id: Int) -> Double {
        if !nozzleMaximums.isEmpty { return nozzleMaximums[id] ?? 300 }
        return nozzleMaximum ?? 300
    }

    /// A Bambu Lab printer that only takes commands from Bambu's own apps. Developer mode at the printer lifts this.
    public var isLocked: Bool { bambu?.requiresSignedCommands == true }
    /// What this printer lets the app change right now. The app shows no control that is missing here.
    public var controls: Set<PrinterControl> = []

    public init() {}
}

public struct PrinterUploadProgress: Equatable, Sendable {
    public let bytesSent: Int64
    public let totalBytes: Int64
}

public struct PrinterUpload: Equatable, Sendable {
    public let path: String
    let token: UUID

    init(path: String) {
        self.path = path
        token = UUID()
    }
}

public struct PrinterJob: Sendable {
    public var upload: PrinterUpload
    public var plate: Int
    public var amsMapping: [Int]
    public var options: BambuCommand.Options
    public var bedType: String
    public var gcodeMD5: String?

    public init(upload: PrinterUpload, plate: Int = 1, amsMapping: [Int] = [],
                options: BambuCommand.Options = .init(), bedType: String = "auto", gcodeMD5: String? = nil) {
        self.upload = upload
        self.plate = plate
        self.amsMapping = amsMapping
        self.options = options
        self.bedType = bedType
        self.gcodeMD5 = gcodeMD5
    }
}

public typealias PrinterUploadHandler = @Sendable (PrinterUploadProgress) -> Void

public enum PrinterJobControl: Sendable { case pause, resume, stop }

public protocol PrinterConnection: Sendable {
    func connect() async throws
    func disconnect() async
    func states() async -> AsyncStream<PrinterSnapshot>
    func capabilities() async -> PrinterCapabilities
    func upload(file: URL, progress: @escaping PrinterUploadHandler) async throws -> PrinterUpload
    func upload(file: URL, start: Bool, progress: @escaping PrinterUploadHandler) async throws -> PrinterUpload
    func cancelUpload() async
    func start(_ job: PrinterJob) async throws
    func set(_ setting: PrinterSetting) async throws
    func pause() async throws
    func resume() async throws
    func stop() async throws
    func control(_ action: PrinterJobControl, expectedJobID: Int?) async throws
}

struct PrinterStates {
    var snapshot = PrinterSnapshot()
    private var subscribers: [UUID: AsyncStream<PrinterSnapshot>.Continuation] = [:]

    mutating func subscribe(_ remove: @escaping @Sendable (UUID) -> Void) -> AsyncStream<PrinterSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<PrinterSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { _ in remove(id) }
        subscribers[id] = continuation
        continuation.yield(snapshot)
        return stream
    }

    mutating func remove(_ id: UUID) { subscribers.removeValue(forKey: id) }

    func publish() {
        for subscriber in subscribers.values { subscriber.yield(snapshot) }
    }

    func finish() {
        for subscriber in subscribers.values { subscriber.finish() }
    }
}

func uploadName(_ file: URL) throws -> String {
    let name = file.lastPathComponent
    guard file.isFileURL, !name.isEmpty, name != ".", name != "..",
          !name.unicodeScalars.contains(where: {
              CharacterSet.controlCharacters.contains($0) || [34, 47, 92].contains($0.value)
          }) else { throw PrinterConnectionError.invalidFile }
    return name
}

public extension PrinterConnection {
    func control(_ action: PrinterJobControl, expectedJobID: Int?) async throws {
        guard expectedJobID == nil else { throw PrinterConnectionError.jobChanged }
        switch action {
        case .pause: try await pause()
        case .resume: try await resume()
        case .stop: try await stop()
        }
    }

    func upload(file: URL, start: Bool, progress: @escaping PrinterUploadHandler) async throws -> PrinterUpload {
        guard !start else { throw PrinterConnectionError.commandRejected }
        return try await upload(file: file, progress: progress)
    }

    func set(_ setting: PrinterSetting) async throws { throw PrinterConnectionError.commandRejected }
}
