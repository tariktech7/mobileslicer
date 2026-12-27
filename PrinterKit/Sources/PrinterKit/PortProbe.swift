import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Asks many addresses at once whether a port is open. A connection is closed again before anything is sent.
enum PortProbe {
    struct Result: Sendable {
        var open: [(host: String, port: UInt16)] = []
        /// Hosts that answered at all, also with a refusal
        var alive: Set<String> = []
    }

    @Sendable static func open(_ hosts: [String], _ ports: [UInt16]) async -> Result {
        let stop = Flag()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: run(ports.flatMap { port in hosts.map { ($0, port) } }, stop: stop))
                }
            }
        } onCancel: { stop.set() }
    }

    /// iOS allows 256 open files per app, so at most 64 sockets. A sleeping Wi-Fi printer needs most of a second.
    private static func run(_ targets: [(host: String, port: UInt16)], stop: Flag, atOnce: Int = 64, patience: TimeInterval = 0.9) -> Result {
        var result = Result(), next = 0
        var waiting: [(socket: Int32, target: Int, until: Date)] = []
        defer { for item in waiting { close(item.socket) } }
        while !stop.isSet, next < targets.count || !waiting.isEmpty {
            while next < targets.count, waiting.count < atOnce {
                let index = next
                next += 1
                guard let (descriptor, done) = start(targets[index]) else { continue }
                if let done {
                    close(descriptor)
                    note(done, targets[index], in: &result)
                } else {
                    waiting.append((descriptor, index, Date().addingTimeInterval(patience)))
                }
            }
            guard !waiting.isEmpty else { continue }
            var polls = waiting.map { pollfd(fd: $0.socket, events: Int16(POLLOUT), revents: 0) }
            _ = poll(&polls, nfds_t(polls.count), 50)
            let now = Date()
            var left: [(socket: Int32, target: Int, until: Date)] = []
            for (item, state) in zip(waiting, polls) {
                if state.revents != 0 {
                    var code: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
                    getsockopt(item.socket, SOL_SOCKET, SO_ERROR, &code, &size)
                    close(item.socket)
                    note(code, targets[item.target], in: &result)
                } else if now >= item.until {
                    close(item.socket)
                } else {
                    left.append(item)
                }
            }
            waiting = left
        }
        return result
    }

    private static func note(_ code: Int32, _ target: (host: String, port: UInt16), in result: inout Result) {
        if code == 0 { result.open.append(target) }
        if code == 0 || code == ECONNREFUSED { result.alive.insert(target.host) }
    }

    /// The socket, and the result if it is already known
    private static func start(_ target: (host: String, port: UInt16)) -> (Int32, Int32?)? {
        var address = sockaddr_in()
        guard inet_pton(AF_INET, target.host, &address.sin_addr) == 1 else { return nil }
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = target.port.bigEndian
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        #else
        let descriptor = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #endif
        guard descriptor >= 0 else { return nil }
        guard fcntl(descriptor, F_SETFL, O_NONBLOCK) >= 0 else { close(descriptor); return nil }
        let reply = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        if reply == 0 { return (descriptor, 0) }
        return (descriptor, errno == EINPROGRESS ? nil : errno)
    }

    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }
}
