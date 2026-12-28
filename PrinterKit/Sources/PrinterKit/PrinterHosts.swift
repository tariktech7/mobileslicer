import Foundation

public enum PrinterHosts {
    public static func connection(_ kind: PrinterHostKind, address: String, user: String, key: String,
                                  model: String?) throws -> any PrinterConnection {
        guard let url = kind.address(address) else { throw PrinterConnectionError.unreachable }
        guard ![user, key].contains(where: { $0.rangeOfCharacter(from: .controlCharacters) != nil }),
              kind.key(model: model) != .required || !key.isEmpty, kind.user != .required || !user.isEmpty,
              kind != .flashforge || user.isEmpty == key.isEmpty else {
            throw PrinterConnectionError.invalidAccessCode
        }
        if kind == .moonraker || kind == .octoPrint {
            return try HTTPPrinterConnection(kind: kind == .moonraker ? .moonraker : .octoPrint,
                                             baseURL: url, apiKey: key.isEmpty ? nil : key)
        }
        let digest = kind == .prusaLink || kind == .ultiMaker
        let wire = LocalHostTransport(origin: url, user: digest ? user : "", password: digest ? key : "")
        return HostConnection(HostClient(kind: kind, base: url, user: user, key: key, model: model ?? "", wire: wire))
    }
}

