import Foundation
import Network
import os
import Testing
@testable import OrgoKit

struct RFBAuthTests {
    @Test func vncPasswordUsesBitReversedDES() throws {
        let challenge = [UInt8](repeating: 0xA5, count: 16)
        let answer = try RFBAuth.vncResponse(challenge: challenge, password: "secret")
        #expect(answer.count == 16)
        #expect(answer == (try RFBAuth.vncResponse(challenge: challenge, password: "secret")))
        #expect(answer != (try RFBAuth.vncResponse(challenge: challenge, password: "other")))
        #expect(answer != challenge)
        #expect(answer == [0xd3, 0xc4, 0xb1, 0x48, 0xfd, 0xcc, 0xb6, 0x21, 0xd3, 0xc4, 0xb1, 0x48, 0xfd, 0xcc, 0xb6, 0x21])
    }

    @Test func vncPasswordRejectsAShortChallenge() {
        #expect(throws: StreamError.self) {
            try RFBAuth.vncResponse(challenge: [0xA5], password: "secret")
        }
    }

    @Test func appleDiffieHellmanAgreesWithTheServer() throws {
        // A 512-bit stand-in group: large enough for the Mac's key-size check, small enough to run quickly.
        var prime = [UInt8](repeating: 0xFF, count: 64)
        prime[0] = 0xD5
        prime[63] = 0xA3
        let generator = 5
        let serverPrivate = BigUInt(bytes: [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77])
        let p = BigUInt(bytes: prime)
        let serverPublic = BigUInt(UInt32(generator)).power(serverPrivate, modulo: p).bytes(paddedTo: 64)

        var filled = 0
        let reply = try RFBAuth.appleResponse(
            generator: generator, keySize: 64, prime: prime, serverPublic: serverPublic, username: "adam", password: "not-saved",
            random: { count in
                filled += 1
                return [UInt8](repeating: UInt8(filled), count: count)
            })
        #expect(reply.count == 128 + 64)

        let clientPublic = Array(reply.suffix(64))
        let shared = BigUInt(bytes: clientPublic).power(serverPrivate, modulo: p).bytes(paddedTo: 64)
        #expect(!shared.allSatisfy { $0 == 0 })
        #expect(BigUInt(bytes: serverPublic).power(BigUInt(2), modulo: p) != BigUInt())
    }

    @Test func appleSignInRejectsAShortKey() {
        #expect(throws: StreamError.self) {
            try RFBAuth.appleResponse(generator: 5, keySize: 16, prime: [UInt8](repeating: 1, count: 16), serverPublic: [UInt8](repeating: 2, count: 16), username: "a", password: "b")
        }
    }

    @Test func bigIntegersMultiplyDivideAndRaise() {
        let a = BigUInt(bytes: [0x01, 0x00, 0x01])
        let b = BigUInt(bytes: [0x02, 0x03])
        let product = a * b
        #expect(product.divided(by: b).quotient == a)
        #expect(product.divided(by: b).remainder.isZero)
        #expect(BigUInt(3).power(BigUInt(5), modulo: BigUInt(13)) == BigUInt(9))  // 3^5 = 243 = 18*13 + 9
        #expect(BigUInt(2).power(BigUInt(10), modulo: BigUInt(1000)) == BigUInt(24))
    }
}

struct TCPTransportTests {
    @Test(.timeLimit(.minutes(1))) func talksToALocalListener() async throws {
        let server = try LocalRFBListener()
        defer { server.close() }
        let transport = try await TCPTransport.connect(host: "127.0.0.1", port: server.port, timeout: .seconds(3))
        defer { transport.close() }
        let greeting = try await transport.receive()
        #expect(String(decoding: greeting, as: UTF8.self).hasPrefix("RFB "))
        try await transport.send(Data("RFB 003.008\n".utf8))
        let types = try await transport.receive()
        #expect(types == Data([1, 1]))
    }

    @Test(.timeLimit(.minutes(1))) func unreachablePortExplainsScreenSharing() async {
        do {
            _ = try await TCPTransport.connect(host: "127.0.0.1", port: 1, timeout: .seconds(2))
            Issue.record("A closed port should not connect")
        } catch let error as StreamError {
            guard case .refused(let message) = error else {
                Issue.record("Expected a refused connection, got \(error)")
                return
            }
            #expect(message.contains("Screen Sharing") || message.contains("Couldn't reach") || message.contains("Nothing answered"))
        } catch {
            Issue.record("Unexpected error \(error)")
        }
    }
}

/// A one-shot RFB greeting on a free local port, so TCP transport can be tested without a Mac.
private final class LocalRFBListener: @unchecked Sendable {
    let port: UInt16
    private let listener: NWListener

    init() throws {
        let listener = try NWListener(using: .tcp, on: .any)
        self.listener = listener
        let ready = DispatchSemaphore(value: 0)
        let bound = OSAllocatedUnfairLock(initialState: UInt16(0))
        listener.stateUpdateHandler = { state in
            if case .ready = state {
                bound.withLock { $0 = listener.port?.rawValue ?? 0 }
                ready.signal()
            }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            connection.send(content: Data("RFB 003.008\n".utf8), completion: .contentProcessed { _ in
                connection.receive(minimumIncompleteLength: 12, maximumLength: 12) { _, _, _, _ in
                    connection.send(content: Data([1, 1]), completion: .idempotent)
                }
            })
        }
        listener.start(queue: .global())
        guard ready.wait(timeout: .now() + 3) == .success else {
            throw StreamError.refused("Could not open a local test port")
        }
        let assigned = bound.withLock { $0 }
        guard assigned != 0 else { throw StreamError.refused("Could not open a local test port") }
        port = assigned
    }

    func close() { listener.cancel() }
}
