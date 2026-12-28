#if os(iOS)
import Foundation
import Observation
import EngineClient
import PrinterKit
import UIKit

@Observable @MainActor
final class PrinterSyncStore {
    enum Link: Equatable { case offline, connecting, online }
    struct Certificate: Identifiable {
        let id: UUID
        let fingerprint: PrinterFingerprint
    }

    private(set) var printers: [SyncPrinter]
    private(set) var selectedID: UUID?
    private(set) var link: Link = .offline
    private(set) var connectionError: String?
    private(set) var activity: BambuState.PrintStatus?
    /// The last report of the connected printer, with targets, lamp and what can be changed. nil while offline.
    private(set) var live: PrinterSnapshot?
    private(set) var testing = false
    private(set) var sending = false
    private(set) var certificate: Certificate?
    private(set) var catalog: SyncProfileCatalog?
    private(set) var catalogError: String?

    private let defaults: UserDefaults
    private var active = false
    private var generation = UUID()
    private var connection: (any PrinterConnection)?
    /// The same connection if it is a Bambu Lab printer
    private var bambu: BambuConnection?
    private var lastUpload: PrinterUpload?
    private var monitor: Task<Void, Never>?
    private var staleTimer: Task<Void, Never>?
    private var addTask: Task<(PrinterReading, Data), any Error>?
    private var approval: CheckedContinuation<Bool, Never>?
    private var lastPersisted: Date?
    private var catalogRequest = UUID()
    private var stopAfterSending = false
    private var backgroundTime = UIBackgroundTaskIdentifier.invalid

