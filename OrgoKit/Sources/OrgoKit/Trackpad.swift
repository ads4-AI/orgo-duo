import CoreGraphics

/// The pointer's place on the remote screen, moved by relative swipes as on a laptop.
public struct TrackpadPointer: Sendable, Equatable {
    public private(set) var x: Double
    public private(set) var y: Double
    private var size: PixelSize
    private var scrollX = 0.0
    private var scrollY = 0.0

    /// Finger travel, in points, for one notch of the wheel. Browsers move about 120 pixels a notch.
    static let notch = 30.0

    public init(size: PixelSize) {
        self.size = size
        x = Double(size.width) / 2
        y = Double(size.height) / 2
    }

    public var pixel: (x: Int, y: Int) { (Int(x), Int(y)) }

    public mutating func resize(to size: PixelSize) {
        x *= Double(size.width) / Double(max(self.size.width, 1))
        y *= Double(size.height) / Double(max(self.size.height, 1))
        self.size = size
        clamp()
    }

    /// Slow swipes are precise; fast ones cross the screen. `scale` is remote pixels per point where the screen is shown.
    public mutating func move(dx: Double, dy: Double, seconds: Double, scale: Double) {
        let speed = (dx * dx + dy * dy).squareRoot() / max(seconds, 1.0 / 240)
        let gain = 0.9 + 1.8 * min(max(speed - 60, 0) / 900, 1)
        x += dx * gain * scale
        y += dy * gain * scale
        clamp()
    }

    public mutating func jump(toX x: Double, y: Double) {
        (self.x, self.y) = (x, y)
        clamp()
    }

    /// Whole wheel notches for a two-finger swipe. The content follows the fingers, as on a Mac.
    public mutating func scroll(dx: Double, dy: Double) -> [PointerButtons] {
        scrollX += dx
        scrollY += dy
        var notches: [PointerButtons] = []
        while abs(scrollY) >= Self.notch {
            notches.append(scrollY > 0 ? .wheelUp : .wheelDown)
            scrollY -= scrollY > 0 ? Self.notch : -Self.notch
        }
        while abs(scrollX) >= Self.notch {
            notches.append(scrollX > 0 ? .wheelLeft : .wheelRight)
            scrollX -= scrollX > 0 ? Self.notch : -Self.notch
        }
        return notches
    }

    public mutating func endScroll() { (scrollX, scrollY) = (0, 0) }

    private mutating func clamp() {
        x = min(max(x, 0), Double(max(size.width - 1, 0)))
        y = min(max(y, 0), Double(max(size.height - 1, 0)))
    }
}
