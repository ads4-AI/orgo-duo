import Foundation
import os
import Testing
@testable import OrgoKit

/// Plays the computer's side of the stream from a script, then answers one-pixel requests until told to go silent.
private final class FakeComputer: ByteTransport {
    private struct State {
        var queue: [Data]
        var waiting: CheckedContinuation<Data, any Error>?
        var isSilent = false
        var isClosed = false
        var requests = 0
        var heard: [Data] = []
    }

    private let state: OSAllocatedUnfairLock<State>
    var requests: Int { state.withLock { $0.requests } }

    /// Every packet sent to it.
    var heard: [Data] { state.withLock { $0.heard } }

    /// `says` follows the greeting.
    init(greets: Bool = true, says: [UInt8] = []) {
        var screen: [UInt8] = [0, 0, 0, 0]  // Security accepted.
        screen += [0, 4, 0, 2] + Array(repeating: 0, count: 16) + [0, 0, 0, 1] + Array("x".utf8)
        let script = [Data("RFB 003.008\n".utf8), Data([1, 1]), Data(screen)] + (says.isEmpty ? [] : [Data(says)])
        state = .init(initialState: State(queue: greets ? script : []))
    }

    func goSilent() { state.withLock { $0.isSilent = true } }

    func receive() async throws -> Data {
        try await withCheckedThrowingContinuation { next in
            state.withLock { state in
                if state.isClosed {
                    next.resume(throwing: StreamError.closed(code: 1000, reason: "closed here"))
                } else if state.queue.isEmpty {
                    state.waiting = next
                } else {
                    next.resume(returning: state.queue.removeFirst())
                }
            }
        }
    }

    func send(_ data: Data) async throws {
        state.withLock { $0.heard.append(data) }
        guard data.suffix(10) == Data([3, 0, 0, 0, 0, 0, 0, 1, 0, 1]) else { return }
        // One raw pixel at 0,0.
        let answer = Data([0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 1, 0, 0, 0, 0, 9, 8, 7, 0])
        state.withLock { state in
            state.requests += 1
            guard !state.isSilent else { return }
            if let waiting = state.waiting {
                state.waiting = nil
                waiting.resume(returning: answer)
            } else {
                state.queue.append(answer)
            }
        }
    }

    func close() {
        state.withLock { state in
            state.isClosed = true
            state.waiting?.resume(throwing: StreamError.closed(code: 1000, reason: "closed here"))
            state.waiting = nil
        }
    }
}

struct RFBSessionTests {
    private func end(of session: RFBSession) async -> (any Error)? {
        do { try await session.run(); return nil } catch { return error }
    }

    @Test(.timeLimit(.minutes(1))) func aStillScreenStaysConnectedAndADeadOneDoesNot() async {
        let computer = FakeComputer()
        let session = RFBSession(transport: computer, password: "", patience: .milliseconds(300))
        let start = ContinuousClock.now
        async let ending = end(of: session)
        try? await Task.sleep(for: .milliseconds(1200))
        #expect(computer.requests >= 3)
        computer.goSilent()
        let error = await ending
        #expect(error as? StreamError == .closed(code: 1006, reason: "No answer"))
        #expect(start.duration(to: .now) > .milliseconds(1400))
    }

    @Test(.timeLimit(.minutes(1))) func aComputerThatNeverGreetsIsGivenUp() async {
        let session = RFBSession(transport: FakeComputer(greets: false), password: "", patience: .milliseconds(300))
        #expect(await end(of: session) as? StreamError == .closed(code: 1006, reason: "No answer"))
    }

    @Test(.timeLimit(.minutes(1))) func cancellingEndsTheSession() async {
        let session = RFBSession(transport: FakeComputer(), password: "", patience: .seconds(30))
        let task = Task { await end(of: session) }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        #expect(await task.value is CancellationError)
    }

    // MARK: What a server has said it understands

    /// Runs a session against a computer that says this after its greeting, and returns the last message `act` made it send.
    private func lastMessage(to computer: FakeComputer, _ act: (RFBSession) -> Void) async -> Data? {
        let session = RFBSession(transport: computer, password: "", patience: .seconds(30))
        let running = Task { await end(of: session) }
        defer { running.cancel() }
        try? await Task.sleep(for: .milliseconds(150))
        let before = computer.heard.count
        act(session)
        try? await Task.sleep(for: .milliseconds(100))
        return computer.heard.dropFirst(before).last
    }

    private static let richClipboard: [UInt8] = [3, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xF8, 0x1F, 0, 0, 1, 0, 0, 0, 0]
    private static let resizable: [UInt8] =
        [0, 0, 0, 1, 0, 0, 0, 0, 0, 4, 0, 2, 0xFF, 0xFF, 0xFE, 0xCC, 1, 0, 0, 0] + Array(repeating: 0, count: 12) + [0, 4, 0, 2]
        + Array(repeating: 0, count: 4)

    /// Windows' server hangs up when asked to resize.
    @Test(.timeLimit(.minutes(1))) func aSizeIsOnlyAskedOfAComputerThatOffersIt() async {
        #expect(await lastMessage(to: FakeComputer()) { $0.requestSize(PixelSize(width: 800, height: 600)) } == nil)
        let asked = await lastMessage(to: FakeComputer(says: Self.resizable)) { $0.requestSize(PixelSize(width: 800, height: 600)) }
        #expect(asked?.first == 251)
    }

    @Test(.timeLimit(.minutes(1))) func plainTextGoesToAServerThatKnowsNothingElse() async {
        let plain = await lastMessage(to: FakeComputer()) { #expect($0.setClipboard("café")) }
        #expect(plain == Data([6, 0, 0, 0, 0, 0, 0, 4, 0x63, 0x61, 0x66, 0xE9]))
        let refused = await lastMessage(to: FakeComputer()) { #expect(!$0.setClipboard("π")) }
        #expect(refused == nil)
        let rich = await lastMessage(to: FakeComputer(says: Self.richClipboard)) { #expect($0.setClipboard("π")) }
        #expect(rich.map { Array($0.prefix(8)) } == [6, 0, 0, 0, 0xFF, 0xFF, 0xFF, 0xFC])
    }
}
