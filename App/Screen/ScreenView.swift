import IOSurface
import OrgoKit
import SwiftUI

struct RemoteScreen: UIViewRepresentable {
    let connection: Connection

    func makeUIView(context: Context) -> ScreenView { ScreenView(connection: connection) }
    func updateUIView(_ view: ScreenView, context: Context) { view.setNeedsLayout() }
    static func dismantleUIView(_ view: ScreenView, coordinator: ()) { view.stop() }
}

/// Shows the computer's screen, with the pointer drawn on top by the phone so it never waits for the network.
final class ScreenView: PointerSurface {
    private let picture = CALayer()
    private let arrow = CALayer()
    private var link: CADisplayLink?
    private var surfaces: [IOSurface] = []
    private var surfaceSize = PixelSize(width: 0, height: 0)
    private var seen: UInt64 = 0
    private weak var shownSession: RFBSession?
    private var shownCursor: RemoteCursor?

    override init(connection: Connection) {
        super.init(connection: connection)
        clipsToBounds = true
        picture.isOpaque = true
        picture.contentsGravity = .resize
        layer.addSublayer(picture)
        layer.addSublayer(arrow)
        isAccessibilityElement = true
        accessibilityLabel = "Screen of \(connection.computer.name)"
        accessibilityTraits = .allowsDirectInteraction
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        stop()
        guard window != nil else { return }
        link = CADisplayLink(target: self, selector: #selector(tick))
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link?.add(to: .main, forMode: .common)
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        place()
    }

    /// The black bands around the picture are not for clicking: the edge nearest to them holds the Dock or the taskbar, and a
    /// palm may rest there. Once one finger is on the picture, others may land anywhere.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        super.point(inside: point, with: event) && (isTouched || picture.frame.insetBy(dx: -20, dy: -20).contains(point))
    }

    /// A tap here lands on what is under the finger.
    override func aim(at point: CGPoint) {
        guard surfaceSize.width > 0 else { return }
        connection.jumpPointer(to: connection.viewport.remote(point))
    }

    /// Pinching the screen itself magnifies the view of it. On the trackpad, it zooms in the program.
    override func pinch(_ factor: Double, around point: CGPoint) { connection.magnify(by: factor, around: point) }

    private func place() {
        guard surfaceSize.width > 0, bounds.width > 0 else { return }
        connection.fitView(in: bounds.size, showing: surfaceSize)
        let frame = connection.viewport.frame
        if picture.frame != frame { withoutAnimation { picture.frame = frame } }
        placeCursor()
    }

    @objc private func tick() {
        guard let session = connection.session else { return }
        if session !== shownSession {
            shownSession = session
            seen = 0
        }
        let size = session.framebuffer.size
        if size != surfaceSize, size.width > 0 { makeSurfaces(size) }
        // A surface still on the glass must not be written to.
        if let free = surfaces.first(where: { !$0.isInUse }) {
            free.lock(options: [], seed: nil)
            let isNew = session.framebuffer.copyIfChanged(since: &seen, expected: surfaceSize, to: free.baseAddress, bytesPerRow: free.bytesPerRow)
            free.unlock(options: [], seed: nil)
            if isNew { withoutAnimation { picture.contents = free } }
        }
        place()
    }

    private func makeSurfaces(_ size: PixelSize) {
        surfaceSize = size
        seen = 0
        surfaces = (0..<3).compactMap { _ in
            IOSurface(properties: [.width: size.width, .height: size.height, .bytesPerElement: 4, .pixelFormat: 0x4247_5241 as UInt32])  // 'BGRA'
        }
        place()
    }

    private func placeCursor() {
        guard picture.frame.width > 0 else { return }
        withoutAnimation {
            if shownCursor != connection.cursor {
                shownCursor = connection.cursor
                arrow.contents = shownCursor?.image
            }
            guard let cursor = shownCursor else { return }
            // Drawn a bit larger than life: a desktop arrow is tiny on a phone.
            let shown = connection.viewport.scale
            let scale = shown * 1.5
            let x = picture.frame.minX + (connection.pointer.x + 0.5) * shown
            let y = picture.frame.minY + (connection.pointer.y + 0.5) * shown
            arrow.frame = CGRect(
                x: x - CGFloat(cursor.hotspotX) * scale, y: y - CGFloat(cursor.hotspotY) * scale,
                width: CGFloat(cursor.size.width) * scale, height: CGFloat(cursor.size.height) * scale)
        }
    }

    private func withoutAnimation(_ change: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        change()
        CATransaction.commit()
    }
}
