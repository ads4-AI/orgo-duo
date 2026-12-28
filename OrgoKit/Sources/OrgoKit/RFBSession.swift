import Foundation
import os
import zlib

/// Mouse buttons as RFB numbers them. The wheel is buttons 4 to 7.
public struct PointerButtons: OptionSet, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let left = PointerButtons(rawValue: 1 << 0)
    public static let middle = PointerButtons(rawValue: 1 << 1)
    public static let right = PointerButtons(rawValue: 1 << 2)
    public static let wheelUp = PointerButtons(rawValue: 1 << 3)
    public static let wheelDown = PointerButtons(rawValue: 1 << 4)
    public static let wheelLeft = PointerButtons(rawValue: 1 << 5)
    public static let wheelRight = PointerButtons(rawValue: 1 << 6)
}

/// A live connection to a computer's screen: pictures in, pointer and keys out, over one socket.
public final class RFBSession: Sendable {
    public enum Event: Sendable {
        case connected(name: String, size: PixelSize)
        case resized(PixelSize)
        case cursor(RemoteCursor)
        case clipboard(String)
        /// The computer can change its screen size when asked. Said once, soon after connecting, by those that can.
        case canResize
    }

    /// What this computer's server has said it understands. A server may hang up on a message it doesn't know, so the
    /// messages outside the basic protocol wait for this.
    private struct Abilities {
        var richClipboard = false
        var resize = false
    }

    public let framebuffer = Framebuffer()
    public let events: AsyncStream<Event>

    private let transport: any ByteTransport
    private let password: String
    private let username: String
    private let patience: Duration
    private let apple = OSAllocatedUnfairLock(initialState: false)
    private let heard = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
    private let outbox = Outbox()
    private let emit: AsyncStream<Event>.Continuation
    private let offeredClipboard = OSAllocatedUnfairLock<String?>(initialState: nil)
    private let abilities = OSAllocatedUnfairLock(initialState: Abilities())

    /// `patience` is how long the computer may say nothing before the stream counts as dead.
    /// `username` is the Mac account name for Apple Screen Sharing; Orgo computers leave it empty.
    public init(transport: any ByteTransport, password: String, username: String = "", patience: Duration = .seconds(12)) {
        self.transport = transport
        self.password = password
        self.username = username
        self.patience = patience
        (events, emit) = AsyncStream.makeStream()
    }

