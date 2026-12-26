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
    case printStartUnconfirmed
    case httpStatus(Int)

    public var errorDescription: String? {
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
        case .printStartUnconfirmed: "Der Druckstart ist unbestätigt. Bitte den Zustand am Drucker prüfen."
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

public struct PrinterSnapshot: Equatable, Sendable {
    public enum Link: Equatable, Sendable {
        case disconnected, connecting, connected, reconnecting
        case failed(PrinterConnectionError)
    }

    public struct Temperature: Equatable, Sendable {
        public var current: Double?
        public var target: Double?
    }

    public var link: Link = .disconnected
    public var status: BambuState.PrintStatus?
    public var progressPercent: Double?
    public var remainingSeconds: Int?
    public var nozzle = Temperature()
    public var bed = Temperature()
    public var chamber = Temperature()
    public var bambu: BambuState?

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

public protocol PrinterConnection: Sendable {
    func connect() async throws
    func disconnect() async
    func states() async -> AsyncStream<PrinterSnapshot>
    func capabilities() async -> PrinterCapabilities
    func upload(file: URL, progress: @escaping PrinterUploadHandler) async throws -> PrinterUpload
    func cancelUpload() async
    func start(_ job: PrinterJob) async throws
    func pause() async throws
    func resume() async throws
    func stop() async throws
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
