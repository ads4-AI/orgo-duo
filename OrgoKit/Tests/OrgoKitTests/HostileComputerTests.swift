import CoreGraphics
import Foundation
import ImageIO
import os
import Testing
import UniformTypeIdentifiers
@testable import OrgoKit

/// Says exactly what it is given, then hangs up. Anything can run on a cloud computer, so what it sends is not trusted.
private final class ScriptedComputer: ByteTransport {
    private let script: OSAllocatedUnfairLock<Data?>
    init(_ bytes: [UInt8]) { script = .init(initialState: Data(bytes)) }

    func receive() async throws -> Data {
        guard let data = script.withLock({ script in
            defer { script = nil }
            return script
        }) else { throw StreamError.closed(code: 1000, reason: "end of script") }
        return data
    }

    func send(_ data: Data) async throws {}
    func close() {}
}

private func be16(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }
private func be32(_ v: Int) -> [UInt8] { be16(v >> 16) + be16(v) }

private func greeting(width: Int = 32, height: Int = 32, nameLength: Int = 1) -> [UInt8] {
    Array("RFB 003.008\n".utf8) + [1, 1] + [0, 0, 0, 0] + be16(width) + be16(height) + Array(repeating: 0, count: 16) + be32(nameLength) + Array("x".utf8)
}

private func rectangle(_ encoding: Int, x: Int = 0, y: Int = 0, width: Int = 8, height: Int = 8, _ body: [UInt8] = []) -> [UInt8] {
    [0, 0] + be16(1) + be16(x) + be16(y) + be16(width) + be16(height) + be32(encoding) + body
}

private func ending(_ bytes: [UInt8]) async -> StreamError? {
    do { try await RFBSession(transport: ScriptedComputer(bytes), password: "").run() } catch { return error as? StreamError }
    return nil
}

private func isMalformed(_ error: StreamError?) -> Bool { if case .malformed = error { true } else { false } }
private func isRefused(_ error: StreamError?) -> Bool { if case .refused = error { true } else { false } }

