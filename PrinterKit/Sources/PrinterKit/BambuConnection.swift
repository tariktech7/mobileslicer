import Foundation

private actor BambuMQTTSession {
    private let transport: any ByteTransport
    private var decoder = MQTTCodec.Decoder()
    private var packets: ArraySlice<MQTTCodec.Packet> = []
    private var reports: [MQTTCodec.Packet] = []
    private var nextID: UInt16 = 2
    private var awaitingAcknowledgment: Set<UInt16> = []
    private var pingPending = false

    init(_ transport: any ByteTransport) { self.transport = transport }

    func open(serial: String, code: String, keepAlive: UInt16) async throws {
        try await withTransportTimeout(transport, seconds: 60) { try await self.transport.open() }
        let clientID = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(23))
        try await send(.connect(.init(clientID: clientID,
                                      keepAlive: keepAlive, username: "bblp", password: Data(code.utf8))))
        let response = try await withTransportTimeout(transport) { try await self.next() }
        guard case .connAck(let sessionPresent, let result) = response, !sessionPresent else {
            throw PrinterConnectionError.invalidResponse
        }
        switch result {
        case .accepted: break
        case .badCredentials, .notAuthorized: throw PrinterConnectionError.invalidAccessCode
        case .serverUnavailable: throw PrinterConnectionError.unreachable
        default: throw PrinterConnectionError.invalidResponse
        }
        try await send(.subscribe(id: 1, subscriptions: [.init(filter: "device/\(serial)/report", qos: .atLeastOnce)]))
        try await withTransportTimeout(transport) { try await self.subscribeResponse() }
    }

    private func subscribeResponse() async throws {
        while true {
            let packet = try await next()
            switch packet {
            case .subAck(1, let codes):
                guard codes.count == 1, let code = codes.first else { throw PrinterConnectionError.invalidResponse }
                guard code != .rejected else { throw PrinterConnectionError.authorizationRequired }
                guard code == .qos0 || code == .qos1 else { throw PrinterConnectionError.invalidResponse }
                return
            case .publish:
                guard reports.count < 32 else { throw PrinterConnectionError.invalidResponse }
                reports.append(packet)
            default:
                throw PrinterConnectionError.invalidResponse
            }
        }
    }

    func publish(_ payload: Data, serial: String, acknowledge: Bool) async throws {
        var id: UInt16?
        if acknowledge {
            guard awaitingAcknowledgment.count < 32 else { throw PrinterConnectionError.busy }
            while awaitingAcknowledgment.contains(nextID) { advanceID() }
            id = nextID
            awaitingAcknowledgment.insert(nextID)
            advanceID()
        }
        try await send(.publish(topic: "device/\(serial)/request", payload: payload, id: id))
    }

    func readReport(serial: String) async throws -> Data? {
        let packet = reports.isEmpty ? try await next() : reports.removeFirst()
        switch packet {
        case .publish(let topic, let payload, let id, _, _):
            if let id { try await send(.pubAck(id: id)) }
            return topic == "device/\(serial)/report" ? payload : nil
        case .pingResponse:
            pingPending = false
            return nil
        case .pubAck(let id):
            awaitingAcknowledgment.remove(id)
            return nil
        default:
            throw PrinterConnectionError.invalidResponse
        }
    }

    private func advanceID() { nextID = nextID == .max ? 2 : nextID + 1 }

    func ping() async throws {
        guard !pingPending else { throw PrinterConnectionError.unreachable }
        pingPending = true
        try await send(.pingRequest)
    }

    func close() async { await transport.close() }

    private func send(_ packet: MQTTCodec.Packet) async throws {
        let bytes = try MQTTCodec.encode(packet)
        try await withTransportTimeout(transport) { try await self.transport.write(bytes) }
    }

    private func next() async throws -> MQTTCodec.Packet {
        while packets.isEmpty {
            guard let fragment = try await transport.read() else { throw PrinterConnectionError.unreachable }
            packets = try decoder.feed(fragment)[...]
        }
        return packets.removeFirst()
    }
}

