import OrgoKit
import SwiftUI

struct Trackpad: UIViewRepresentable {
    let connection: Connection

    func makeUIView(context: Context) -> PointerSurface {
        let view = PointerSurface(connection: connection)
        view.backgroundColor = UIColor(white: 0.13, alpha: 1)
        view.layer.cornerRadius = 14
        view.layer.cornerCurve = .continuous
        view.isAccessibilityElement = true
        view.accessibilityLabel = "Trackpad"
        view.accessibilityTraits = .allowsDirectInteraction
        return view
    }

    func updateUIView(_ view: PointerSurface, context: Context) {}
}

/// Reads touches as a laptop trackpad does: slide to move, tap to click, two fingers to scroll or right-click. To drag,
/// press and hold, or tap and then slide. The remote screen itself is one too, where a tap also moves the pointer there.
class PointerSurface: UIView {
    let connection: Connection

    private var fingers: [UITouch] = []
    private var mostFingers = 0
    private var began = 0.0
    private var lastMove = 0.0
    private var travel = 0.0
    private var isDragging = false
    private var holdTimer: Task<Void, Never>?
    private var glide: Task<Void, Never>?
    /// Recent two-finger movement, to tell how fast a flick was when the fingers lift.
    private var recent: [(time: Double, step: CGPoint)] = []
    private var lastTap = (time: -1.0, point: CGPoint.zero)
    private let haptic = UIImpactFeedbackGenerator(style: .medium)

    private static let tapTravel = 8.0
    private static let tapTime = 0.28
    private static let holdTime = Duration.milliseconds(380)
    private static let flickWindow = 0.08

    init(connection: Connection) {
        self.connection = connection
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    /// Where on the remote screen a touch lands. Nil on a trackpad, which only knows movement.
    func remotePoint(for point: CGPoint) -> CGPoint? { nil }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        glide?.cancel()
        if fingers.isEmpty, let touch = touches.first {
            mostFingers = 0
            travel = 0
            recent = []
            began = touch.timestamp
            lastMove = touch.timestamp
            let point = touch.location(in: self)
            if touches.count == 1 {
                // A second touch right after a tap: a double-click if it lifts, a drag if it slides.
                if touch.timestamp - lastTap.time < 0.25, hypot(point.x - lastTap.point.x, point.y - lastTap.point.y) < 40 {
                    startDrag()
                } else {
                    waitForHold(at: point)
                }
            }
        }
        fingers += touches
        mostFingers = max(mostFingers, fingers.count)
        if fingers.count > 1 { holdTimer?.cancel() }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let first = touches.first else { return }
        let seconds = max(first.timestamp - lastMove, 0.001)
        lastMove = first.timestamp

        var step = CGPoint.zero
        for touch in touches {
            let (now, before) = (touch.location(in: self), touch.previousLocation(in: self))
            step.x += (now.x - before.x) / CGFloat(fingers.count)
            step.y += (now.y - before.y) / CGFloat(fingers.count)
        }
        travel += hypot(step.x, step.y)
        if travel > Self.tapTravel, !isDragging { holdTimer?.cancel() }

        if fingers.count == 1, mostFingers == 1 || isDragging {
            connection.movePointer(dx: step.x, dy: step.y, seconds: seconds)
        } else if fingers.count == 2, !isDragging {
            connection.scroll(dx: step.x, dy: step.y)
            recent.removeAll { first.timestamp - $0.time > Self.flickWindow }
            recent.append((first.timestamp, step))
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let touch = touches.first else { return }
        fingers.removeAll { touches.contains($0) }
        guard fingers.isEmpty else { return }
        holdTimer?.cancel()

        let point = touch.location(in: self)
        let wasTap = travel <= Self.tapTravel && touch.timestamp - began < Self.tapTime
        if isDragging {
            isDragging = false
            connection.release(.left)
            if wasTap { lastTap = (touch.timestamp, point) }
        } else if wasTap {
            jump(to: point)
            connection.click(mostFingers == 1 ? .left : .right)
            haptic.impactOccurred(intensity: 0.6)
            if mostFingers == 1 { lastTap = (touch.timestamp, point) }
        } else if mostFingers == 2, touch.timestamp - lastMove < 0.05 {
            startGlide()
        }
        if !wasTap, mostFingers == 2 { connection.endScroll() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        holdTimer?.cancel()
        fingers.removeAll()
        if isDragging { connection.release(.left) }
        isDragging = false
    }

    private func jump(to point: CGPoint) {
        if let remote = remotePoint(for: point) { connection.jumpPointer(toX: remote.x, y: remote.y) }
    }

    private func startDrag() {
        isDragging = true
        connection.press(.left)
    }

    private func waitForHold(at point: CGPoint) {
        holdTimer?.cancel()
        holdTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.holdTime)
            guard !Task.isCancelled, let self, fingers.count == 1 else { return }
            jump(to: point)
            startDrag()
            haptic.impactOccurred()
        }
    }

    /// Lets a flicked scroll run on and slow down.
    private func startGlide() {
        var velocity = recent.reduce(CGPoint.zero) {
            CGPoint(x: $0.x + $1.step.x / Self.flickWindow, y: $0.y + $1.step.y / Self.flickWindow)
        }
        glide = Task { [weak self] in
            while !Task.isCancelled, let self, hypot(velocity.x, velocity.y) > 40 {
                connection.scroll(dx: velocity.x / 60, dy: velocity.y / 60)
                velocity = CGPoint(x: velocity.x * 0.95, y: velocity.y * 0.95)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }
}
