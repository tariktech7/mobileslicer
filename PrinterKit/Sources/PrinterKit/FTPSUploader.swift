import Foundation

struct FTPReply: Equatable, Sendable {
    let code: Int
    let message: String
}

struct FTPReplyDecoder: Sendable {
    private var bytes = Data()
    private var multilineCode: Int?
    private var lines = 0

    mutating func feed(_ data: Data) throws -> [FTPReply] {
        let limit = 65_536
        guard data.count <= limit * 2 - bytes.count else { throw PrinterConnectionError.invalidResponse }
        bytes.append(data)
        var replies: [FTPReply] = []
        while let delimiter = bytes.range(of: Data([13, 10])) {
            let line = bytes.prefix(upTo: delimiter.lowerBound)
            guard line.count <= limit else { throw PrinterConnectionError.invalidResponse }
            bytes.removeSubrange(..<delimiter.upperBound)
            let prefix = line.prefix(4)
            let code = prefix.count >= 3 ? Int(String(decoding: prefix.prefix(3), as: UTF8.self)) : nil
            let separator = prefix.last
            if let multilineCode {
                lines += 1
                guard lines <= 256 else { throw PrinterConnectionError.invalidResponse }
                guard code == multilineCode, prefix.count == 4, separator == 32 else { continue }
                self.multilineCode = nil
            } else {
                guard let code, (100...599).contains(code), prefix.count == 4 else {
                    throw PrinterConnectionError.invalidResponse
                }
                if separator == 45 {
                    multilineCode = code
                    lines = 0
                    continue
                }
                guard separator == 32 else { throw PrinterConnectionError.invalidResponse }
            }
            guard let code else { throw PrinterConnectionError.invalidResponse }
            replies.append(FTPReply(code: code, message: String(decoding: line.dropFirst(4), as: UTF8.self)))
        }
        guard bytes.count <= limit else { throw PrinterConnectionError.invalidResponse }
        return replies
    }
}

private actor FTPControl {
    private let transport: any ByteTransport
    private var decoder = FTPReplyDecoder()
    private var pending: ArraySlice<FTPReply> = []

    init(transport: any ByteTransport) { self.transport = transport }

    func close() async { await transport.close() }

    func reply(timeout: Int = 15) async throws -> FTPReply {
        try await withTransportTimeout(transport, seconds: timeout) { try await self.nextReply() }
    }

    private func nextReply() async throws -> FTPReply {
        while pending.isEmpty {
            guard let bytes = try await transport.read() else { throw PrinterConnectionError.unreachable }
            pending = try decoder.feed(bytes)[...]
        }
        return pending.removeFirst()
    }

    func send(_ line: String) async throws {
        let bytes = Data((line + "\r\n").utf8)
        try await withTransportTimeout(transport) { try await self.transport.write(bytes) }
    }

    func command(_ line: String) async throws -> FTPReply {
        try await send(line)
        return try await reply()
    }
}

struct FTPSUploader: Sendable, RedactedPrinterClient {
    let host: String
    let accessCode: String
    let trust: PrinterCertificateTrust
    let makeFactory: @Sendable () -> ByteTransportFactory
    var completionTimeout = 90

    private enum RemoteSize: Equatable {
        case bytes(Int64)
        case missing
        case unavailable
    }

