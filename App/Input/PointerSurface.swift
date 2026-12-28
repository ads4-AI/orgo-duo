import OrgoKit
import SwiftUI

struct Trackpad: UIViewRepresentable {
    let connection: Connection

    func makeUIView(context: Context) -> PointerSurface {
        let view = PointerSurface(connection: connection)
        view.backgroundColor = UIColor(white: 0.13, alpha: 1)
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Trackpad"
        view.accessibilityTraits = .allowsDirectInteraction
        return view
    }

    func updateUIView(_ view: PointerSurface, context: Context) {}
}

/// Works the computer the way a MacBook's trackpad does. The remote screen itself is one too, where a tap or a press also
/// moves the pointer there.
class PointerSurface: TouchSurface {
    let connection: Connection

    private var glide: Task<Void, Never>?
    /// Since the first finger landed.
    private var hasMoved = false
    private var isScrolling = false
    private var isPressed = false
    /// The connection's count of click button presses when the first finger landed. Nil when one was down already.
    private var presses: Int?
    /// A click button was down at some time while these fingers were.
    private var usesButton: Bool { presses != connection.buttonPresses }
    private let click = UIImpactFeedbackGenerator(style: .rigid)
    private let nudge = UIImpactFeedbackGenerator(style: .soft)

    init(connection: Connection) {
        self.connection = connection
        super.init(frame: .zero)
    }

    /// Moves the pointer to where a finger is. A trackpad only knows movement, so there this does nothing.
    func aim(at point: CGPoint) {}

    func pinch(_ factor: Double, around point: CGPoint) { connection.zoomApp(by: factor) }

    override func fingerLanded(isFirst: Bool) {
        glide?.cancel()
        guard isFirst else { return }
        options = connection.trackpad.touchOptions
        (hasMoved, isScrolling) = (false, false)
        presses = connection.holdsButton ? nil : connection.buttonPresses
        click.prepare()
    }

    override func handle(_ event: TouchReader.Event) {
        // With a click button, a finger here only moves the pointer. It may rest or tap on the way, or lift along with the
        // thumb, and none of that is a click.
        switch event {
        case .tap where usesButton, .buttonDown(_, _, by: .hold) where usesButton, .buttonDown(_, _, by: .secondTap) where usesButton: return
        case .buttonDown where connection.holdsButton, .secondaryPress where connection.holdsButton: return
        default: break
        }
        switch event {
        case .move(let dx, let dy, let seconds):
            hasMoved = true
            connection.movePointer(dx: dx, dy: dy, seconds: seconds)
        case .tap(let fingers, let x, let y):
            aim(at: CGPoint(x: x, y: y))
            switch fingers {
            case 1: connection.click(.left)
            case 2: connection.click(.right)
            default: connection.lookUp()
            }
            click.impactOccurred(intensity: 0.5)
        case .buttonDown(let x, let y, let cause):
            // The second click of a double-click must land where the first did, and a press after a slide where the pointer is.
            if cause != .secondTap, !hasMoved { aim(at: CGPoint(x: x, y: y)) }
            connection.press(.left)
            isPressed = cause == .press
            if cause != .secondTap { click.impactOccurred() }
        case .buttonUp:
            connection.release()
            if isPressed { click.impactOccurred(intensity: 0.5) }
            isPressed = false
        case .secondaryPress(let x, let y):
            aim(at: CGPoint(x: x, y: y))
            connection.click(.right)
            click.impactOccurred()
        case .scroll(let dx, let dy):
            if !isScrolling { aim(at: centre) }
            isScrolling = true
            connection.scroll(dx: dx, dy: dy)
        case .scrollEnded(let vx, let vy, let flick):
            if let flick, connection.turnPage(flick) {
                nudge.impactOccurred()
                connection.endScroll()
            } else {
                startGlide(CGPoint(x: vx, y: vy))
            }
        case .pinch(let factor, let x, let y): pinch(factor, around: CGPoint(x: x, y: y))
        case .pinchEnded: connection.endZoom()
        case .smartZoom(let x, let y):
            aim(at: CGPoint(x: x, y: y))
            connection.toggleMagnifier()
        case .swipe(let direction):
            connection.swipe(direction)
            nudge.impactOccurred()
        case .swipeMoved(let dx):
            if connection.slide(dx: dx) { nudge.impactOccurred(intensity: 0.5) }
        case .swipeEnded: connection.endSwipe()
        case .gather:
            connection.gather()
            nudge.impactOccurred()
        case .spread:
            connection.spread()
            nudge.impactOccurred()
        }
    }

    /// Lets a flicked scroll run on and slow down.
    private func startGlide(_ start: CGPoint) {
        var velocity = start
        glide = Task { [weak self] in
            while !Task.isCancelled, let self, hypot(velocity.x, velocity.y) > 40 {
                connection.scroll(dx: velocity.x / 60, dy: velocity.y / 60)
                velocity = CGPoint(x: velocity.x * 0.95, y: velocity.y * 0.95)
                try? await Task.sleep(for: .milliseconds(16))
            }
            if !Task.isCancelled { self?.connection.endScroll() }
        }
    }
}
