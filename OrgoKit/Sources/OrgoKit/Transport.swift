import Foundation
import os

/// A two-way byte pipe. The desktop stream is RFB (VNC) carried in WebSocket messages, whose boundaries mean nothing.
public protocol ByteTransport: Sendable {
    func receive() async throws -> Data
    func send(_ data: Data) async throws
    func close()
}

public enum StreamError: Error, Equatable, Sendable {
    /// The stream ended. `code` is Orgo's WebSocket close code (4001, 4003, 4008…), or 1006 when there was none.
    case closed(code: Int, reason: String)
    case refused(String)
    case malformed(String)
}

public final class WebSocketTransport: NSObject, ByteTransport, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let closing = OSAllocatedUnfairLock<StreamError?>(initialState: nil)
    private var session: URLSession!
    private var task: URLSessionWebSocketTask!

    public init(url: URL) {
        super.init()
        session = URLSession(configuration: .secret, delegate: self, delegateQueue: nil)
        task = session.webSocketTask(with: url)
        task.maximumMessageSize = 64 << 20
        task.resume()
    }

    public func receive() async throws -> Data {
        do {
            switch try await task.receive() {
            case .data(let data): return data
            case .string(let text): return Data(text.utf8)
            @unknown default: throw StreamError.malformed("Unknown WebSocket message")
            }
        } catch {
            throw reasonForClosing(error)
        }
    }

    public func send(_ data: Data) async throws {
        do { try await task.send(.data(data)) } catch { throw reasonForClosing(error) }
    }

    public func close() {
        task.cancel(with: .goingAway, reason: nil)
        session.finishTasksAndInvalidate()
    }

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        let text = reason.map { String(decoding: $0, as: UTF8.self) } ?? ""
        closing.withLock { $0 = .closed(code: closeCode.rawValue, reason: text) }
    }

    public func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(nil) }  // The address holds the computer's password.

    /// Never passes the system error on: its details hold the stream URL, and with it the computer's password.
    private func reasonForClosing(_ error: any Error) -> StreamError {
        if let known = error as? StreamError { return known }
        if let closed = closing.withLock({ $0 }) { return closed }
        let code = task.closeCode.rawValue
        if code > 0 {
            let text = task.closeReason.map { String(decoding: $0, as: UTF8.self) } ?? ""
            return .closed(code: code, reason: text)
        }
        if let http = task.response as? HTTPURLResponse, http.statusCode != 101 {
            return .closed(code: http.statusCode, reason: "HTTP \(http.statusCode)")
        }
        return .closed(code: 1006, reason: (error as? URLError).map { "Network error \($0.code.rawValue)" } ?? "Connection lost")
    }
}

/// Reads exact byte counts from a transport. Used by one task only.
final class ByteReader {
    private let transport: any ByteTransport
    private let heard: OSAllocatedUnfairLock<ContinuousClock.Instant>
    private var buffer: [UInt8] = []
    private var offset = 0

    /// `heard` is set to the time of each arrival.
    init(_ transport: any ByteTransport, heard: OSAllocatedUnfairLock<ContinuousClock.Instant> = .init(initialState: .now)) {
        self.transport = transport
        self.heard = heard
    }

    private func fill(_ count: Int) async throws {
        while buffer.count - offset < count {
            let data = try await transport.receive()
            heard.withLock { $0 = .now }
            if offset > 0 {
                buffer.removeFirst(offset)
                offset = 0
            }
            buffer.append(contentsOf: data)
        }
    }

    func bytes(_ count: Int) async throws -> [UInt8] {
        guard count >= 0 else { throw StreamError.malformed("Negative length") }
        try await fill(count)
        defer { offset += count }
        return Array(buffer[offset..<offset + count])
    }

    func skip(_ count: Int) async throws {
        try await fill(count)
        offset += count
    }

    func u8() async throws -> UInt8 {
        try await fill(1)
        defer { offset += 1 }
        return buffer[offset]
    }

    func u16() async throws -> Int {
        try await fill(2)
        defer { offset += 2 }
        return Int(buffer[offset]) << 8 | Int(buffer[offset + 1])
    }

    func u32() async throws -> UInt32 {
        try await fill(4)
        defer { offset += 4 }
        return buffer[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    func i32() async throws -> Int { Int(Int32(bitPattern: try await u32())) }
}

/// Bytes waiting to be sent. Pointer moves that have not left yet are replaced by the newest one, so a slow network
/// makes the pointer jump rather than lag further and further behind.
final class Outbox: Sendable {
    private struct State {
        var isOpen = false
        var bytes: [UInt8] = []
        var trailingMoveMask: UInt8?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let wake: AsyncStream<Void>.Continuation
    let wakeups: AsyncStream<Void>

    init() { (wakeups, wake) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1)) }

    func open() { state.withLock { $0.isOpen = true } }

    func append(_ message: [UInt8]) { append(message, moveMask: nil) }

    func appendMove(_ message: [UInt8], mask: UInt8) { append(message, moveMask: mask) }

    private func append(_ message: [UInt8], moveMask: UInt8?) {
        let accepted = state.withLock { state in
            guard state.isOpen else { return false }
            if let moveMask, state.trailingMoveMask == moveMask { state.bytes.removeLast(message.count) }
            state.bytes += message
            state.trailingMoveMask = moveMask
            return true
        }
        if accepted { wake.yield() }
    }

    func drain() -> Data {
        state.withLock { state in
            defer {
                state.bytes.removeAll(keepingCapacity: true)
                state.trailingMoveMask = nil
            }
            return Data(state.bytes)
        }
    }
}
