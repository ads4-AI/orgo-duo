import CoreGraphics
import Foundation
import ImageIO

public struct PixelSize: Equatable, Sendable {
    public var width: Int
    public var height: Int
    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }
}

struct PixelRect: Equatable, Sendable {
    var x: Int
    var y: Int
    var width: Int
    var height: Int
}

/// The remote screen, as 32-bit B,G,R,A pixels. The stream decodes into `back`; a finished update is copied to `front`,
/// which is all the display ever reads, so it never shows half an update.
public final class Framebuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var back: [UInt32] = []
    private var front: [UInt32] = []
    private var current = PixelSize(width: 0, height: 0)
    private var generation: UInt64 = 0

    static let opaque: UInt32 = 0xFF00_0000
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bitmapInfo = CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue

    public init() {}

    public var size: PixelSize { lock.withLock { current } }

    /// Five copies of the screen are held at once, so a size this phone can't hold is turned away rather than tried.
    func resize(to size: PixelSize) throws {
        guard size.width > 0, size.height > 0 else { throw StreamError.malformed("Empty screen") }
        guard size.width <= 16384, size.height <= 16384, size.width * size.height <= 40 << 20 else {
            throw StreamError.refused("This computer's screen is too large for this app (\(size.width)×\(size.height)).")
        }
        lock.withLock {
            back = Array(repeating: Self.opaque, count: size.width * size.height)
            front = back
            current = size
            generation += 1
        }
    }

    // MARK: Writing (the stream's task only)

    func validate(_ r: PixelRect) throws {
        guard r.x >= 0, r.y >= 0, r.x + r.width <= current.width, r.y + r.height <= current.height else {
            throw StreamError.malformed("Rectangle outside the screen")
        }
    }

    func fill(_ r: PixelRect, with pixel: UInt32) {
        for y in r.y..<r.y + r.height {
            let start = y * current.width + r.x
            back.replaceSubrange(start..<start + r.width, with: repeatElement(pixel, count: r.width))
        }
    }

    /// Writes `r` row by row. `row` is called with each row's pixels to fill in, and the row's index in the rectangle.
    func write(_ r: PixelRect, row: (UnsafeMutableBufferPointer<UInt32>, Int) -> Void) {
        let width = current.width
        back.withUnsafeMutableBufferPointer { pixels in
            for y in 0..<r.height {
                let start = (r.y + y) * width + r.x
                row(UnsafeMutableBufferPointer(rebasing: pixels[start..<start + r.width]), y)
            }
        }
    }

    func copy(_ r: PixelRect, fromX: Int, fromY: Int) {
        let width = current.width
        back.withUnsafeMutableBufferPointer { pixels in
            let base = pixels.baseAddress!
            let rows = fromY < r.y ? Array((0..<r.height).reversed()) : Array(0..<r.height)
            for y in rows {
                memmove(base + (r.y + y) * width + r.x, base + (fromY + y) * width + fromX, r.width * 4)
            }
        }
    }

    func drawJPEG(_ data: [UInt8], in r: PixelRect) throws {
        // The system would open dozens of other formats too, some with a history of holes. The computer has no reason to send them.
        guard data.starts(with: [0xFF, 0xD8, 0xFF]),
              let source = CGImageSourceCreateWithData(Data(data) as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.jpeg",
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              image.width == r.width, image.height == r.height
        else { throw StreamError.malformed("Bad JPEG rectangle") }
        let width = current.width
        back.withUnsafeMutableBufferPointer { pixels in
            let context = CGContext(
                data: pixels.baseAddress! + r.y * width + r.x, width: r.width, height: r.height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: Self.colorSpace, bitmapInfo: Self.bitmapInfo)
            context?.setBlendMode(.copy)
            context?.interpolationQuality = .none
            context?.draw(image, in: CGRect(x: 0, y: 0, width: r.width, height: r.height))
        }
    }

    func commit(_ rects: [PixelRect]) {
        guard !rects.isEmpty else { return }
        lock.withLock {
            let width = current.width
            back.withUnsafeBufferPointer { source in
                front.withUnsafeMutableBufferPointer { target in
                    for r in rects where r.width > 0 {
                        for y in r.y..<r.y + r.height {
                            let start = y * width + r.x
                            memcpy(target.baseAddress! + start, source.baseAddress! + start, r.width * 4)
                        }
                    }
                }
            }
            generation += 1
        }
    }

    // MARK: Reading (any thread)

    /// Copies the screen out if it changed since `seen`. The destination must be `expected` pixels in size.
    public func copyIfChanged(since seen: inout UInt64, expected: PixelSize, to destination: UnsafeMutableRawPointer, bytesPerRow: Int) -> Bool {
        lock.withLock {
            guard generation != seen, current == expected, !front.isEmpty else { return false }
            front.withUnsafeBytes { source in
                for y in 0..<current.height {
                    memcpy(destination + y * bytesPerRow, source.baseAddress! + y * current.width * 4, current.width * 4)
                }
            }
            seen = generation
            return true
        }
    }

    public func image() -> CGImage? {
        let (pixels, size) = lock.withLock { (front, current) }
        guard !pixels.isEmpty else { return nil }
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: size.width, height: size.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size.width * 4,
            space: Self.colorSpace, bitmapInfo: CGBitmapInfo(rawValue: Self.bitmapInfo), provider: provider,
            decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// The remote pointer's picture. The app draws it at the finger's position at once instead of waiting for the network.
public struct RemoteCursor: Sendable, Equatable {
    public var size: PixelSize
    public var hotspotX: Int
    public var hotspotY: Int
    /// Premultiplied R,G,B,A bytes.
    public var rgba: [UInt8]

    public var image: CGImage? {
        guard size.width > 0, size.height > 0, let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
        return CGImage(
            width: size.width, height: size.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
