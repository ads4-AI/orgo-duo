import CoreGraphics

/// The pointer's place on the remote screen, moved by relative swipes as on a laptop.
public struct TrackpadPointer: Sendable, Equatable {
    public private(set) var x: Double
    public private(set) var y: Double
    private var size: PixelSize
    private let os: OperatingSystem
    private var scrollX = 0.0
    private var scrollY = 0.0

    /// How far the pointer goes for the same swipe. 1 is the normal speed.
    public var speed = 1.0

    public init(size: PixelSize, os: OperatingSystem = .linux) {
        self.size = size
        self.os = os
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
        let pace = (dx * dx + dy * dy).squareRoot() / max(seconds, 1.0 / 240)
        let gain = (0.9 + 1.8 * min(max(pace - 60, 0) / 900, 1)) * speed
        x += dx * gain * scale
        y += dy * gain * scale
        clamp()
    }

    public mutating func jump(toX x: Double, y: Double) {
        (self.x, self.y) = (x, y)
        clamp()
    }

    /// Whole wheel notches for a two-finger swipe. The content follows the fingers, as on a Mac.
    public mutating func scroll(dx: Double, dy: Double, scale: Double) -> [PointerButtons] {
        // Finger travel, in points, for one notch. A browser on Linux or Windows moves about 120 pixels a notch. A Mac moves
        // one, so there the content can stay with the fingers, and run a little ahead of them.
        let notch = os == .mac ? 1 / max(1.5 * scale, 0.5) : 30
        scrollX += dx
        scrollY += dy
        var notches: [PointerButtons] = []
        while abs(scrollY) >= notch {
            notches.append(scrollY > 0 ? .wheelUp : .wheelDown)
            scrollY -= scrollY > 0 ? notch : -notch
        }
        // Apple's server has no sideways wheel: it would take these for clicks of other mouse buttons.
        guard os != .mac else { return notches }
        while abs(scrollX) >= notch {
            notches.append(scrollX > 0 ? .wheelLeft : .wheelRight)
            scrollX -= scrollX > 0 ? notch : -notch
        }
        return notches
    }

    public mutating func endScroll() { (scrollX, scrollY) = (0, 0) }

    private mutating func clamp() {
        x = min(max(x, 0), Double(max(size.width - 1, 0)))
        y = min(max(y, 0), Double(max(size.height - 1, 0)))
    }
}

/// The mouse buttons that are down, and what keeps each there. A tap on the trackpad must not drop what a thumb on a click
/// button is dragging.
public struct HeldButtons: Sendable {
    public enum Holder: Sendable { case finger, leftButton, rightButton }

    private var held: [Holder: PointerButtons] = [:]

    public init() {}

    public var all: PointerButtons { held.values.reduce([]) { $0.union($1) } }
    public var isEmpty: Bool { held.isEmpty }
    /// A click button is down, so fingers elsewhere only move the pointer.
    public var byButton: Bool { held.keys.contains { $0 != .finger } }

    public mutating func press(_ button: PointerButtons, by holder: Holder) { held[holder] = button }

    /// Returns false when that holder had nothing down.
    public mutating func release(by holder: Holder) -> Bool { held.removeValue(forKey: holder) != nil }
}
