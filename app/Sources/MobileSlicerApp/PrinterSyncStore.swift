#if os(iOS)
import Foundation
import Observation
import EngineClient
import PrinterKit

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
    private(set) var testing = false
    private(set) var certificate: Certificate?
    private(set) var catalog: SyncProfileCatalog?
    private(set) var catalogError: String?

    private let defaults: UserDefaults
    private var active = false
    private var generation = UUID()
    private var connection: BambuConnection?
    private var monitor: Task<Void, Never>?
    private var staleTimer: Task<Void, Never>?
    private var addTask: Task<(PrinterReading, Data), any Error>?
    private var approval: CheckedContinuation<Bool, Never>?
    private var lastPersisted: Date?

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
    }

    func setActive(_ enabled: Bool) {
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

    func setBed(_ bed: SyncBedTypes.Choice, for id: UUID) {
        guard let i = printers.firstIndex(where: { $0.id == id }) else { return }
        printers[i].bed = bed
        save()
    }

    func refreshCatalog(_ engine: EngineClient?) async {
        guard let engine else { catalog = nil; return }
        do {
            catalog = try await engine.syncProfileCatalog()
            catalogError = nil
        } catch is CancellationError {
            return
        } catch {
            catalog = nil
            catalogError = "Die Filamentprofile konnten nicht abgeglichen werden. \(error.localizedDescription)"
        }
    }

    func add(name: String, address: String, serial: String, code: String) async throws {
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
            var record = existing ?? SyncPrinter(id: id, address: address, name: "Bambu LAN")
            record.name = trimmed.isEmpty ? record.name : trimmed
            record.fingerprint = fingerprint
            record.reading = snapshot
            if record.model == nil, let model = BambuModel.name(serial: credentials.serial) {
                record.model = model
                record.modelLabel = model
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
            if active, selectedID == existing?.id { synchronize() }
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
        link = .connecting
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
                    do {
                        try await session.connect()
                        try Task.checkCancellation()
                        let initial = try await Self.firstReading(session)
                        guard self?.generation == id, !Task.isCancelled else {
                            await session.disconnect()
                            return
                        }
                        self?.received(initial, from: record.id)
                        var lastLink: PrinterSnapshot.Link?
                        var lastBambu: BambuState?
                        let joinedAt = Date.now
                        for await snapshot in await session.states() {
                            guard !Task.isCancelled, self?.generation == id else { break }
                            if case .failed(let error) = snapshot.link { throw error }
                            // The connected notification can contain the cached Bambu state after reconnect.
                            if snapshot.link == .connected, let bambu = snapshot.bambu,
                               lastLink == .connected || lastBambu != bambu {
                                self?.received(PrinterReading(bambu), from: record.id)
                            } else if snapshot.link != .connected {
                                self?.link = .offline
                            } else if (self?.reading?.time ?? .distantPast) < joinedAt {
                                self?.link = .connecting
                            }
                            lastLink = snapshot.link
                            lastBambu = snapshot.bambu
                        }
                        try Task.checkCancellation()
                        throw PrinterConnectionError.unreachable
                    } catch {
                        await session.disconnect()
                        throw error
                    }
                } catch {
                    guard !Task.isCancelled, self?.generation == id else { return }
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
        staleTimer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, self.generation == id else { return }
                let time = self.reading?.time ?? .distantPast
                if self.link == .online, Date.now.timeIntervalSince(time) > 30 {
                    self.link = .offline
                    self.connectionError = PrinterSyncIssue.noStatus.errorDescription
                }
            }
        }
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