/// A receipt belongs to one session and is consumed before attempting a start, even on timeout.
actor HostConnection: PrinterConnection, RedactedPrinterClient {
    private let initial: HostClient
    private var client: HostClient?
    private var feed = PrinterStates()
    private var epoch = UUID()
    private var poll: Task<Void, Never>?
    private var connecting: Task<(HostClient, PrinterSnapshot), Error>?
    private var revision = UUID()
    private var receipt: PrinterUpload?
    private var action: Task<Void, Error>?
    private var uploadTask: Task<PrinterUpload, Error>?
    private let pollInterval: Duration

    init(_ initial: HostClient, pollInterval: Duration = .seconds(3)) {
        self.initial = initial
        self.pollInterval = pollInterval
    }

    deinit {
        connecting?.cancel()
        poll?.cancel()
        action?.cancel()
        uploadTask?.cancel()
        feed.finish()
    }

    func states() -> AsyncStream<PrinterSnapshot> {
        feed.subscribe { [weak self] id in Task { await self?.remove(id) } }
    }

    private func remove(_ id: UUID) { feed.remove(id) }
    func capabilities() -> PrinterCapabilities { [] }

    func connect() async throws {
        if feed.snapshot.link == .connected { return }
        guard feed.snapshot.link != .connecting, action == nil, uploadTask == nil else {
            throw PrinterConnectionError.busy
        }
        if client != nil {
            await disconnect()
            guard feed.snapshot.link == .disconnected else { throw PrinterConnectionError.busy }
        }
        let id = UUID()
        epoch = id
        feed.snapshot = PrinterSnapshot()
        feed.snapshot.link = .connecting
        feed.publish()
        let task = Task { [initial] in try await initial.open() }
        connecting = task
        defer { if id == epoch { connecting = nil } }
        do {
            let (session, snapshot) = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: { task.cancel() }
            guard epoch == id, !Task.isCancelled else {
                await session.close()
                throw PrinterConnectionError.cancelled
            }
            client = session
            feed.snapshot = snapshot
            feed.publish()
            poll = Task { [weak self, pollInterval] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: pollInterval) } catch { return }
                    guard let self, await self.refresh(id) else { return }
                }
            }
        } catch {
            guard epoch == id else { throw PrinterConnectionError.cancelled }
            let reason = PrinterConnectionError.network(error)
            feed.snapshot.link = .failed(reason)
            feed.publish()
            throw reason
        }
    }

    private func refresh(_ id: UUID) async -> Bool {
        guard id == epoch, let client else { return false }
        guard action == nil, uploadTask == nil else { return true }
        let current = revision
        do {
            let snapshot = try await client.status()
            guard id == epoch else { return false }
            guard current == revision else { return true }
            feed.snapshot = snapshot
        } catch {
            guard id == epoch else { return false }
            guard current == revision else { return true }
            feed.snapshot = PrinterSnapshot()
            feed.snapshot.link = .failed(.network(error))
            receipt = nil
        }
        feed.publish()
        return true
    }

    func disconnect() async {
        epoch = UUID()
        connecting?.cancel()
        connecting = nil
        poll?.cancel()
        poll = nil
        action?.cancel()
        action = nil
        uploadTask?.cancel()
        uploadTask = nil
        receipt = nil
        let old = client
        client = nil
        feed.snapshot = PrinterSnapshot()
        feed.publish()
        await old?.close()
    }

    private func ready() throws -> HostClient {
        guard !Task.isCancelled else { throw PrinterConnectionError.cancelled }
        guard let client, feed.snapshot.link == .connected else { throw PrinterConnectionError.unreachable }
        guard action == nil, uploadTask == nil else { throw PrinterConnectionError.busy }
        return client
    }

    func upload(file: URL, progress: @escaping PrinterUploadHandler) async throws -> PrinterUpload {
        try await upload(file: file, start: false, progress: progress)
    }

    func upload(file: URL, start: Bool, progress: @escaping PrinterUploadHandler) async throws -> PrinterUpload {
        let session = try ready()
        guard !start || session.kind.startsWithUpload,
              start || session.kind != .ultiMaker else { throw PrinterConnectionError.commandRejected }
        revision = UUID()
        let id = epoch
        receipt = nil
        let task = Task {
            try await session.sendFile(file, start: start, progress: progress)
        }
        uploadTask = task
        defer { if id == epoch { uploadTask = nil } }
        do {
            let upload = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard id == epoch, !task.isCancelled else { throw PrinterConnectionError.cancelled }
            if !start { receipt = upload }
            return upload
        } catch { throw Self.failure(error, starting: start) }
    }

    private static func failure(_ error: any Error, starting: Bool) -> PrinterConnectionError {
        let reason = PrinterConnectionError.network(error)
        if starting, [PrinterConnectionError.unreachable, .cancelled, .invalidResponse].contains(reason) {
            return .printStartUnconfirmed
        }
        return reason
    }

    func cancelUpload() { uploadTask?.cancel() }

    func start(_ job: PrinterJob) async throws { try await run(.start(job.upload)) }
    func pause() async throws { try await control(.pause, expectedJobID: feed.snapshot.jobID) }
    func resume() async throws { try await control(.resume, expectedJobID: feed.snapshot.jobID) }
    func stop() async throws { try await control(.stop, expectedJobID: feed.snapshot.jobID) }

    func control(_ action: PrinterJobControl, expectedJobID: Int?) async throws {
        guard expectedJobID == feed.snapshot.jobID, initial.kind != .prusaLink || expectedJobID != nil else {
            throw PrinterConnectionError.jobChanged
        }
        let command: HostCommand = switch action {
        case .pause: .pause
        case .resume: .resume
        case .stop: .stop
        }
        try await run(command, expectedJobID: expectedJobID)
    }

    private func run(_ command: HostCommand, expectedJobID: Int? = nil) async throws {
        let session = try ready()
        if case .start(let upload) = command {
            guard session.kind.canStart(model: session.model),
                  !session.kind.startsWithUpload || session.serialFlash else {
                throw PrinterConnectionError.commandRejected
            }
            guard receipt == upload else { throw PrinterConnectionError.uploadNotConfirmed }
            receipt = nil
        } else if !feed.snapshot.controls.contains(.job) {
            throw PrinterConnectionError.commandRejected
        }
        let id = epoch
        revision = UUID()
        let task = Task { try await session.perform(command, expectedJobID: expectedJobID) }
        action = task
        defer { if id == epoch { action = nil } }
        do {
            try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard id == epoch else { throw PrinterConnectionError.cancelled }
        } catch {
            if case .start = command { throw Self.failure(error, starting: true) }
            throw PrinterConnectionError.network(error)
        }
    }
}

enum HostCommand: Sendable {
    case start(PrinterUpload), pause, resume, stop
}
