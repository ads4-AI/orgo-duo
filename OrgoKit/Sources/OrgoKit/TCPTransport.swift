import Foundation
import Network
import os

/// Plain RFB (VNC) over TCP, for a Mac reached by Tailscale or the local network.
public final class TCPTransport: ByteTransport, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "orgoduo.tcp")
    private let state = OSAllocatedUnfairLock(initialState: Status())
    private let host: String
    private let port: UInt16

    private struct Status {
        var ready = false
        var closed: StreamError?
        var waiters: [CheckedContinuation<Void, any Error>] = []
    }

    /// Opens a TCP connection and waits until it is ready, or throws a plain-English reason.
    public static func connect(host: String, port: UInt16, timeout: Duration = .seconds(10)) async throws -> TCPTransport {
        let transport = TCPTransport(host: host, port: port)
        try await withTaskCancellationHandler {
            try await transport.waitUntilReady(timeout: timeout)
        } onCancel: {
            transport.close()
        }
        return transport
    }

    private init(host: String, port: UInt16) {
        self.host = host
        self.port = port
        let endpoint = NWEndpoint.Host(host)
        let nwPort = NWEndpoint.Port(rawValue: port) ?? 5900
        connection = NWConnection(host: endpoint, port: nwPort, using: .tcp)
        connection.stateUpdateHandler = { [weak self] state in self?.handle(state) }
        connection.start(queue: queue)
    }

    public func receive() async throws -> Data {
        try await waitUntilReady(timeout: .seconds(10))
        return try await withCheckedThrowingContinuation { next in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 << 10) { data, _, isComplete, error in
                if let error {
                    next.resume(throwing: self.mapped(error))
                } else if let data, !data.isEmpty {
                    next.resume(returning: data)
                } else if isComplete {
                    next.resume(throwing: StreamError.closed(code: 1000, reason: "The computer closed the connection."))
                } else {
                    next.resume(throwing: StreamError.closed(code: 1006, reason: "Connection lost"))
                }
            }
        }
    }

    public func send(_ data: Data) async throws {
        try await waitUntilReady(timeout: .seconds(10))
        try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { next.resume(throwing: self.mapped(error)) } else { next.resume() }
            })
        }
    }

    public func close() {
        connection.cancel()
        fail(StreamError.closed(code: 1000, reason: "closed here"))
    }

    private func waitUntilReady(timeout: Duration) async throws {
        if state.withLock({ $0.ready }) { return }
        if let closed = state.withLock({ $0.closed }) { throw closed }
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await self.awaitReady() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw StreamError.refused(Self.unreachable(host: self.host, port: self.port, detail: "timed out"))
            }
            do {
                try await group.next()
                group.cancelAll()
            } catch {
                group.cancelAll()
                close()
                throw error
            }
        }
    }

    private func awaitReady() async throws {
        try await withCheckedThrowingContinuation { (next: CheckedContinuation<Void, any Error>) in
            let already: Result<Void, StreamError>? = state.withLock { status in
                if status.ready { return .success(()) }
                if let closed = status.closed { return .failure(closed) }
                status.waiters.append(next)
                return nil
            }
            if let already { next.resume(with: already.mapError { $0 }) }
        }
    }

    private func handle(_ update: NWConnection.State) {
        switch update {
        case .ready:
            let waiters = state.withLock { status -> [CheckedContinuation<Void, any Error>] in
                status.ready = true
                defer { status.waiters.removeAll() }
                return status.waiters
            }
            for waiter in waiters { waiter.resume() }
        case .failed(let error):
            fail(mapped(error))
        case .cancelled:
            fail(StreamError.closed(code: 1000, reason: "closed here"))
        default:
            break
        }
    }

    private func fail(_ error: StreamError) {
        let waiters = state.withLock { status -> [CheckedContinuation<Void, any Error>] in
            if status.closed == nil { status.closed = error }
            defer { status.waiters.removeAll() }
            return status.waiters
        }
        for waiter in waiters { waiter.resume(throwing: error) }
    }

    private func mapped(_ error: NWError) -> StreamError {
        if let closed = state.withLock({ $0.closed }) { return closed }
        switch error {
        case .posix(let code) where code == .ECONNREFUSED:
            return .refused("Nothing answered on \(host) port \(port). Turn on Screen Sharing on the Mac, and check the port.")
        case .posix(let code) where code == .ETIMEDOUT || code == .ENETUNREACH || code == .EHOSTUNREACH:
            return .refused(Self.unreachable(host: host, port: port, detail: "the network did not answer"))
        case .dns:
            return .refused("Couldn't find \(host). Check the Tailscale name, and that Tailscale is on for this iPhone.")
        default:
            let text = error.localizedDescription
            if text.localizedCaseInsensitiveContains("offline") || text.localizedCaseInsensitiveContains("unreach") {
                return .refused(Self.unreachable(host: host, port: port, detail: text))
            }
            return .refused(Self.unreachable(host: host, port: port, detail: text))
        }
    }

    static func unreachable(host: String, port: UInt16, detail: String) -> String {
        "Couldn't reach \(host) on port \(port) over Tailscale or the local network. Check that the Mac is awake, Screen Sharing is on, and Tailscale is connected. (\(detail))"
    }
}