public actor BambuConnection: PrinterConnection, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let host: String
    private let serial: String
    private let code: String
    private let trust: PrinterCertificateTrust
    private let factory: ByteTransportFactory
    private let makeFTPSFactory: @Sendable () -> ByteTransportFactory
    private var reportedCapabilities: PrinterCapabilities
    private let uploadedFileLocation: UploadedFileLocation
    private let keepAlive: UInt16
    private let firstRetry: Duration
    private var statesFeed = PrinterStates()
    private var bambu = BambuState()
    private var command = BambuCommand()
    private var generation: UUID?
    private var session: BambuMQTTSession?
    private var opening: Task<Void, any Error>?
    private var monitor: Task<Void, Never>?
    private var uploadTask: Task<String, any Error>?
    private var uploads: [String: (source: String, receipt: PrinterUpload)] = [:]
    private var pending: PendingCommand?
    private var lamps: [ChamberLamp: Bool] = [:]

    public enum UploadedFileLocation: Equatable, Sendable {
        case sdCard, ftp
    }

    private struct PendingCommand {
        let id: String
        let name: String
        let start: Bool
        let lightTarget: Bool?
        var outstanding: [String: ChamberLamp]
        var sent: Set<ChamberLamp> = []
        var probeSent = false
        let continuation: CheckedContinuation<Void, any Error>
        let timeout: Task<Void, Never>
        let sender: Task<Void, Never>
    }

    public init(host: String, serial: String, accessCode: String, trust: PrinterCertificateTrust,
                transport: @escaping ByteTransportFactory,
                ftpsTransport: (@Sendable () -> ByteTransportFactory)? = nil,
                capabilities: PrinterCapabilities = [], uploadedFileLocation: UploadedFileLocation = .sdCard,
                keepAlive: UInt16 = 30, firstRetry: Duration = .seconds(1)) {
        self.host = host
        self.serial = serial
        self.code = accessCode
        self.trust = trust
        self.factory = transport
        self.makeFTPSFactory = ftpsTransport ?? { transport }
        self.reportedCapabilities = capabilities
        self.uploadedFileLocation = uploadedFileLocation
        self.keepAlive = max(2, keepAlive)
        self.firstRetry = max(.milliseconds(1), min(firstRetry, .seconds(30)))
    }

    #if canImport(Network) && canImport(Security) && canImport(CryptoKit)
    public init(host: String, serial: String, accessCode: String, trust: PrinterCertificateTrust,
                capabilities: PrinterCapabilities = [],
                uploadedFileLocation: UploadedFileLocation = .sdCard) {
        self.init(host: host, serial: serial, accessCode: accessCode, trust: trust,
                  transport: NetworkByteTransport.factory, ftpsTransport: { FTPSByteTransport.factory() },
                  capabilities: capabilities, uploadedFileLocation: uploadedFileLocation)
    }
    #endif

    deinit {
        monitor?.cancel()
        statesFeed.finish()
    }

    public nonisolated var description: String { "Bambu LAN connection" }
    public nonisolated var debugDescription: String { description }
    public nonisolated var customMirror: Mirror { Mirror(self, children: [Mirror.Child]()) }

    public func states() -> AsyncStream<PrinterSnapshot> {
        statesFeed.subscribe { [weak self] id in Task { await self?.removeSubscriber(id) } }
    }

    private func removeSubscriber(_ id: UUID) { statesFeed.remove(id) }

    public func capabilities() -> PrinterCapabilities {
        bambu.amsUnits.isEmpty ? reportedCapabilities : reportedCapabilities.union(.ams)
    }

    public func connect() async throws {
        if statesFeed.snapshot.link == .connected { return }
        guard generation == nil else { throw PrinterConnectionError.busy }
        guard !serial.isEmpty, serial.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
        }) else { throw PrinterConnectionError.invalidResponse }
        guard !code.isEmpty, !code.utf8.contains(13), !code.utf8.contains(10), !code.utf8.contains(0) else {
            throw PrinterConnectionError.invalidAccessCode
        }

        let id = UUID()
        generation = id
        setLink(.connecting)
        do {
            try await establish(id: id)
        } catch {
            let failure = generation != id || Task.isCancelled ? .cancelled : PrinterConnectionError.network(error)
            if generation == id {
                generation = nil
                setLink(failure == .cancelled ? .disconnected : .failed(failure))
            }
            throw failure
        }
    }

    public func disconnect() async {
        generation = nil
        let handshake = opening
        opening = nil
        handshake?.cancel()
        monitor?.cancel()
        monitor = nil
        let previous = session
        session = nil
        resolveInterrupted()
        setLink(.disconnected)
        await previous?.close()
        _ = await handshake?.result
    }

    public func upload(file: URL, progress: @escaping PrinterUploadHandler) async throws -> PrinterUpload {
        guard statesFeed.snapshot.link == .connected, let id = generation else {
            throw PrinterConnectionError.unreachable
        }
        guard uploadTask == nil, pending == nil else { throw PrinterConnectionError.busy }
        let name = try uploadName(file)
        guard name.lowercased().hasSuffix(".3mf") else { throw PrinterConnectionError.invalidFile }
        let key = name.lowercased()
        // FTPS can give a same-sized replacement a unique remote path. Retire
        // receipts for both the original source and the destination before STOR.
        uploads = uploads.filter { $0.key != key && $0.value.source != key }
        let uploader = FTPSUploader(host: host, accessCode: code, trust: trust, makeFactory: makeFTPSFactory)
        let task = Task { try await uploader.upload(file: file, name: name, progress: progress) }
        uploadTask = task
        defer { uploadTask = nil }

        do {
            let path = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard !task.isCancelled, !Task.isCancelled, generation == id else {
                throw PrinterConnectionError.cancelled
            }
            let receipt = PrinterUpload(path: path)
            uploads[path.lowercased()] = (source: key, receipt: receipt)
            return receipt
        } catch {
            if task.isCancelled || Task.isCancelled { throw PrinterConnectionError.cancelled }
            let failure = PrinterConnectionError.network(error)
            if failure == .certificateChanged, generation == id {
                await disconnect()
                if generation == nil { setLink(.failed(failure)) }
            }
            throw failure
        }
    }

    public func cancelUpload() { uploadTask?.cancel() }

    public func start(_ job: PrinterJob) async throws {
        let receipt = job.upload
        var components = URLComponents()
        components.scheme = uploadedFileLocation == .sdCard ? "file" : "ftp"
        components.host = ""
        components.path = (uploadedFileLocation == .sdCard ? "/sdcard/" : "/") + job.upload.path
        guard let url = components.string else { throw PrinterConnectionError.invalidFile }
        let job = BambuCommand.PrintJob(fileURL: url, name: job.upload.path, plate: job.plate,
                                       amsMapping: job.amsMapping, useAMS: job.amsMapping.contains(where: { $0 >= 0 }),
                                       bedType: job.bedType, gcodeMD5: job.gcodeMD5, options: job.options)
        try await request(.startPrint(job), name: "project_file", upload: receipt)
    }

    /// Asks for a complete report; the answer arrives through `states()`.
    public func requestStatus() async throws {
        guard let session, statesFeed.snapshot.link == .connected else { throw PrinterConnectionError.unreachable }
        try await session.publish(try command.encode(.fullStatus), serial: serial, acknowledge: false)
    }

    public func pause() async throws { try await request(.pause, name: "pause") }
    public func resume() async throws { try await request(.resume, name: "resume") }
    public func stop() async throws { try await request(.stop, name: "stop") }
    public func set(_ setting: PrinterSetting) async throws {
        if case .light(let on) = setting { return try await setChamberLight(on) }
        guard let session, statesFeed.snapshot.link == .connected else { throw PrinterConnectionError.unreachable }
        guard !statesFeed.snapshot.isLocked else { throw PrinterConnectionError.authorizationRequired }
        guard pending == nil else { throw PrinterConnectionError.busy }
        guard !Task.isCancelled else { throw PrinterConnectionError.cancelled }
        let id = String(command.nextSequenceID)
        let message = try command.encode(setting: setting, snapshot: statesFeed.snapshot)
        try await submit(id: id, name: message.name, session: session, payloads: [(id, message.payload)],
                         timeoutSeconds: 8)
    }

    public func setChamberLight(_ on: Bool) async throws {
        try await request(.chamberLight(on), name: "ledctrl")
    }

    private func request(_ request: BambuCommand.Request, name: String, upload: PrinterUpload? = nil) async throws {
        guard let session, statesFeed.snapshot.link == .connected else { throw PrinterConnectionError.unreachable }
        let lightTarget: Bool?
        if case .chamberLight(let on) = request {
            guard !lamps.isEmpty else { throw PrinterConnectionError.commandRejected }
            lightTarget = on
        } else {
            guard bambu.requiresSignedCommands != true else { throw PrinterConnectionError.authorizationRequired }
            lightTarget = nil
        }
        guard pending == nil else { throw PrinterConnectionError.busy }
        guard !Task.isCancelled else { throw PrinterConnectionError.cancelled }
        let start = upload != nil
        if let upload {
            guard uploadTask == nil else { throw PrinterConnectionError.busy }
            guard uploads[upload.path.lowercased()]?.receipt == upload else { throw PrinterConnectionError.uploadNotConfirmed }
            // A cached idle report may predate a long FTPS transfer. Wait for a new job state.
            let probe = String(command.nextSequenceID)
            let payload = try command.encode(.fullStatus)
            do {
                try await submit(id: probe, name: "pushall", session: session,
                                 payloads: [(probe, payload)], timeoutSeconds: 8)
            } catch {
                if Task.isCancelled { throw PrinterConnectionError.cancelled }
                throw PrinterConnectionError.startStatusUnavailable
            }
            guard self.session === session, statesFeed.snapshot.link == .connected else {
                throw PrinterConnectionError.startStatusUnavailable
            }
            guard pending == nil, uploadTask == nil else { throw PrinterConnectionError.busy }
            guard uploads[upload.path.lowercased()]?.receipt == upload else { throw PrinterConnectionError.uploadNotConfirmed }
            guard bambu.requiresSignedCommands != true else { throw PrinterConnectionError.authorizationRequired }
            try Task.checkCancellation()
            try PrinterSnapshot.requireReadyToStart(statesFeed.snapshot.status, afterFailure: true)
        }
        let id = String(command.nextSequenceID)
        var outstanding: [String: ChamberLamp] = [:]
        let payloads: [(String, Data)]
        do {
            if lightTarget != nil {
                payloads = try lamps.keys.sorted { $0.rawValue < $1.rawValue }.map { lamp in
                    let sequence = String(command.nextSequenceID)
                    outstanding[sequence] = lamp
                    return (sequence, try command.encode(request, lamp: lamp))
                }
            } else {
                payloads = [(id, try command.encode(request))]
            }
        } catch { throw PrinterConnectionError.invalidFile }
        // Consume before dispatching the start. A lost reply can still mean the job started.
        if let upload { uploads.removeValue(forKey: upload.path.lowercased()) }
        try await submit(id: id, name: name, session: session, payloads: payloads,
                         timeoutSeconds: lightTarget == nil ? 12 : 8, start: start,
                         lightTarget: lightTarget, outstanding: outstanding)
    }

    private func submit(id: String, name: String, session: BambuMQTTSession, payloads: [(String, Data)],
                        timeoutSeconds: Int, start: Bool = false, lightTarget: Bool? = nil,
                        outstanding: [String: ChamberLamp] = [:]) async throws {
        let serial = self.serial

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(timeoutSeconds)) } catch { return }
                    await self?.complete(id: id, error: start ? .printStartUnconfirmed : .unreachable)
                }
                let sender = Task<Void, Never> { [weak self] in
                    await self?.sendPending(id: id, payloads: payloads, session: session, serial: serial, start: start)
                }
                pending = PendingCommand(id: id, name: name, start: start, lightTarget: lightTarget,
                                         outstanding: outstanding, continuation: continuation,
                                         timeout: timeout, sender: sender)
                if Task.isCancelled { cancelCommand(id: id) }
            }
        } onCancel: {
            Task { await self.cancelCommand(id: id) }
        }
    }

    private func sendPending(id: String, payloads: [(String, Data)], session: BambuMQTTSession,
                             serial: String, start: Bool) async {
        do {
            for (sequence, payload) in payloads {
                guard pending?.id == id, self.session === session else { return }
                if pending?.lightTarget == nil, bambu.requiresSignedCommands == true {
                    complete(id: id, error: .authorizationRequired)
                    return
                }
                if start {
                    do { try PrinterSnapshot.requireReadyToStart(statesFeed.snapshot.status, afterFailure: true) }
                    catch { complete(id: id, error: .network(error)); return }
                }
                if let lamp = pending?.outstanding[sequence] { pending?.sent.insert(lamp) }
                if pending?.name == "pushall" { pending?.probeSent = true }
                try await session.publish(payload, serial: serial, acknowledge: pending?.name != "pushall")
            }
        } catch { complete(id: id, error: start ? .printStartUnconfirmed : .network(error)) }
    }

    private func confirmLamp(sequence: String) {
        guard let lamp = pending?.outstanding[sequence], pending?.sent.contains(lamp) == true else { return }
        pending?.outstanding.removeValue(forKey: sequence)
        if let pending, pending.outstanding.isEmpty { complete(id: pending.id, error: nil) }
    }

    private func cancelCommand(id: String) {
        guard let pending, pending.id == id else { return }
        complete(id: id, error: pending.start ? .printStartUnconfirmed : .cancelled)
    }

    private func complete(id: String, error: PrinterConnectionError?) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        pending.timeout.cancel()
        if error == .printStartUnconfirmed || error == .cancelled || error == .unreachable {
            pending.sender.cancel()
        }
        if let error { pending.continuation.resume(throwing: error) }
        else { pending.continuation.resume() }
    }

    private func resolveInterrupted() {
        if let pending { complete(id: pending.id, error: pending.start ? .printStartUnconfirmed : .unreachable) }
    }

    private func establish(id: UUID) async throws {
        let candidate = BambuMQTTSession(factory(host, 8883, trust))
        session = candidate
        let handshake = Task { [serial, code, keepAlive] in
            try await candidate.open(serial: serial, code: code, keepAlive: keepAlive)
        }
        opening = handshake
        defer { if generation == id { opening = nil } }
        do {
            try await withTaskCancellationHandler { try await handshake.value } onCancel: { handshake.cancel() }
            guard generation == id, !Task.isCancelled else { throw PrinterConnectionError.cancelled }
            let payload = try command.encode(.fullStatus)
            try await candidate.publish(payload, serial: serial, acknowledge: false)
            guard generation == id, !Task.isCancelled else { throw PrinterConnectionError.cancelled }
            bambu.beginSession()
            lamps.removeAll()
            statesFeed.snapshot = PrinterSnapshot()
            setLink(.connected)
            watch(candidate, id: id)
        } catch {
            if session === candidate { session = nil }
            await candidate.close()
            throw error
        }
    }

    private func connectionLost(id: UUID) {
        guard generation == id, !Task.isCancelled else { return }
        session = nil
        resolveInterrupted()
        setLink(.reconnecting)
        retry(id: id, after: firstRetry)
    }

    private func retry(id: UUID, after delay: Duration) {
        monitor = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            await self?.reconnect(id: id, delay: delay)
        }
    }

    private func reconnect(id: UUID, delay: Duration) async {
        guard generation == id, !Task.isCancelled else { return }
        do {
            try await establish(id: id)
        } catch {
            guard generation == id, !Task.isCancelled else { return }
            let failure = PrinterConnectionError.network(error)
            switch failure {
            case .invalidAccessCode, .authorizationRequired, .certificateUntrusted, .certificateChanged:
                generation = nil
                monitor = nil
                setLink(.failed(failure))
            default:
                retry(id: id, after: min(delay + delay, .seconds(30)))
            }
        }
    }

    private func watch(_ session: BambuMQTTSession, id: UUID) {
        let serial = self.serial
        let interval = Duration.seconds(Int(keepAlive) / 2)
        monitor = Task { [weak self] in
            await withTaskGroup(of: Void.self) { tasks in
                tasks.addTask { [weak self] in
                    do {
                        while !Task.isCancelled {
                            if let payload = try await session.readReport(serial: serial) {
                                await self?.apply(payload, id: id)
                            }
                        }
                    } catch {}
                }
                tasks.addTask {
                    do {
                        while !Task.isCancelled {
                            try await Task.sleep(for: interval)
                            try await session.ping()
                        }
                    } catch {}
                }
                _ = await tasks.next()
                tasks.cancelAll()
                await session.close()
            }
            await self?.connectionLost(id: id)
        }
    }

    private func apply(_ data: Data, id: UUID) {
        guard generation == id else { return }
        guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let report = envelope["print"] as? [String: Any], report["command"] as? String == "push_status" {
            if let camera = report["ipcam"] as? [String: Any], !camera.isEmpty { reportedCapabilities.insert(.camera) }
            if report["msg"] as? Int == 0 || report["msg"] as? String == "0" {
                lamps.removeAll()
                statesFeed.snapshot.light = nil
            }
            var updates: [ChamberLamp: Bool] = [:]
            for case let entry as [String: Any] in report["lights_report"] as? [Any] ?? [] {
                guard let node = entry["node"] as? String, let lamp = ChamberLamp(rawValue: node),
                      let mode = entry["mode"] as? String, ["on", "off", "flashing"].contains(mode) else { continue }
                updates[lamp] = mode != "off"
            }
            if !updates.isEmpty {
                reportedCapabilities.insert(.light)
                lamps.merge(updates) { _, value in value }
                statesFeed.snapshot.light = lamps.values.contains(true)
                // Only fresh reports for lamps already sent can acknowledge a command.
                if let command = pending, let target = command.lightTarget {
                    for (sequence, lamp) in command.outstanding where updates[lamp] == target {
                        confirmLamp(sequence: sequence)
                    }
                }
            }
            let applied = (try? bambu.apply(report: data)) == true
            guard applied || !updates.isEmpty else { return }
            statesFeed.snapshot.bambu = bambu
            statesFeed.snapshot.status = bambu.printStatus
            statesFeed.snapshot.currentLayer = bambu.currentLayer
            statesFeed.snapshot.totalLayers = bambu.totalLayers
            statesFeed.snapshot.progressPercent = bambu.progressPercent.map(Double.init)
            statesFeed.snapshot.remainingSeconds = bambu.remainingMinutes.flatMap {
                let (seconds, overflow) = $0.multipliedReportingOverflow(by: 60)
                return overflow ? nil : seconds
            }
            statesFeed.snapshot.nozzle = .init(current: bambu.nozzle.current, target: bambu.nozzle.target)
            if !bambu.nozzles.isEmpty {
                let sortedNozzles = bambu.nozzles.values.sorted { $0.id < $1.id }
                let activeID = bambu.activeNozzleID ?? (sortedNozzles.contains(where: { $0.id == 0 }) ? 0 : sortedNozzles.first?.id)
                statesFeed.snapshot.tools = sortedNozzles.map { nozzle in
                    PrinterTool(
                        id: nozzle.id,
                        name: nil,
                        temperature: .init(current: nozzle.temperature.current, target: nozzle.temperature.target),
                        diameter: nozzle.diameter,
                        active: nozzle.id == activeID
                    )
                }
                if let activeID, let activeTemp = bambu.nozzles[activeID]?.temperature,
                   activeTemp.current != nil || activeTemp.target != nil {
                    statesFeed.snapshot.nozzle = .init(current: activeTemp.current, target: activeTemp.target)
                }
            } else if bambu.nozzle.current != nil || bambu.nozzle.target != nil {
                statesFeed.snapshot.tools = [PrinterTool(
                    id: 0,
                    name: nil,
                    temperature: .init(current: bambu.nozzle.current, target: bambu.nozzle.target),
                    diameter: nil,
                    active: true
                )]
            } else {
                statesFeed.snapshot.tools = []
            }
            statesFeed.snapshot.rack = bambu.rack.values.sorted { $0.id < $1.id }
            statesFeed.snapshot.bed = .init(current: bambu.bed.current, target: bambu.bed.target)
            statesFeed.snapshot.chamber = .init(current: bambu.chamber.current, target: bambu.chamber.target)
            bambu.controls.fill(&statesFeed.snapshot)
            if applied, let probe = pending, probe.name == "pushall", probe.probeSent,
               let status = report["gcode_state"] as? String, !status.isEmpty {
                complete(id: probe.id, error: nil)
            }
            statesFeed.publish()
            return
        }

        guard let pending, pending.name != "pushall",
              let response = envelope[pending.name == "ledctrl" ? "system" : "print"] as? [String: Any],
              response["command"] as? String == pending.name else { return }
        let sequence = response["sequence_id"] as? String ?? (response["sequence_id"] as? Int).map(String.init)
        guard let sequence, let result = (response["result"] as? String)?.lowercased() else { return }
        if pending.lightTarget != nil {
            guard let lamp = pending.outstanding[sequence], pending.sent.contains(lamp) else { return }
            if result == "success" { confirmLamp(sequence: sequence); return }
        } else if sequence != pending.id { return }
        if result == "success" {
            complete(id: pending.id, error: nil)
        } else {
            let reason = (response["reason"] as? String ?? "").lowercased()
            let denied = reason.contains("authoriz") || reason.contains("developer mode") || reason.contains("permission")
            complete(id: pending.id, error: denied ? .authorizationRequired : .commandRejected)
        }
    }

    private func setLink(_ link: PrinterSnapshot.Link) {
        if link != .connected {
            statesFeed.snapshot.controls.removeAll()
            uploads.removeAll()
            uploadTask?.cancel()
        }
        statesFeed.snapshot.link = link
        statesFeed.publish()
    }
}
