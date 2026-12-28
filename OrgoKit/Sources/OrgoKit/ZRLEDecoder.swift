import Foundation

/// zlib, as RFB encoding 6: each rectangle is a length and compressed raw pixels, one stream for the connection.
final class ZlibDecoder {
    private let stream = Inflater()

    func decode(_ r: PixelRect, from reader: ByteReader, into screen: Framebuffer) async throws {
        let length = Int(try await reader.u32())
        let pixels = r.width * r.height * 4
        guard length <= pixels + 1024, pixels <= (40 << 20) * 4 else { throw StreamError.malformed("Oversized zlib rectangle") }
        let data = try stream.inflate(try await reader.bytes(length), to: pixels)
        screen.write(r) { row, y in
            for x in 0..<r.width {
                let i = (y * r.width + x) * 4
                row[x] = Framebuffer.opaque | UInt32(data[i + 2]) << 16 | UInt32(data[i + 1]) << 8 | UInt32(data[i])
            }
        }
    }
}

/// ZRLE, as RFB encoding 16. One zlib stream for the connection; tiles of 64×64.
final class ZRLEDecoder {
    private let stream = Inflater()
    /// 32-bit pixels with 8-bit channels in the low three bytes: compressed pixels are three bytes.
    private let cpixel = 3

    func decode(_ r: PixelRect, from reader: ByteReader, into screen: Framebuffer) async throws {
        let length = Int(try await reader.u32())
        let ceiling = r.width * r.height * 8 + 4096
        guard length <= ceiling, r.width * r.height <= 40 << 20 else { throw StreamError.malformed("Oversized ZRLE rectangle") }
        var data = try stream.inflate(try await reader.bytes(length), max: ceiling)
        var offset = 0

        func take(_ count: Int) throws -> ArraySlice<UInt8> {
            guard offset + count <= data.count else { throw StreamError.malformed("Short ZRLE tile") }
            defer { offset += count }
            return data[offset..<offset + count]
        }

        func pixel(_ bytes: ArraySlice<UInt8>) -> UInt32 {
            let i = bytes.startIndex
            return Framebuffer.opaque | UInt32(bytes[i + 2]) << 16 | UInt32(bytes[i + 1]) << 8 | UInt32(bytes[i])
        }

        var tileY = 0
        while tileY < r.height {
            let tileH = min(64, r.height - tileY)
            var tileX = 0
            while tileX < r.width {
                let tileW = min(64, r.width - tileX)
                let sub = try take(1).first!
                let tile = PixelRect(x: r.x + tileX, y: r.y + tileY, width: tileW, height: tileH)
                switch sub {
                case 0:
                    let raw = try take(tileW * tileH * cpixel)
                    screen.write(tile) { row, y in
                        for x in 0..<tileW { row[x] = pixel(raw[(raw.startIndex + (y * tileW + x) * cpixel)...]) }
                    }
                case 1:
                    screen.fill(tile, with: pixel(try take(cpixel)))
                case 2...16:
                    let palette = try (0..<Int(sub)).map { _ in pixel(try take(cpixel)) }
                    let bits = sub == 2 ? 1 : sub <= 4 ? 2 : 4
                    let rowBytes = (tileW * bits + 7) / 8
                    let packed = try take(rowBytes * tileH)
                    screen.write(tile) { row, y in
                        for x in 0..<tileW {
                            let bit = x * bits
                            let byte = packed[packed.startIndex + y * rowBytes + bit / 8]
                            let shift = 8 - bits - bit % 8
                            let index = Int(byte >> shift) & ((1 << bits) - 1)
                            row[x] = index < palette.count ? palette[index] : Framebuffer.opaque
                        }
                    }
                case 128:
                    var painted = 0
                    let total = tileW * tileH
                    var pixels = [UInt32](repeating: Framebuffer.opaque, count: total)
                    while painted < total {
                        let color = pixel(try take(cpixel))
                        let run = try runLength(take)
                        guard painted + run <= total else { throw StreamError.malformed("ZRLE run past the tile") }
                        for i in painted..<painted + run { pixels[i] = color }
                        painted += run
                    }
                    screen.write(tile) { row, y in
                        for x in 0..<tileW { row[x] = pixels[y * tileW + x] }
                    }
                case 130...255:
                    let size = Int(sub - 128)
                    let palette = try (0..<size).map { _ in pixel(try take(cpixel)) }
                    var painted = 0
                    let total = tileW * tileH
                    var pixels = [UInt32](repeating: Framebuffer.opaque, count: total)
                    while painted < total {
                        let indexByte = try take(1).first!
                        let index = Int(indexByte & 127)
                        let run = indexByte & 128 == 0 ? 1 : try runLength(take)
                        guard index < palette.count, painted + run <= total else { throw StreamError.malformed("Bad ZRLE palette run") }
                        for i in painted..<painted + run { pixels[i] = palette[index] }
                        painted += run
                    }
                    screen.write(tile) { row, y in
                        for x in 0..<tileW { row[x] = pixels[y * tileW + x] }
                    }
                default:
                    throw StreamError.malformed("Unknown ZRLE tile \(sub)")
                }
                tileX += 64
            }
            tileY += 64
        }
        data = []
    }

    private func runLength(_ take: (Int) throws -> ArraySlice<UInt8>) throws -> Int {
        var length = 1
        while true {
            let byte = Int(try take(1).first!)
            length += byte
            if byte != 255 { return length }
            guard length <= 64 * 64 + 1 else { throw StreamError.malformed("ZRLE run too long") }
        }
    }
}