    var selected: SyncPrinter? { printers.first { $0.id == selectedID } }
    var reading: PrinterReading? { selected?.reading }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: "printerSync.printers"),
           let decoded = try? JSONDecoder().decode([SyncPrinter].self, from: data) {
            printers = decoded
        } else { printers = [] }
        let saved = defaults.string(forKey: "printerSync.selected").flatMap(UUID.init(uuidString:))
        selectedID = printers.first { $0.id == saved }?.id ?? printers.first?.id
        #if MS_SCREENS
        printers = Screens.printers
        selectedID = printers.first?.id
        #endif
    }

    func setActive(_ enabled: Bool) {
        if sending {
            // Leaving the app must not cut off a running upload; iOS grants a little time to finish it.
            stopAfterSending = !enabled
            return
        }
        guard active != enabled else { return }
        active = enabled
        if enabled { detectModels(); synchronize() }
        else {
            addTask?.cancel()
            answerCertificate(false)
            endConnection()
            save()
        }
    }

    func select(_ id: UUID) {
        guard id != selectedID, printers.contains(where: { $0.id == id }) else { return }
        save()
        selectedID = id
        defaults.set(id.uuidString, forKey: "printerSync.selected")
        synchronize()
    }

    /// Fills in the model from the serial number, also for printers saved by an older version.
    private func detectModels() {
        for i in printers.indices where printers[i].model == nil {
            guard let serial = try? PrinterKeychain.load(printers[i].id).serial,
                  let model = BambuModel.name(serial: serial) else { continue }
            printers[i].model = model
            printers[i].modelLabel = model
            save()
        }
    }

    func setModel(_ model: String, for id: UUID) {
        guard let i = printers.firstIndex(where: { $0.id == id }) else { return }
        // A plate is a physical user setting for this printer. Profile changes do not replace it.
        printers[i].model = model
        printers[i].modelLabel = model
        save()
    }

    func setCamera(_ on: Bool, for id: UUID) {
        guard let i = printers.firstIndex(where: { $0.id == id }) else { return }
        printers[i].camera = on
        save()
    }

    /// Opens the live picture on its own connection, so that it cannot disturb printing.
    func camera() async throws -> (PrinterCameraStream, PrinterCameraOrientation) {
        guard let printer = selected else { throw PrinterConnectionError.cameraMissing }
        let credentials = try PrinterKeychain.load(printer.id)
        if let host = printer.host {
            return try await PrinterHostConnector.camera(host, address: printer.address,
                                                         user: credentials.user ?? "", key: credentials.code)
        }
        guard let pin = printer.fingerprint.flatMap(PrinterFingerprint.init(sha256:)) else {
            throw PrinterConnectionError.certificateUntrusted
        }
        let camera = BambuCamera(host: printer.address, accessCode: credentials.code, kind: BambuCamera.kind(model: printer.model),
                                 trust: PrinterCertificateTrust(savedFingerprint: pin) { _ in false })
        return (camera.frames(), PrinterCameraOrientation())
    }

    func setBed(_ bed: SyncBedTypes.Choice, for id: UUID) {
        guard let i = printers.firstIndex(where: { $0.id == id }) else { return }
        printers[i].bed = bed
        save()
    }

    func refreshCatalog(_ engine: EngineClient?) async {
        guard !Task.isCancelled else { return }
        // The printer screen and the preflight can load different profile
        // lists concurrently. An older scan must not replace the new result.
        let request = UUID()
        catalogRequest = request
        // The previous list stays until the new one is here; a preflight may be reading it.
        guard let engine else { catalog = nil; return }
        do {
            let result = try await engine.syncProfileCatalog()
            guard catalogRequest == request || catalog == nil, !Task.isCancelled else { return }
            catalog = result
            catalogError = nil
        } catch is CancellationError {
            return
        } catch {
            guard catalogRequest == request, !Task.isCancelled else { return }
            catalog = nil
            catalogError = tr("Die Filamentprofile konnten nicht abgeglichen werden. \(error.localizedDescription)")
        }
    }

    func add(_ host: PrinterHostKind, name: String, address: String, user: String = "", key: String, model: String? = nil) async throws {
        guard !testing else { throw PrinterConnectionError.busy }
        let url = try PrinterHostConnector.address(address, kind: host)
        let user = user.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        let probe = try PrinterHostConnector.connection(host, address: url.absoluteString, user: user, key: key, model: model)
        testing = true
        connectionError = nil
        defer {
            testing = false
            if active { synchronize() }
        }
        try await probe.connect()
        await probe.disconnect()
        try Task.checkCancellation()
        let existing = printers.first { $0.address == url.absoluteString }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var record = existing ?? SyncPrinter(id: UUID(), address: url.absoluteString, name: url.host() ?? host.title)
        record.host = host
        if let model {
            record.model = model
            record.modelLabel = model
        }
        if !trimmed.isEmpty { record.name = trimmed }
        try PrinterKeychain.save(PrinterCredentials(serial: "", code: key, user: user.isEmpty ? nil : user), id: record.id)
        if let index = printers.firstIndex(where: { $0.id == record.id }) { printers[index] = record }
        else { printers.append(record) }
        selectedID = record.id
        defaults.set(record.id.uuidString, forKey: "printerSync.selected")
        save()
    }

    func add(name: String, address: String, serial: String, code: String, model: String? = nil) async throws {
        try Task.checkCancellation()
        guard !testing else { throw PrinterConnectionError.busy }
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let credentials = PrinterCredentials(serial: serial.trimmingCharacters(in: .whitespacesAndNewlines), code: code)
        try PrinterSyncIssue.validate(address: address, credentials: credentials)
        let existing = printers.first { $0.address == address }
        let id = existing?.id ?? UUID()
        if existing?.id == selectedID { endConnection() }
        testing = true
        connectionError = nil
        let trust = PrinterCertificateTrust(savedFingerprint: existing?.fingerprint.flatMap(PrinterFingerprint.init(sha256:))) { [weak self] value in
            await self?.askCertificate(value) ?? false
        }
        let probe = BambuConnection(host: address, serial: credentials.serial, accessCode: credentials.code, trust: trust)
        let task = Task {
            try await probe.connect()
            let snapshot = try await Self.firstReading(probe)
            guard let pin = await trust.fingerprint else { throw PrinterConnectionError.certificateUntrusted }
            return (snapshot, pin.sha256)
        }
        addTask = task
        do {
            let (snapshot, fingerprint) = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            await probe.disconnect()
            try Task.checkCancellation()
            guard !task.isCancelled else { throw PrinterSyncIssue.interrupted }
            try PrinterKeychain.save(credentials, id: id)
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            var record = printers.first { $0.id == id } ?? SyncPrinter(id: id, address: address, name: "Bambu LAN")
            record.name = trimmed.isEmpty ? record.name : trimmed
            record.fingerprint = fingerprint
            record.reading = snapshot
            if record.model == nil {
                if let detected = BambuModel.name(serial: credentials.serial) ?? model {
                    record.model = detected
                    record.modelLabel = detected
                }
            }
            if let index = printers.firstIndex(where: { $0.id == id }) { printers[index] = record }
            else { printers.append(record) }
            selectedID = id
            defaults.set(id.uuidString, forKey: "printerSync.selected")
            save()
        } catch {
            await probe.disconnect()
            addTask = nil
            testing = false
            answerCertificate(false)
            // Foregrounding during a cancelled test could not start a monitor
            // while testing was true, even for a different selected printer.
            if active, monitor == nil { synchronize() }
            throw error
        }
        addTask = nil
        testing = false
        synchronize()
    }

    func cancelTest() { addTask?.cancel(); answerCertificate(false) }

    private static func firstReading(_ connection: BambuConnection) async throws -> PrinterReading {
        try await withThrowingTaskGroup(of: PrinterReading.self) { group in
            group.addTask {
                for await state in await connection.states() {
                    try Task.checkCancellation()
                    if state.link == .connected, let reading = state.bambu { return PrinterReading(reading) }
                    if case .failed(let error) = state.link { throw error }
                }
                throw PrinterSyncIssue.interrupted
            }
            group.addTask {
                try await Task.sleep(for: .seconds(12))
                throw PrinterSyncIssue.noStatus
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw PrinterSyncIssue.noStatus }
            return first
        }
    }

    private func askCertificate(_ fingerprint: PrinterFingerprint) async -> Bool {
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard testing, !Task.isCancelled, approval == nil else { continuation.resume(returning: false); return }
                approval = continuation
                certificate = Certificate(id: id, fingerprint: fingerprint)
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                guard self?.certificate?.id == id else { return }
                self?.answerCertificate(false)
            }
        }
    }

    func answerCertificate(_ accepted: Bool) {
        let saved = approval
        approval = nil
        certificate = nil
        saved?.resume(returning: accepted)
    }

    func synchronize() {
        endConnection()
        guard active, !testing, let record = selected else { return }
        connectionError = nil
        #if MS_SCREENS
        link = Screens.has("offline") ? .offline : .online
        connectionError = Screens.has("offline") ? PrinterConnectionError.unreachable.localizedDescription : nil
        return
        #else
        startMonitor(record)
        #endif
    }

    private func startMonitor(_ record: SyncPrinter) {
        link = .connecting
        if let host = record.host { startMonitor(record, host: host); return }
        let id = generation
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.generation == id else { return }
                do {
                    let credentials = try PrinterKeychain.load(record.id)
                    guard let pin = record.fingerprint.flatMap(PrinterFingerprint.init(sha256:)) else {
                        throw PrinterConnectionError.certificateUntrusted
                    }
                    let trust = PrinterCertificateTrust(savedFingerprint: pin) { _ in false }
                    let session = BambuConnection(host: record.address, serial: credentials.serial,
                                                  accessCode: credentials.code, trust: trust)
                    self?.connection = session
                    self?.bambu = session
                    do {
                        try await session.connect()
                        try Task.checkCancellation()
                        for await snapshot in await session.states() {
                            guard !Task.isCancelled, self?.generation == id else { break }
                            switch snapshot.link {
                            case .failed(let error): throw error
                            case .disconnected: throw PrinterSyncIssue.noStatus
                            case .connecting, .reconnecting:
                                self?.staleTimer?.cancel()
                                self?.link = .offline
                                self?.live = nil
                            case .connected:
                                if let bambu = snapshot.bambu {
                                    self?.activity = snapshot.status
                                    self?.live = snapshot
                                    self?.received(PrinterReading(bambu), from: record.id)
                                    self?.watchStatus(session, timeout: .seconds(30))
                                } else {
                                    self?.link = .connecting
                                    self?.watchStatus(session, timeout: .seconds(12))
                                }
                            }
                        }
                        try Task.checkCancellation()
                        throw PrinterConnectionError.unreachable
                    } catch {
                        await session.disconnect()
                        throw error
                    }
                } catch {
                    guard !Task.isCancelled, self?.generation == id else { return }
                    self?.staleTimer?.cancel()
                    self?.connection = nil
                    self?.bambu = nil
                    self?.live = nil
                    self?.link = .offline
                    self?.connectionError = error.localizedDescription
                    if let failure = error as? PrinterConnectionError,
                       [.invalidAccessCode, .authorizationRequired, .certificateUntrusted, .certificateChanged].contains(failure) {
                        return
                    }
                    if let issue = error as? PrinterSyncIssue {
                        switch issue {
                        case .noStatus, .interrupted: break
                        default: return
                        }
                    }
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                }
            }
        }
    }

    /// These connections ask for the status themselves every two seconds and come back on their own.
    private func startMonitor(_ record: SyncPrinter, host: PrinterHostKind) {
        let id = generation
        monitor = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.generation == id else { return }
                var session: (any PrinterConnection)?
                do {
                    let credentials = try PrinterKeychain.load(record.id)
                    let printer = try PrinterHostConnector.connection(host, address: record.address,
                                                                      user: credentials.user ?? "",
                                                                      key: credentials.code,
                                                                      model: record.model)
                    session = printer
                    try await printer.connect()
                    guard !Task.isCancelled, self?.generation == id else { throw CancellationError() }
                    self?.connection = printer
                    for await snapshot in await printer.states() {
                        guard !Task.isCancelled, self?.generation == id else { break }
                        switch snapshot.link {
                        case .failed(let error): throw error
                        case .disconnected: throw PrinterConnectionError.unreachable
                        case .connecting: self?.link = .connecting
                        case .reconnecting:
                            self?.link = .offline
                            self?.live = nil
                            self?.connectionError = PrinterConnectionError.unreachable.localizedDescription
                        case .connected:
                            self?.activity = snapshot.status
                            self?.live = snapshot
                            self?.received(PrinterReading(snapshot), from: record.id)
                        }
                    }
                    throw CancellationError()
                } catch {
                    await session?.disconnect()
                    guard !Task.isCancelled, self?.generation == id else { return }
                    self?.connection = nil
                    self?.activity = nil
                    self?.live = nil
                    self?.link = .offline
                    self?.connectionError = error.localizedDescription
                    let failure = error as? PrinterConnectionError
                    if failure == .invalidAccessCode || failure == .authorizationRequired || error is PrinterSyncIssue { return }
                    do { try await Task.sleep(for: .seconds(15)) } catch { return }
                }
            }
        }
    }

    private func watchStatus(_ session: BambuConnection, timeout: Duration) {
        staleTimer?.cancel()
        staleTimer = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard !Task.isCancelled, let self, self.bambu === session else { return }
            if self.sending { self.watchStatus(session, timeout: timeout); return }
            // An idle printer may simply have nothing to report, so ask before giving up.
            if self.link == .online {
                try? await session.requestStatus()
                do { try await Task.sleep(for: .seconds(12)) } catch { return }
                guard !Task.isCancelled, self.bambu === session, !self.sending else { return }
            }
            // MQTT can answer pings indefinitely without sending status.
            // Wake the monitor so it reconnects and requests a full report.
            self.live = nil
            self.link = .offline
            self.connectionError = PrinterSyncIssue.noStatus.errorDescription
            await session.disconnect()
        }
    }

    /// Puts a file on the printer's storage and returns the name it got there. Some printers only start a print together with
    /// the upload. `start` asks for that and needs the user's confirmation, otherwise nothing starts.
    func send(_ file: URL, start: Bool = false, progress: @escaping @MainActor (Double) -> Void) async throws -> String {
        guard !sending, !testing else { throw PrinterConnectionError.busy }
        sending = true
        UIApplication.shared.isIdleTimerDisabled = true
        backgroundTime = UIApplication.shared.beginBackgroundTask(withName: tr("Datei an den Drucker senden")) { [weak self] in
            self?.endBackgroundTime()
        }
        defer {
            sending = false
            UIApplication.shared.isIdleTimerDisabled = false
            if stopAfterSending { stopAfterSending = false; setActive(false) }
            else if let bambu, link == .online { watchStatus(bambu, timeout: .seconds(30)) }
            endBackgroundTime()
        }
        #if MS_SCREENS
        return try await Screens.send(file, progress: progress)
        #else
        return try await upload(file, start: start, progress: progress)
        #endif
    }

    private func upload(_ file: URL, start: Bool, progress: @escaping @MainActor (Double) -> Void) async throws -> String {
        if link != .online {
            if link == .offline { synchronize() }
            let deadline = ContinuousClock.now + .seconds(20)
            while link != .online, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(200))
                if link == .offline, let connectionError { throw SendFailure(errorDescription: connectionError) }
            }
        }
        guard link == .online, let connection else { throw PrinterConnectionError.unreachable }
        let report: PrinterUploadHandler = { state in
            let fraction = state.totalBytes > 0 ? Double(state.bytesSent) / Double(state.totalBytes) : 0
            Task { @MainActor in progress(fraction) }
        }
        if start { return try await connection.upload(file: file, start: true, progress: report).path }
        let receipt = try await connection.upload(file: file, progress: report)
        lastUpload = receipt
        return receipt.path
    }

    /// Starts the file sent last. Only after the user confirmed it.
    func startPrint() async throws {
        guard let host = selected?.host, host.canStart(model: selected?.model), let connection else { throw PrinterConnectionError.unreachable }
        guard let upload = lastUpload else { throw PrinterConnectionError.uploadNotConfirmed }
        lastUpload = nil
        try await connection.start(PrinterJob(upload: upload))
    }

    func set(_ setting: PrinterSetting) async throws {
        guard let connection, let live else { throw PrinterConnectionError.unreachable }
        guard live.controls.contains(setting.control) else { throw PrinterConnectionError.authorizationRequired }
        try await connection.set(setting)
    }

    typealias Control = PrinterJobControl

    func control(_ action: Control, printerID: UUID, jobID: Int?) async throws {
        guard selectedID == printerID, live?.jobID == jobID else { throw PrinterConnectionError.jobChanged }
        guard let connection else { throw PrinterConnectionError.unreachable }
        try await connection.control(action, expectedJobID: jobID)
    }

    private struct SendFailure: LocalizedError { let errorDescription: String? }

    private func endBackgroundTime() {
        guard backgroundTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTime)
        backgroundTime = .invalid
    }

    private func received(_ reading: PrinterReading, from id: UUID) {
        guard selectedID == id, let index = printers.firstIndex(where: { $0.id == id }) else { return }
        link = .online
        connectionError = nil
        printers[index].reading = reading
        if reading.time.timeIntervalSince(lastPersisted ?? .distantPast) >= 5 { save() }
    }

    private func endConnection() {
        generation = UUID()
        link = .offline
        monitor?.cancel()
        staleTimer?.cancel()
        monitor = nil
        staleTimer = nil
        bambu = nil
        activity = nil
        live = nil
        lastUpload = nil
        if let previous = connection {
            connection = nil
            Task { await previous.disconnect() }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(printers) {
            defaults.set(data, forKey: "printerSync.printers")
            lastPersisted = .now
        }
    }
}
#endif
