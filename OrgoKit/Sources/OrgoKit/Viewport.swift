import CoreGraphics

/// Which part of the computer's screen is shown, and how large. Unmagnified, all of it, as large as fits.
public struct Viewport: Sendable, Equatable {
    public private(set) var zoom = 1.0
    private var screen = CGSize.zero
    private var space = CGSize.zero
    /// The point of the computer's screen that is in the middle of the view.
    private var middle = CGPoint.zero

    private static let deepest = 4.0
    /// How close to the edge of a magnified view the pointer gets before the view follows it.
    private static let margin = 28.0

    public init() {}

    /// Points per remote pixel.
    public var scale: Double {
        guard screen.width > 0, screen.height > 0 else { return 1 }
        return min(space.width / screen.width, space.height / screen.height) * zoom
    }

    /// Where the whole of the computer's screen lies in the view.
    public var frame: CGRect {
        CGRect(
            x: space.width / 2 - middle.x * scale, y: space.height / 2 - middle.y * scale,
            width: screen.width * scale, height: screen.height * scale)
    }

    public mutating func fit(_ screen: PixelSize, in space: CGSize) {
        let size = CGSize(width: screen.width, height: screen.height)
        guard size != self.screen || space != self.space else { return }
        if size != self.screen { (zoom, middle) = (1, CGPoint(x: size.width / 2, y: size.height / 2)) }
        (self.screen, self.space) = (size, space)
        settle()
    }

    /// The point of the computer's screen under a point of the view.
    public func remote(_ point: CGPoint) -> CGPoint {
        guard scale > 0 else { return middle }
        return CGPoint(x: (point.x - frame.minX) / scale, y: (point.y - frame.minY) / scale)
    }

    /// Magnifies around a point of the view, which keeps showing the same thing.
    public mutating func magnify(by factor: Double, around point: CGPoint) {
        guard factor.isFinite, factor > 0, scale > 0 else { return }
        let still = remote(point)
        zoom = min(max(zoom * factor, 1), Self.deepest)
        middle = CGPoint(x: still.x - (point.x - space.width / 2) / scale, y: still.y - (point.y - space.height / 2) / scale)
        settle()
    }

    /// Moves the view just enough to show this point of the computer's screen, and a little around it.
    public mutating func follow(_ point: CGPoint) {
        guard scale > 0 else { return }
        let reach = CGSize(
            width: max(space.width / 2 - Self.margin, 0) / scale, height: max(space.height / 2 - Self.margin, 0) / scale)
        middle.x = min(max(middle.x, point.x - reach.width), point.x + reach.width)
        middle.y = min(max(middle.y, point.y - reach.height), point.y + reach.height)
        settle()
    }

    /// Shows nothing beyond the edges of the computer's screen, unless it is smaller than the view. Then it is centred.
    private mutating func settle() {
        guard scale > 0 else { return }
        func clamp(_ middle: Double, _ length: Double, _ space: Double) -> Double {
            let half = space / scale / 2
            return half * 2 >= length ? length / 2 : min(max(middle, half), length - half)
        }
        middle = CGPoint(x: clamp(middle.x, screen.width, space.width), y: clamp(middle.y, screen.height, space.height))
    }
}
