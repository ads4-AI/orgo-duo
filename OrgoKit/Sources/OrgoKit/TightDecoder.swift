import Foundation
import zlib

/// One zlib stream that lives across rectangles, as the Tight encoding needs.
final class Inflater {
    private var stream = z_stream()

    init() { inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) }
    deinit { inflateEnd(&stream) }

    func reset() { inflateReset(&stream) }

    func inflate(_ input: [UInt8], to count: Int) throws -> [UInt8] {
        let output = try inflate(input, max: count)
        guard output.count == count else { throw StreamError.malformed("Bad compressed rectangle") }
        return output
    }

    /// Inflates `input` and returns whatever came out, up to `max` bytes.
    func inflate(_ input: [UInt8], max: Int) throws -> [UInt8] {
        var input = input
        var output = [UInt8](repeating: 0, count: max)
        let produced = input.withUnsafeMutableBufferPointer { source in
            output.withUnsafeMutableBufferPointer { target in
                stream.next_in = source.baseAddress
                stream.avail_in = UInt32(source.count)
                stream.next_out = target.baseAddress
                stream.avail_out = UInt32(max)
                let status = zlib.inflate(&stream, Z_SYNC_FLUSH)
                guard status == Z_OK || status == Z_STREAM_END || status == Z_BUF_ERROR else { return -1 }
                return max - Int(stream.avail_out)
            }
        }
        guard produced >= 0 else { throw StreamError.malformed("Bad compressed rectangle") }
        return Array(output.prefix(produced))
    }
}

/// The Tight encoding: solid fills, JPEG, and zlib data with an optional palette or gradient filter.
final class TightDecoder {
    private let streams = (0..<4).map { _ in Inflater() }

    func decode(_ r: PixelRect, from reader: ByteReader, into screen: Framebuffer) async throws {
        let control = try await reader.u8()
        for index in 0..<4 where control & (1 << index) != 0 { streams[index].reset() }

        switch control >> 4 {
        case 8:
            screen.fill(r, with: Self.pixel(try await reader.bytes(3), at: 0))
        case 9:
            let length = try await Self.compactLength(reader)
            try screen.drawJPEG(try await reader.bytes(length), in: r)
        case let mode where mode < 8:
            let filter = mode & 4 == 0 ? 0 : try await reader.u8()
            try await decodeBasic(r, stream: streams[Int(mode & 3)], filter: filter, from: reader, into: screen)
        default:
            throw StreamError.malformed("Unknown Tight mode \(control >> 4)")
        }
    }

    private func decodeBasic(_ r: PixelRect, stream: Inflater, filter: UInt8, from reader: ByteReader, into screen: Framebuffer) async throws {
        switch filter {
        case 0:
            let data = try await payload(r.width * 3 * r.height, stream: stream, from: reader)
            screen.write(r) { row, y in
                for x in 0..<r.width { row[x] = Self.pixel(data, at: (y * r.width + x) * 3) }
            }
        case 1:
            let count = Int(try await reader.u8()) + 1
            let colors = try await reader.bytes(count * 3)
            // Padded to 256 entries, so an index past the palette reads black instead of crashing.
            let palette = (0..<256).map { $0 < count ? Self.pixel(colors, at: $0 * 3) : Framebuffer.opaque }
            let stride = count == 2 ? (r.width + 7) / 8 : r.width
            let data = try await payload(stride * r.height, stream: stream, from: reader)
            screen.write(r) { row, y in
                for x in 0..<r.width {
                    let index = count == 2 ? data[y * stride + x / 8] >> (7 - x % 8) & 1 : data[y * stride + x]
                    row[x] = palette[Int(index)]
                }
            }
        case 2:
            var data = try await payload(r.width * 3 * r.height, stream: stream, from: reader)
            let stride = r.width * 3
            for y in 0..<r.height {
                for i in 0..<stride {
                    let at = y * stride + i
                    let left = i >= 3 ? Int(data[at - 3]) : 0
                    let up = y > 0 ? Int(data[at - stride]) : 0
                    let corner = y > 0 && i >= 3 ? Int(data[at - stride - 3]) : 0
                    data[at] = data[at] &+ UInt8(clamping: left + up - corner)
                }
            }
            screen.write(r) { row, y in
                for x in 0..<r.width { row[x] = Self.pixel(data, at: y * stride + x * 3) }
            }
        default:
            throw StreamError.malformed("Unknown Tight filter \(filter)")
        }
    }

    private func payload(_ size: Int, stream: Inflater, from reader: ByteReader) async throws -> [UInt8] {
        guard size >= 12 else { return try await reader.bytes(size) }
        let length = try await Self.compactLength(reader)
        return try stream.inflate(try await reader.bytes(length), to: size)
    }

    private static func pixel(_ rgb: [UInt8], at i: Int) -> UInt32 {
        Framebuffer.opaque | UInt32(rgb[i]) << 16 | UInt32(rgb[i + 1]) << 8 | UInt32(rgb[i + 2])
    }

    static func compactLength(_ reader: ByteReader) async throws -> Int {
        var length = 0
        for shift in [0, 7, 14] {
            let byte = Int(try await reader.u8())
            length |= (shift == 14 ? byte : byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
        }
        return length
    }
}