    func upload(file: URL, name: String, progress: @escaping PrinterUploadHandler) async throws -> String {
        guard !accessCode.utf8.contains(13), !accessCode.utf8.contains(10), !accessCode.utf8.contains(0) else {
            throw PrinterConnectionError.invalidAccessCode
        }
        let source: FileHandle
        let size: UInt64
        do {
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw PrinterConnectionError.invalidFile
            }
            source = try FileHandle(forReadingFrom: file)
            size = try source.seekToEnd()
            try source.seek(toOffset: 0)
        } catch { throw PrinterConnectionError.invalidFile }
        defer { try? source.close() }
        guard size > 0, let total = Int64(exactly: size) else { throw PrinterConnectionError.invalidFile }
        let factory = makeFactory()
        do {
            let path = try await withControl(factory: factory, protectedData: true) { control in
                // Never replace a file that is already on the printer; it may even be printing.
                var path = name
                var number = 1
                var existing = try await remoteSize(path, on: control)
                while case .bytes = existing {
                    number += 1
                    path = number < 50 ? numbered(name, number) : numbered(name, UUID().uuidString.lowercased())
                    guard number <= 50 else { throw PrinterConnectionError.uploadNotConfirmed }
                    existing = try await remoteSize(path, on: control)
                }
                let port = try await passivePort(control)
                let data = factory(host, port, trust)
                let completion = try await transfer(source, total: total, name: path, data: data,
                                                    control: control, progress: progress)
                try Task.checkCancellation()
                if let completion, completion.code != 426 {
                    try expectStore(completion, [226, 250])
                } else {
                    guard existing != .unavailable else { throw PrinterConnectionError.uploadNotConfirmed }
                    if completion == nil { await control.close() }
                    try await confirmSize(total, path: path, control: completion == nil ? nil : control)
                }
                return path
            }
            try Task.checkCancellation()
            progress(.init(bytesSent: total, totalBytes: total))
            return path
        } catch {
            if Task.isCancelled { throw PrinterConnectionError.cancelled }
            throw PrinterConnectionError.network(error)
        }
    }

    private func withControl<T: Sendable>(factory: ByteTransportFactory, protectedData: Bool = false,
                                         operation: (FTPControl) async throws -> T) async throws -> T {
        let controlTransport = factory(host, 990, trust)
        let control = FTPControl(transport: controlTransport)

        do {
            let result = try await withTaskCancellationHandler {
                try await withTransportTimeout(controlTransport) { try await controlTransport.open() }
                try expect(try await control.reply(), [220])
                let user = try await control.command("USER bblp")
                if user.code != 230 {
                    try expect(user, [331])
                    try expect(try await control.command("PASS " + accessCode), [230])
                }
                if protectedData {
                    try expect(try await control.command("PBSZ 0"), [200])
                    try expect(try await control.command("PROT P"), [200])
                }
                try expect(try await control.command("TYPE I"), [200])
                return try await operation(control)
            } onCancel: {
                Task { await controlTransport.close() }
            }
            await controlTransport.close()
            return result
        } catch {
            await controlTransport.close()
            throw error
        }
    }

    private func transfer(_ source: FileHandle, total: Int64, name: String, data: any ByteTransport,
                          control: FTPControl, progress: @escaping PrinterUploadHandler) async throws -> FTPReply? {
        let opening = Task {
            do { try await withTransportTimeout(data) { try await data.open() } }
            catch {
                // A server can wait for TLS before sending 150. Wake the control reader on a pin failure.
                let failure = PrinterConnectionError.network(error)
                if failure == .certificateChanged || failure == .certificateUntrusted { await control.close() }
                throw failure
            }
        }
        do {
            let completion: FTPReply? = try await withTaskCancellationHandler {
                try await control.send("STOR " + name)
                try expectStore(try await control.reply(), [125, 150])
                try await opening.value
                try Task.checkCancellation()
                progress(.init(bytesSent: 0, totalBytes: total))
                var sent: Int64 = 0
                while sent < total {
                    try Task.checkCancellation()
                    let bytes: Data
                    do {
                        bytes = try source.read(upToCount: Int(min(65_536, total - sent))) ?? Data()
                    } catch { throw PrinterConnectionError.invalidFile }
                    guard !bytes.isEmpty else { throw PrinterConnectionError.invalidFile }
                    try await withTransportTimeout(data) { try await data.write(bytes) }
                    sent += Int64(bytes.count)
                    if sent < total { progress(.init(bytesSent: sent, totalBytes: total)) }
                }
                try await withTransportTimeout(data) { try await data.finishWriting() }
                do {
                    return try await control.reply(timeout: completionTimeout)
                } catch PrinterConnectionError.unreachable {
                    return nil
                }
            } onCancel: {
                opening.cancel()
                Task { await data.close() }
            }
            await data.close()
            return completion
        } catch {
            opening.cancel()
            await data.close()
            if case .failure(let cause) = await opening.result,
               let failure = cause as? PrinterConnectionError,
               failure == .certificateChanged || failure == .certificateUntrusted {
                throw failure
            }
            throw error
        }
    }

    private func remoteSize(_ path: String, on control: FTPControl) async throws -> RemoteSize {
        let reply = try await control.command("SIZE " + path)
        switch reply.code {
        case 213:
            guard let size = Int64(reply.message.trimmingCharacters(in: .whitespaces)), size >= 0 else {
                throw PrinterConnectionError.invalidResponse
            }
            return .bytes(size)
        case 550:
            return .missing
        case 500, 501, 502, 504, 553:
            return .unavailable
        default:
            try expect(reply, [213])
            throw PrinterConnectionError.invalidResponse
        }
    }

    private func confirmSize(_ total: Int64, path: String, control: FTPControl?) async throws {
        try Task.checkCancellation()
        if let control {
            do {
                guard try await remoteSize(path, on: control) == .bytes(total) else {
                    throw PrinterConnectionError.uploadNotConfirmed
                }
                try Task.checkCancellation()
                return
            } catch PrinterConnectionError.unreachable {
                await control.close()
            } catch PrinterConnectionError.invalidResponse {
                // A late transfer reply can leave this connection out of sync.
                await control.close()
            }
        }
        try Task.checkCancellation()
        let size = try await withControl(factory: makeFactory()) { try await remoteSize(path, on: $0) }
        guard size == .bytes(total) else { throw PrinterConnectionError.uploadNotConfirmed }
    }

    private func numbered(_ name: String, _ addition: any CustomStringConvertible) -> String {
        let suffix = name.lowercased().hasSuffix(".gcode.3mf") ? ".gcode.3mf" : ".3mf"
        return String(name.dropLast(suffix.count)) + " \(addition)" + String(name.suffix(suffix.count))
    }

    private func expectStore(_ reply: FTPReply, _ expected: [Int]) throws {
        if reply.code == 553 { throw PrinterConnectionError.storageUnavailable }
        try expect(reply, expected)
    }

    private func passivePort(_ control: FTPControl) async throws -> UInt16 {
        let reply = try await control.command("EPSV")
        if reply.code == 229 {
            let fields = try passiveFields(reply)
            guard let delimiter = fields.first else { throw PrinterConnectionError.invalidResponse }
            let parts = fields.split(separator: delimiter, omittingEmptySubsequences: false)
            guard parts.count == 5, parts[0].isEmpty, parts[1].isEmpty, parts[2].isEmpty,
                  parts[4].isEmpty, let port = UInt16(parts[3]), port > 0, port != 990 else {
                throw PrinterConnectionError.invalidResponse
            }
            return port
        }

        guard [500, 501, 502, 504, 522].contains(reply.code) else {
            try expect(reply, [229])
            throw PrinterConnectionError.invalidResponse
        }
        let legacy = try await control.command("PASV")
        try expect(legacy, [227])
        let parts = try passiveFields(legacy).split(separator: ",", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { UInt8($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 6, numbers.count == 6 else { throw PrinterConnectionError.invalidResponse }
        let port = (UInt16(numbers[4]) << 8) | UInt16(numbers[5])
        guard port > 0, port != 990 else { throw PrinterConnectionError.invalidResponse }
        return port
    }

    private func passiveFields(_ reply: FTPReply) throws -> Substring {
        guard let start = reply.message.firstIndex(of: "("),
              let end = reply.message[start...].firstIndex(of: ")") else {
            throw PrinterConnectionError.invalidResponse
        }
        return reply.message[reply.message.index(after: start)..<end]
    }

    private func expect(_ reply: FTPReply, _ expected: [Int]) throws {
        guard !expected.contains(reply.code) else { return }
        switch reply.code {
        case 421, 425, 426: throw PrinterConnectionError.unreachable
        case 530, 430: throw PrinterConnectionError.invalidAccessCode
        case 450, 550, 553: throw PrinterConnectionError.commandRejected
        case 452, 552: throw PrinterConnectionError.storageFull
        case 522: throw PrinterConnectionError.ftpsSessionRejected
        case 532, 534: throw PrinterConnectionError.authorizationRequired
        default: throw PrinterConnectionError.invalidResponse
        }
    }
}