    /// Runs until the stream ends, and always throws the reason. Cancel the task to disconnect.
    public func run() async throws {
        defer { emit.finish() }
        heard.withLock { $0 = .now }
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await self.sendLoop() }
                group.addTask { try await self.checkForLife() }
                group.addTask {
                    let reader = ByteReader(self.transport, heard: self.heard)
                    try await self.handshake(reader)
                    try await self.receiveLoop(reader, zlib: ZlibDecoder(), zrle: ZRLEDecoder())
                }
                defer {
                    group.cancelAll()
                    transport.close()  // Ends a pending receive, which cancelling alone does not.
                }
                try await group.next()
            }
        } onCancel: {
            transport.close()
        }
    }

    // MARK: Input

    /// Moves the pointer, and presses or releases buttons: `buttons` is everything held down now.
    public func pointer(x: Int, y: Int, buttons: PointerButtons = []) {
        let mask = wireButtons(buttons)
        let message = [5, mask] + Self.be16(x) + Self.be16(y)
        outbox.appendMove(message, mask: mask)
    }

    /// One notch of the wheel.
    public func scroll(_ direction: PointerButtons, x: Int, y: Int, held: PointerButtons = []) {
        outbox.append([5, wireButtons(held.union(direction))] + Self.be16(x) + Self.be16(y))
        outbox.append([5, wireButtons(held)] + Self.be16(x) + Self.be16(y))
    }

    /// RFB 003.889 reads the pointer mask as macOS button numbers, so middle and right are swapped.
    private func wireButtons(_ buttons: PointerButtons) -> UInt8 {
        let raw = buttons.rawValue
        guard apple.withLock({ $0 }) else { return raw }
        let middle = raw & PointerButtons.middle.rawValue
        let right = raw & PointerButtons.right.rawValue
        return (raw & ~0b110) | (middle == 0 ? 0 : PointerButtons.right.rawValue) | (right == 0 ? 0 : PointerButtons.middle.rawValue)
    }

    public func key(_ keysym: UInt32, down: Bool) {
        outbox.append([4, down ? 1 : 0, 0, 0] + Self.be32(keysym))
    }

    /// Puts text on the computer's clipboard. Returns false when its server only takes Western European letters and the
    /// text has others, which would arrive as question marks.
    @discardableResult
    public func setClipboard(_ text: String) -> Bool {
        if abilities.withLock({ $0.richClipboard }) {
            offeredClipboard.withLock { $0 = text }
            outbox.append(Self.clipboardMessage(Clipboard.notify | Clipboard.text, []))
            return true
        }
        guard let latin1 = text.data(using: .isoLatin1), latin1.count <= Limit.clipboard else { return false }
        outbox.append([6, 0, 0, 0] + Self.be32(UInt32(latin1.count)) + latin1)
        return true
    }

    /// Asks the computer to change its screen size. It answers with `.resized`, or not at all when it refuses.
    public func requestSize(_ size: PixelSize) {
        guard abilities.withLock({ $0.resize }) else { return }
        outbox.append(
            [251, 0] + Self.be16(size.width) + Self.be16(size.height) + [1, 0] + Self.be32(0)
                + Self.be16(0) + Self.be16(0) + Self.be16(size.width) + Self.be16(size.height) + Self.be32(0))
    }

    // MARK: Connecting

    private func handshake(_ reader: ByteReader) async throws {
        let version = String(decoding: try await reader.bytes(12), as: UTF8.self)
        guard version.hasPrefix("RFB ") else { throw StreamError.malformed("Not a desktop stream") }
        let isApple = version.contains("003.889")
        apple.withLock { $0 = isApple }
        try await transport.send(Data((isApple ? "RFB 003.889\n" : "RFB 003.008\n").utf8))

        let count = Int(try await reader.u8())
        guard count > 0 else {
            let reason = (try? await Self.string(reader)) ?? ""
            throw StreamError.refused(reason.isEmpty ? "The computer refused the connection." : reason)
        }
        let types = try await reader.bytes(count)
        try await authenticate(types, apple: isApple, reader: reader)
        let result = try await reader.u32()
        if result != 0 {
            if isApple {
                throw StreamError.refused(
                    "The Mac refused this username or password. Use a Mac account that is allowed to share the screen, or turn on the VNC password in Screen Sharing settings.")
            }
            let reason = (try? await Self.string(reader)) ?? ""
            throw StreamError.refused(reason.isEmpty ? "The computer refused the password." : reason)
        }

        // Shared, and on a Mac the extended ServerInit. 0x40 would ask for session select, which this app does not do.
        try await transport.send(Data([isApple ? 0x81 : 1]))
        let size = PixelSize(width: try await reader.u16(), height: try await reader.u16())
        try await reader.skip(16)
        var nameLength = Int(try await reader.u32())
        if isApple, nameLength == 0 {
            try await reader.skip(4 + 16)  // Older extended ServerInit: flags and the message bitmap.
            nameLength = Int(try await reader.u32())
        }
        guard nameLength <= Limit.text else { throw StreamError.malformed("Oversized text") }
        var nameBytes = try await reader.bytes(nameLength)
        if isApple, nameBytes.count >= 22, nameBytes[0] == 0, nameBytes[1] == 0 {
            nameBytes = Array(nameBytes.dropFirst(22))
            while nameBytes.last == 0 { nameBytes.removeLast() }
            if let start = nameBytes.lastIndex(of: 0) { nameBytes = Array(nameBytes.suffix(from: start + 1)) }
        }
        let name = String(decoding: nameBytes, as: UTF8.self)
        if size.width == 0 || size.height == 0 {
            throw StreamError.malformed("Empty screen")
        } else if Self.fits(size) {
            try framebuffer.resize(to: size)
        } else if !isApple {
            throw StreamError.refused("This computer's screen is too large for this app (\(size.width)×\(size.height)).")
        }

        outbox.open()
        // 32-bit little-endian pixels, red << 16 | green << 8 | blue: what iOS surfaces hold.
        outbox.append([0, 0, 0, 0, 32, 24, 0, 1] + Self.be16(255) + Self.be16(255) + Self.be16(255) + [16, 8, 0, 0, 0, 0])
        var encodings: [Encoding] = [
            .tight, .zlib, .zrle, .copyRect, .raw, .extendedDesktopSize, .desktopSize, .lastRect, .cursorWithAlpha, .cursor,
            .continuousUpdates, .fence, .extendedClipboard, .jpegQuality8, .compression2,
        ]
        if isApple { encodings.append(.appleDisplayLayout) }
        outbox.append([2, 0] + Self.be16(encodings.count) + encodings.flatMap { Self.be32(UInt32(bitPattern: $0.rawValue)) })
        if Self.fits(size) { requestUpdate(incremental: false) } else { requestUpdate(incremental: false, size: size) }
        emit.yield(.connected(name: name.isEmpty ? "Mac" : name, size: Self.fits(size) ? size : PixelSize(width: 1, height: 1)))
    }

    private func authenticate(_ types: [UInt8], apple: Bool, reader: ByteReader) async throws {
        if types.contains(1), password.isEmpty, username.isEmpty {
            try await transport.send(Data([1]))
        } else if types.contains(30), !username.isEmpty {
            try await transport.send(Data([30]))
            let generator = try await reader.u16()
            let keySize = try await reader.u16()
            guard (64...1024).contains(keySize) else { throw StreamError.refused("This Mac sent a sign-in this app can't use.") }
            let prime = try await reader.bytes(keySize)
            let serverPublic = try await reader.bytes(keySize)
            try await transport.send(
                Data(try RFBAuth.appleResponse(generator: generator, keySize: keySize, prime: prime, serverPublic: serverPublic, username: username, password: password)))
        } else if types.contains(2) {
            try await transport.send(Data([2]))
            try await transport.send(Data(try RFBAuth.vncResponse(challenge: try await reader.bytes(16), password: password)))
        } else if types.contains(1) {
            try await transport.send(Data([1]))
        } else if types.contains(30) {
            throw StreamError.refused("This Mac asks for a user name and password. Enter the Mac account that Screen Sharing allows.")
        } else {
            let offered = types.map(String.init).joined(separator: ", ")
            throw StreamError.refused(
                apple
                    ? "This Mac asks for a sign-in this app doesn't know (\(offered)). Turn on Screen Sharing, and allow either a Mac account or a VNC password."
                    : "This computer asks for a sign-in this app doesn't know (\(offered)).")
        }
    }

    private static func fits(_ size: PixelSize) -> Bool {
        size.width > 0 && size.height > 0 && size.width <= 16384 && size.height <= 16384 && size.width * size.height <= 40 << 20
    }

    // MARK: Receiving

    private enum Encoding: Int32 {
        case raw = 0, copyRect = 1, zlib = 6, tight = 7, zrle = 16
        case desktopSize = -223, lastRect = -224, cursor = -239, cursorWithAlpha = -314
        case extendedDesktopSize = -308, fence = -312, continuousUpdates = -313
        case extendedClipboard = -1_063_131_698
        case jpegQuality8 = -24, compression2 = -254
        case appleDisplayLayout = 1105
    }

    private enum Clipboard {
        static let text: UInt32 = 1
        static let caps: UInt32 = 1 << 24
        static let request: UInt32 = 1 << 25
        static let notify: UInt32 = 1 << 27
        static let provide: UInt32 = 1 << 28
    }

    /// The most the computer may send of each thing. The lengths are its own claims, and are believed only up to here.
    private enum Limit {
        static let text = 64 << 10
        static let clipboard = 10 << 20
        static let cursorSide = 1024
        static let fence = 64
    }

    private func sendLoop() async throws {
        for await _ in outbox.wakeups {
            let data = outbox.drain()
            if !data.isEmpty { try await transport.send(data) }
        }
        throw CancellationError()  // The loop ends no other way.
    }

    /// A computer that is turned off, or a network that drops, can leave the socket open and silent. A still screen is silent
    /// too, so after a pause this asks for one pixel, which the computer always answers.
    private func checkForLife() async throws {
        while true {
            try await Task.sleep(for: patience / 3)
            let quiet = heard.withLock { $0 }.duration(to: .now)
            if quiet >= patience { throw StreamError.closed(code: 1006, reason: "No answer") }
            if quiet >= patience / 3 { outbox.append([3, 0] + Self.be16(0) + Self.be16(0) + Self.be16(1) + Self.be16(1)) }
        }
    }

    private func requestUpdate(incremental: Bool, size: PixelSize? = nil) {
        let size = size ?? framebuffer.size
        guard size.width > 0, size.height > 0 else { return }
        outbox.append([3, incremental ? 1 : 0] + Self.be16(0) + Self.be16(0) + Self.be16(size.width) + Self.be16(size.height))
    }

    private func receiveLoop(_ reader: ByteReader, zlib: ZlibDecoder, zrle: ZRLEDecoder) async throws {
        let tight = TightDecoder()
        var pushing = false  // The server sends updates by itself; no need to ask for each one.

        while true {
            switch try await reader.u8() {
            case 0:
                let resized = try await readUpdate(reader, tight: tight, zlib: zlib, zrle: zrle)
                if pushing {
                    if resized { enableContinuousUpdates() }
                } else {
                    requestUpdate(incremental: !resized)
                }
            case 1:
                try await reader.skip(3)
                try await reader.skip(try await reader.u16() * 6)
            case 2:
                break  // Bell.
            case 3:
                try await readClipboard(reader)
            case 150:
                if !pushing {
                    pushing = true
                    enableContinuousUpdates()
                }
            case 248:
                try await reader.skip(3)
                let flags = try await reader.u32()
                let length = Int(try await reader.u8())
                guard length <= Limit.fence else { throw StreamError.malformed("Bad fence") }
                let payload = try await reader.bytes(length)
                if flags & 1 << 31 != 0 {
                    outbox.append([248, 0, 0, 0] + Self.be32(flags & 0b111) + [UInt8(payload.count)] + payload)
                }
            case 20:
                // Apple MiscStatus: pad, length, then a command. Heartbeats must not end the session.
                try await reader.skip(7)
            case let type:
                throw StreamError.malformed("Unknown message \(type)")
            }
        }
    }

    private func enableContinuousUpdates() {
        let size = framebuffer.size
        outbox.append([150, 1] + Self.be16(0) + Self.be16(0) + Self.be16(size.width) + Self.be16(size.height))
    }

    /// Reads one screen update. Returns true when the screen changed size.
    private func readUpdate(_ reader: ByteReader, tight: TightDecoder, zlib: ZlibDecoder, zrle: ZRLEDecoder) async throws -> Bool {
        try await reader.skip(1)
        let count = try await reader.u16()
        var changed: [PixelRect] = []
        var resized = false

        for _ in 0..<count {
            let r = PixelRect(x: try await reader.u16(), y: try await reader.u16(), width: try await reader.u16(), height: try await reader.u16())
            let number = Int32(try await reader.i32())
            guard let encoding = Encoding(rawValue: number) else { throw StreamError.malformed("Unknown encoding \(number)") }

            switch encoding {
            case .raw:
                try framebuffer.validate(r)
                let data = try await reader.bytes(r.width * r.height * 4)
                framebuffer.write(r) { row, y in
                    for x in 0..<r.width {
                        let i = (y * r.width + x) * 4
                        row[x] = Framebuffer.opaque | UInt32(data[i + 2]) << 16 | UInt32(data[i + 1]) << 8 | UInt32(data[i])
                    }
                }
                changed.append(r)
            case .copyRect:
                let (x, y) = (try await reader.u16(), try await reader.u16())
                try framebuffer.validate(r)
                try framebuffer.validate(PixelRect(x: x, y: y, width: r.width, height: r.height))
                framebuffer.copy(r, fromX: x, fromY: y)
                changed.append(r)
            case .tight:
                try framebuffer.validate(r)
                try await tight.decode(r, from: reader, into: framebuffer)
                changed.append(r)
            case .zlib:
                try framebuffer.validate(r)
                try await zlib.decode(r, from: reader, into: framebuffer)
                changed.append(r)
            case .zrle:
                try framebuffer.validate(r)
                try await zrle.decode(r, from: reader, into: framebuffer)
                changed.append(r)
            case .appleDisplayLayout:
                try await readAppleLayout(r, reader)
            case .desktopSize, .extendedDesktopSize:
                var accepted = true
                if encoding == .extendedDesktopSize {
                    let screens = Int(try await reader.u8())
                    try await reader.skip(3 + screens * 16)
                    accepted = r.y == 0  // The y field holds the status of a requested change.
                    let isNews = abilities.withLock { known in
                        defer { known.resize = true }
                        return !known.resize
                    }
                    if isNews { emit.yield(.canResize) }
                }
                let size = PixelSize(width: r.width, height: r.height)
                if accepted, size != framebuffer.size {
                    if size.width == 0 || size.height == 0 { throw StreamError.malformed("Empty screen") }
                    if Self.fits(size) {
                        try framebuffer.resize(to: size)
                        changed.removeAll()
                        resized = true
                        emit.yield(.resized(size))
                    } else if !apple.withLock({ $0 }) {
                        throw StreamError.refused("This computer's screen is too large for this app (\(size.width)×\(size.height)).")
                    }
                }
            case .cursor:
                try Self.checkCursor(r)
                emit.yield(.cursor(try await readCursor(r, reader)))
            case .cursorWithAlpha:
                try Self.checkCursor(r)
                guard try await reader.i32() == 0 else { throw StreamError.malformed("Unknown cursor encoding") }
                let rgba = try await reader.bytes(r.width * r.height * 4)
                emit.yield(.cursor(RemoteCursor(size: PixelSize(width: r.width, height: r.height), hotspotX: r.x, hotspotY: r.y, rgba: rgba)))
            case .lastRect:
                framebuffer.commit(changed)
                return resized
            case .fence, .continuousUpdates, .extendedClipboard, .jpegQuality8, .compression2:
                throw StreamError.malformed("Encoding \(number) never carries a rectangle")
            }
        }
        framebuffer.commit(changed)
        return resized
    }

    /// Apple's display layout. If the combined desktop is too large, this asks for the main display alone.
    private func readAppleLayout(_ r: PixelRect, _ reader: ByteReader) async throws {
        let length = try await reader.u16()
        guard length >= 20, length <= 20 + 25 * 56 else { throw StreamError.malformed("Bad display layout") }
        let body = try await reader.bytes(length)
        let version = Int(body[0]) << 8 | Int(body[1])
        guard version >= 1 else { throw StreamError.malformed("Bad display layout") }
        let fbWidth = Int(body[6]) << 8 | Int(body[7])
        let fbHeight = Int(body[8]) << 8 | Int(body[9])
        let count = Int(body[18]) << 8 | Int(body[19])
        guard count >= 1, count <= 25, body.count >= 20 + count * 56 else { throw StreamError.malformed("Bad display layout") }

        var mainID: UInt32?
        var firstID: UInt32?
        for i in 0..<count {
            let at = 20 + i * 56
            let id = UInt32(body[at + 16]) << 24 | UInt32(body[at + 17]) << 16 | UInt32(body[at + 18]) << 8 | UInt32(body[at + 19])
            if firstID == nil { firstID = id }
            let flags = UInt32(body[at + 36]) << 24 | UInt32(body[at + 37]) << 16 | UInt32(body[at + 38]) << 8 | UInt32(body[at + 39])
            if flags & 1 != 0 { mainID = id }
        }

        let size = PixelSize(width: fbWidth, height: fbHeight)
        if Self.fits(size), size != framebuffer.size {
            try framebuffer.resize(to: size)
            emit.yield(.resized(size))
        } else if !Self.fits(size), let id = mainID ?? firstID {
            outbox.append([0x0d, id == 0 ? 1 : 0, 0, 0] + Self.be32(id))
        } else if !Self.fits(framebuffer.size), !Self.fits(size) {
            throw StreamError.refused("This Mac's displays are too large to show together. Disconnect an extra display, then try again.")
        }
        requestUpdate(incremental: false)
    }

    private static func checkCursor(_ r: PixelRect) throws {
        guard r.width <= Limit.cursorSide, r.height <= Limit.cursorSide else { throw StreamError.malformed("Oversized cursor") }
    }

    private func readCursor(_ r: PixelRect, _ reader: ByteReader) async throws -> RemoteCursor {
        var pixels = try await reader.bytes(r.width * r.height * 4)
        let stride = (r.width + 7) / 8
        let mask = try await reader.bytes(stride * r.height)
        for y in 0..<r.height {
            for x in 0..<r.width {
                let i = (y * r.width + x) * 4
                let visible = mask[y * stride + x / 8] >> (7 - x % 8) & 1 == 1
                pixels.swapAt(i, i + 2)
                if visible { pixels[i + 3] = 255 } else { pixels.replaceSubrange(i..<i + 4, with: [0, 0, 0, 0]) }
            }
        }
        return RemoteCursor(size: PixelSize(width: r.width, height: r.height), hotspotX: r.x, hotspotY: r.y, rgba: pixels)
    }

    // MARK: Clipboard

    private func readClipboard(_ reader: ByteReader) async throws {
        try await reader.skip(3)
        let length = try await reader.i32()
        // Compressed text that does not shrink ends up slightly longer than it was.
        guard abs(length) <= Limit.clipboard + 64 << 10 else { throw StreamError.malformed("Oversized clipboard") }
        guard length < 0 else {
            let latin1 = try await reader.bytes(length)
            emit.yield(.clipboard(String(String.UnicodeScalarView(latin1.map { Unicode.Scalar($0) }))))
            return
        }
        guard length <= -4 else { throw StreamError.malformed("Bad clipboard message") }
        let flags = try await reader.u32()
        let body = try await reader.bytes(-length - 4)

        if flags & Clipboard.caps != 0 {
            abilities.withLock { $0.richClipboard = true }
            let all = Clipboard.caps | Clipboard.request | Clipboard.notify | Clipboard.provide | Clipboard.text
            outbox.append(Self.clipboardMessage(all, Self.be32(UInt32(Limit.clipboard))))
        } else if flags & Clipboard.notify != 0, flags & Clipboard.text != 0 {
            outbox.append(Self.clipboardMessage(Clipboard.request | Clipboard.text, []))
        } else if flags & Clipboard.request != 0 {
            guard let text = offeredClipboard.withLock({ $0 }) else { return }
            let bytes = Array(text.replacingOccurrences(of: "\n", with: "\r\n").utf8) + [0]
            outbox.append(Self.clipboardMessage(Clipboard.provide | Clipboard.text, try Self.deflate(Self.be32(UInt32(bytes.count)) + bytes)))
        } else if flags & Clipboard.provide != 0, flags & Clipboard.text != 0 {
            let inflater = Inflater()
            let size = try inflater.inflate(body, to: 4).reduce(0) { $0 << 8 | Int($1) }
            guard size <= Limit.clipboard else { return }
            let whole = Inflater()
            let text = try whole.inflate(body, to: 4 + size).dropFirst(4).prefix { $0 != 0 }
            emit.yield(.clipboard(String(decoding: text, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n")))
        }
    }

    private static func clipboardMessage(_ flags: UInt32, _ body: [UInt8]) -> [UInt8] {
        [6, 0, 0, 0] + be32(UInt32(bitPattern: -Int32(4 + body.count))) + be32(flags) + body
    }

    private static func deflate(_ input: [UInt8]) throws -> [UInt8] {
        var length = compressBound(UInt(input.count))
        var output = [UInt8](repeating: 0, count: Int(length))
        guard compress(&output, &length, input, UInt(input.count)) == Z_OK else { throw StreamError.malformed("Could not compress the clipboard") }
        return Array(output.prefix(Int(length)))
    }

    // MARK: Bytes

    private static func string(_ reader: ByteReader) async throws -> String {
        let length = Int(try await reader.u32())
        guard length <= Limit.text else { throw StreamError.malformed("Oversized text") }
        return String(decoding: try await reader.bytes(length), as: UTF8.self)
    }

    private static func be16(_ value: Int) -> [UInt8] {
        let v = UInt16(clamping: value)
        return [UInt8(v >> 8), UInt8(truncatingIfNeeded: v)]
    }

    private static func be32(_ v: UInt32) -> [UInt8] {
        [UInt8(v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]
    }
}
