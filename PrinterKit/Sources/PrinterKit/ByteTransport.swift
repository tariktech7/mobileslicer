import Foundation

/// One connection and one reader. close() must unblock pending I/O.
public protocol ByteTransport: Sendable {
    func open() async throws
    func read() async throws -> Data?
    func write(_ data: Data) async throws
    func finishWriting() async throws
    func close() async
}

public typealias ByteTransportFactory = @Sendable (String, UInt16, PrinterCertificateTrust) -> any ByteTransport

public struct PrinterFingerprint: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let sha256: Data

    public init?(sha256: Data) {
        guard sha256.count == 32 else { return nil }
        self.sha256 = sha256
    }

    public var description: String {
        sha256.map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

/// A pin belongs to one configured printer. Supply a saved pin when recreating its connection.
public actor PrinterCertificateTrust {
    public typealias Approval = @Sendable (PrinterFingerprint) async -> Bool

    public private(set) var fingerprint: PrinterFingerprint?
    private let approve: Approval
    private struct Pending {
        let id: UUID
        let fingerprint: PrinterFingerprint
        let approval: Task<Void, Never>
        var waiters: [UUID: CheckedContinuation<Void, any Error>]
    }

    private var pending: Pending?

    public init(savedFingerprint: PrinterFingerprint? = nil, approve: @escaping Approval) {
        fingerprint = savedFingerprint
        self.approve = approve
    }

    public func verify(_ candidate: PrinterFingerprint) async throws {
        let waiter = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: PrinterConnectionError.cancelled)
                } else if let expected = fingerprint ?? pending?.fingerprint, expected != candidate {
                    continuation.resume(throwing: PrinterConnectionError.certificateChanged)
                } else if fingerprint != nil {
                    continuation.resume()
                } else if pending != nil {
                    pending?.waiters[waiter] = continuation
                } else {
                    let approve = self.approve
                    let id = UUID()
                    let approval = Task { [weak self] in
                        let accepted = await approve(candidate)
                        await self?.resolve(id: id, accepted: accepted)
                    }
                    pending = Pending(id: id, fingerprint: candidate, approval: approval, waiters: [waiter: continuation])
                }
            }
        } onCancel: {
            Task { await self.cancel(waiter) }
        }
    }

    private func cancel(_ waiter: UUID) {
        guard let continuation = pending?.waiters.removeValue(forKey: waiter) else { return }
        if pending?.waiters.isEmpty == true {
            pending?.approval.cancel()
            pending = nil
        }
        continuation.resume(throwing: PrinterConnectionError.cancelled)
    }

    private func resolve(id: UUID, accepted: Bool) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        if accepted { fingerprint = pending.fingerprint }
        for waiter in pending.waiters.values {
            if accepted { waiter.resume() }
            else { waiter.resume(throwing: PrinterConnectionError.certificateUntrusted) }
        }
    }
}

func withTransportTimeout<T: Sendable>(
    _ transport: any ByteTransport, seconds: Int = 15,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { tasks in
        tasks.addTask {
            try Task.checkCancellation()
            return try await operation()
        }
        tasks.addTask {
            try await Task.sleep(for: .seconds(seconds))
            await transport.close()
            throw PrinterConnectionError.unreachable
        }
        defer { tasks.cancelAll() }
        return try await withTaskCancellationHandler {
            guard let result = try await tasks.next() else { throw PrinterConnectionError.unreachable }
            return result
        } onCancel: {
            Task { await transport.close() }
        }
    }
}