private func picture(_ type: UTType, side: Int) -> [UInt8] {
    let context = CGContext(
        data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    let data = NSMutableData()
    let out = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(out, context.makeImage()!, nil)
    CGImageDestinationFinalize(out)
    return Array(data as Data)
}

private func tightJPEG(_ data: [UInt8]) -> [UInt8] {
    let n = data.count
    return [0x90, UInt8(n & 0x7F) | 0x80, UInt8(n >> 7 & 0x7F) | 0x80, UInt8(n >> 14)] + data
}

struct HostileComputerTests {
    /// Every length below is far beyond what follows it. Believing it would show as "end of script" instead.
    @Test func claimedSizesAreNotBelieved() async {
        #expect(isMalformed(await ending(greeting(nameLength: 0xFFFF_FFFF))))
        #expect(isRefused(await ending(greeting(width: 65535, height: 65535))))
        #expect(isMalformed(await ending(greeting(width: 0, height: 0))))
        #expect(isRefused(await ending(greeting() + rectangle(-223, width: 65535, height: 65535))))
        #expect(isMalformed(await ending(greeting() + rectangle(-223, width: 0, height: 0))))
        #expect(isMalformed(await ending(greeting() + rectangle(-239, width: 65535, height: 65535))))
        #expect(isMalformed(await ending(greeting() + rectangle(-314, width: 65535, height: 65535))))
        #expect(isMalformed(await ending(greeting() + [3, 0, 0, 0] + be32(0x7FFF_FFFF))))
        #expect(isMalformed(await ending(greeting() + [3, 0, 0, 0] + be32(0x8000_0000))))
        #expect(isMalformed(await ending(greeting() + [248, 0, 0, 0] + be32(0) + [255])))
    }

    @Test func aMacSizedScreenIsNotRejectedAsOversized() async {
        let zlib = await ending(greeting(width: 5120, height: 2880) + rectangle(6, width: 5120, height: 2880, be32(0)))
        if case .malformed(let detail) = zlib { #expect(!detail.contains("Oversized")) } else { #expect(zlib != nil) }
        let zrle = await ending(greeting(width: 3840, height: 2160) + rectangle(16, width: 3840, height: 2160, be32(0)))
        if case .malformed(let detail) = zrle { #expect(!detail.contains("Oversized")) } else { #expect(zrle != nil) }
    }

    @Test func appleExtendedServerInitKeepsTheStreamAligned() async {
        var name = [UInt8](repeating: 0, count: 22) + Array("Mac mini".utf8)
        let hello = Array("RFB 003.889\n".utf8) + [1, 1] + [0, 0, 0, 0] + be16(32) + be16(32) + Array(repeating: 0, count: 16) + be32(name.count) + name
        #expect(await ending(hello + [2]) == .closed(code: 1000, reason: "end of script"))
        #expect(await ending(hello + [20, 0, 0, 4, 0, 1, 0, 4]) == .closed(code: 1000, reason: "end of script"))
    }

    @Test func nothingIsDrawnOutsideTheScreen() async {
        for encoding in [0, 1, 7] {
            #expect(isMalformed(await ending(greeting() + rectangle(encoding, x: 30, y: 30, [0, 0, 0, 0]))))
        }
        #expect(isMalformed(await ending(greeting() + rectangle(1, be16(30) + be16(30)))))
    }

    @Test func onlyJPEGPicturesAreOpened() async {
        let done = StreamError.closed(code: 1000, reason: "end of script")
        #expect(await ending(greeting() + rectangle(7, tightJPEG(picture(.jpeg, side: 8)))) == done)
        #expect(isMalformed(await ending(greeting() + rectangle(7, tightJPEG(picture(.jpeg, side: 16))))))
        for type in [UTType.png, .tiff, .gif, .bmp] {
            #expect(isMalformed(await ending(greeting() + rectangle(7, tightJPEG(picture(type, side: 8))))))
        }
    }

    /// Well-formed openings followed by noise. A crash is the failure here.
    @Test(.timeLimit(.minutes(1)), arguments: 0..<8) func noiseNeverCrashes(seed: UInt64) async {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 1
        func next(_ limit: Int) -> Int {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Int(state % UInt64(limit))
        }
        let encodings = [0, 1, 7, -223, -224, -239, -314, -308]
        let jpeg = tightJPEG(picture(.jpeg, side: 8))
        for _ in 0..<1500 {
            var bytes = greeting()
            for _ in 0...next(4) {
                switch next(5) {
                case 0: bytes += [3, 0, 0, 0] + be32(next(2) == 0 ? next(64) : -next(64)) + be32(1 << (24 + next(5)) | 1)
                case 1: bytes += [248, 0, 0, 0] + be32(next(1 << 32)) + [UInt8(next(66))]
                default:
                    bytes += rectangle(encodings[next(encodings.count)], x: next(34), y: next(3) == 0 ? next(34) : 0, width: next(34), height: next(34))
                    if next(3) == 0 { bytes += [[0x80, 0x00, 0x10, 0x40, 0x50, 0x74][next(6)], UInt8(next(4))] }
                    if next(8) == 0 { bytes += jpeg }
                }
                for _ in 0..<next(next(4) == 0 ? 4000 : 40) { bytes.append(UInt8(next(256))) }
            }
            #expect(await ending(bytes) != nil)
        }
    }
}

struct SecretTests {
    @Test func requestsLeaveNothingOnDisk() {
        let configuration = URLSessionConfiguration.secret
        #expect(configuration.urlCache == nil)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.urlCredentialStorage == nil)
    }

    @Test func redirectsAreNotFollowed() async {
        let task = URLSession.shared.dataTask(with: URL(string: "https://www.orgo.ai/api/workspaces")!)
        let answer = HTTPURLResponse(url: URL(string: "https://www.orgo.ai")!, statusCode: 307, httpVersion: nil, headerFields: nil)!
        let next: URLRequest? = await withCheckedContinuation { done in
            StayPut().urlSession(.shared, task: task, willPerformHTTPRedirection: answer, newRequest: URLRequest(url: URL(string: "https://example.com")!)) {
                done.resume(returning: $0)
            }
        }
        #expect(next == nil)
    }

    @Test func anIDCannotChangeTheAddress() {
        #expect(OrgoClient.url("computers/0b1c-2D_3/start")?.absoluteString == "https://www.orgo.ai/api/computers/0b1c-2D_3/start")
        for id in ["../keys", "a/../../b", "a b", "a?x=1", "a#b", "", "é", "%2e%2e"] {
            #expect(OrgoClient.url("computers/\(id)") == nil, "\(id)")
        }
    }
}
