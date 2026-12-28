import Foundation

/// Reads touches the way a MacBook reads its trackpad: one finger points, two scroll, zoom and right-click, three and four
/// move around the desktop, and pressing harder clicks. It knows nothing of views or computers, so every rule is testable.
public struct TouchReader: Sendable {
    public struct Touch: Sendable {
        public let id: Int
        public let x: Double
        public let y: Double
        /// How far the contact reaches from its centre, in points. It grows as the fingertip is pressed flat.
        public let radius: Double
        public init(id: Int, x: Double, y: Double, radius: Double = 20) {
            (self.id, self.x, self.y, self.radius) = (id, x, y, radius)
        }
    }

    public enum Direction: Sendable { case left, right, up, down }

    public enum Event: Equatable, Sendable {
        case move(dx: Double, dy: Double, seconds: Double)
        /// A quick touch, with one, two or three fingers.
        case tap(fingers: Int, x: Double, y: Double)
        /// The button goes down under the finger, and stays down.
        case buttonDown(x: Double, y: Double, by: Cause)
        case buttonUp
        /// Two fingers pressed down: a right click, at once.
        case secondaryPress(x: Double, y: Double)
        case scroll(dx: Double, dy: Double)
        /// Speeds in points a second. `flick` is set when it was a quick sideways swipe, which turns pages.
        case scrollEnded(vx: Double, vy: Double, flick: Direction?)
        /// `factor` multiplies the zoom so far.
        case pinch(factor: Double, x: Double, y: Double)
        case pinchEnded
        case smartZoom(x: Double, y: Double)
        /// Three or four fingers, once per swipe.
        case swipe(Direction)
        /// Sideways travel while the fingers of a swipe are still down.
        case swipeMoved(dx: Double)
        case swipeEnded
        /// Four or more fingers drawn together, or spread apart.
        case gather, spread
    }

    public enum Cause: Sendable { case press, hold, secondTap }

    public struct Options: Equatable, Sendable {
        /// How much larger than at rest the contact must get to count as a press. Nil turns pressing off.
        public var pressRatio: Double? = 1.3
        /// Double-tapping with two fingers zooms. Right clicks then wait to see whether a second tap follows.
        public var smartZoom = false
        public init() {}
    }

    public var options = Options()

    enum Limit {
        static let tapTravel = 8.0
        static let holdTravel = 4.0
        static let tapTime = 0.28
        static let holdTime = 0.38
        static let secondTapTime = 0.25
        static let secondTapDistance = 40.0
        /// Long enough to see whether another finger is landing too.
        static let secondTapPause = 0.06
        static let pointerSlop = 2.0
        static let dragSlop = 6.0
        static let scrollSlop = 5.0
        static let pinchSlop = 14.0
        static let swipeTravel = 26.0
        static let flickWindow = 0.08
        static let pressTime = 0.02
    }

    private enum Mode: Equatable { case deciding, moving, pressed, dragging, scrolling, pinching, swiping, spent }

    private struct Finger {
        let landedX: Double, landedY: Double
        var x: Double, y: Double
        /// Where it was when the number of fingers last changed.
        var fromX: Double, fromY: Double
        var press: PressSense
    }

    private var fingers: [Int: Finger] = [:]
    private var mode = Mode.deciding
    private var most = 0
    private var began = 0.0
    private var lastMove = 0.0
    private var lastLift = 0.0
    /// The furthest any finger got from where it landed.
    private var wander = 0.0
    private var start = (x: 0.0, y: 0.0)
    private var holdAt: Double?
    /// When a touch right after a tap starts a drag, unless it lifts or a second finger joins first.
    private var dragAt: Double?
    private var lastTap: (time: Double, x: Double, y: Double)?
    private var waitingTap: (deadline: Double, x: Double, y: Double)?
    private var recent: [(time: Double, dx: Double, dy: Double)] = []
    private var scrolled = (x: 0.0, y: 0.0)
    private var scrollBegan = 0.0
    private var spreadFrom = 0.0

    public init() {}

    public var fingerCount: Int { fingers.count }

    /// How hard the hardest finger presses: 0 at rest, 1 where a press begins.
    public var pressure: Double { fingers.values.map(\.press.level).max() ?? 0 }

    /// When to call `tick`, if nothing else happens first.
    public var deadline: Double? {
        [holdAt, dragAt, waitingTap?.deadline, pressAt].compactMap { $0 }.min()
    }

    // MARK: Touches

    public mutating func began(_ touches: [Touch], at time: Double) {
        guard !touches.isEmpty else { return }
        let isFirst = fingers.isEmpty
        if isFirst {
            mode = .deciding
            (most, wander, began, lastMove) = (0, 0, time, time)
            start = (touches[0].x, touches[0].y)
        }
        for touch in touches {
            fingers[touch.id] = Finger(
                landedX: touch.x, landedY: touch.y, x: touch.x, y: touch.y, fromX: touch.x, fromY: touch.y,
                press: PressSense(radius: touch.radius, x: touch.x, y: touch.y, time: time))
        }
        most = max(most, fingers.count)
        // A tap or press with several fingers is in the middle of them.
        if fingers.count == most, wander <= Limit.tapTravel { start = centre }
        (holdAt, dragAt) = (nil, nil)

        if isFirst, touches.count == 1 {
            // A second touch right after a tap: a double click if it lifts, a drag if it stays or slides.
            if let tap = lastTap, time - tap.time < Limit.secondTapTime, hypot(start.x - tap.x, start.y - tap.y) < Limit.secondTapDistance {
                dragAt = time + Limit.secondTapPause
            } else {
                holdAt = time + Limit.holdTime
            }
        } else if !isFirst {
            switch mode {
            case .deciding, .moving:
                mode = .deciding
            // Fingers rarely land together. A third one just after two began to scroll makes it a swipe.
            case .scrolling where time - began < 0.15 || time - scrollBegan < 0.08: mode = .deciding
            default: break
            }
            settle()
        }
        if isFirst { waitingTap?.deadline = time + Limit.tapTime }
    }

    public mutating func moved(_ touches: [Touch], at time: Double) -> [Event] {
        let events = readMove(touches, at: time)
        // Something other than a second tap: the first one was a right click after all, and comes before this.
        guard mode != .deciding, let tap = waitingTap else { return events }
        waitingTap = nil
        return [.tap(fingers: 2, x: tap.x, y: tap.y)] + events
    }

    private mutating func readMove(_ touches: [Touch], at time: Double) -> [Event] {
        let seconds = max(time - lastMove, 0.001)
        var largest = (dx: 0.0, dy: 0.0)
        let before = centre
        for touch in touches {
            guard var finger = fingers[touch.id] else { continue }
            let (dx, dy) = (touch.x - finger.x, touch.y - finger.y)
            if hypot(dx, dy) > hypot(largest.dx, largest.dy) { largest = (dx, dy) }
            (finger.x, finger.y) = (touch.x, touch.y)
            finger.press.feel(radius: touch.radius, x: touch.x, y: touch.y, time: time, ratio: options.pressRatio)
            wander = max(wander, hypot(touch.x - finger.landedX, touch.y - finger.landedY))
            fingers[touch.id] = finger
        }
        if largest != (0, 0) { lastMove = time }  // The contact can change shape while staying in place.
        if wander > Limit.holdTravel { holdAt = nil }
        let step = (dx: centre.x - before.x, dy: centre.y - before.y)
        if let press = pressIfFelt(at: time) { return [press] }

        switch mode {
        case .deciding: return decide(at: time, seconds: seconds)
        case .moving:
            // A finger being pressed flat rolls a little. That must not nudge the pointer off what is being pressed.
            if fingers.values.contains(where: { $0.press.isGrowing }), hypot(step.dx, step.dy) < 1.5 { return [] }
            return step == (0, 0) ? [] : [.move(dx: step.dx, dy: step.dy, seconds: seconds)]
        case .pressed:
            let shift = shift
            if hypot(shift.dx, shift.dy) > Limit.dragSlop {
                mode = .dragging
                return []
            }
            guard fingers.values.allSatisfy({ $0.press.hasEased }) else { return [] }
            mode = .moving
            return [.buttonUp]
        case .dragging: return largest == (0, 0) ? [] : [.move(dx: largest.dx, dy: largest.dy, seconds: seconds)]
        case .scrolling: return step == (0, 0) ? [] : [scroll(step.dx, step.dy, at: time)]
        case .pinching:
            guard spreadFrom > 0, spread > 0 else { return [] }
            let factor = spread / spreadFrom
            spreadFrom = spread
            return factor == 1 ? [] : [.pinch(factor: factor, x: centre.x, y: centre.y)]
        case .swiping: return step.dx == 0 ? [] : [.swipeMoved(dx: step.dx)]
        case .spent: return []
        }
    }

    public mutating func ended(_ ids: [Int], at time: Double) -> [Event] {
        let had = fingers.count
        for id in ids { fingers[id] = nil }
        guard fingers.count < had else { return [] }
        lastLift = time
        var events: [Event] = []

        switch mode {
        case .scrolling where fingers.count < 2:
            events.append(endScroll(at: time))
            mode = .deciding
            wander = .infinity  // Whatever comes next, it was not a tap.
        case .pinching where fingers.count < 2:
            events.append(.pinchEnded)
            mode = .deciding
            wander = .infinity
        case .swiping where fingers.isEmpty: events.append(.swipeEnded)
        case .pressed where fingers.isEmpty, .dragging where fingers.isEmpty:
            events.append(.buttonUp)
            if wander <= Limit.tapTravel, time - began < Limit.tapTime { lastTap = (time, start.x, start.y) }
        case .deciding where fingers.isEmpty, .moving where fingers.isEmpty:
            if wander <= Limit.tapTravel, time - began < Limit.tapTime { events += tapped(at: time) }
        default: break
        }
        (holdAt, dragAt) = (nil, nil)
        if !fingers.isEmpty { settle() }
        return events
    }

    /// The system took the touches away. Lets go of whatever is held, and starts afresh.
    public mutating func cancelled() -> [Event] {
        let events: [Event] = switch mode {
        case _ where fingers.isEmpty: []
        case .pressed, .dragging: [.buttonUp]
        case .scrolling: [.scrollEnded(vx: 0, vy: 0, flick: nil)]
        case .pinching: [.pinchEnded]
        case .swiping: [.swipeEnded]
        default: []
        }
        let options = options
        self = TouchReader()
        self.options = options
        return events
    }

    public mutating func tick(at time: Double) -> [Event] {
        var events: [Event] = []
        if let tap = waitingTap, time >= tap.deadline {
            waitingTap = nil
            events.append(.tap(fingers: 2, x: tap.x, y: tap.y))
        }
        if let press = pressIfFelt(at: time) { return events + [press] }
        if let due = dragAt, time >= due { events += startDrag() }
        if let due = holdAt, time >= due {
            holdAt = nil
            if fingers.count == 1, mode == .deciding || mode == .moving, let finger = fingers.values.first {
                mode = .dragging
                events.append(.buttonDown(x: finger.x, y: finger.y, by: .hold))
            }
        }
        return events
    }

    // MARK: Deciding

    private mutating func decide(at time: Double, seconds: Double) -> [Event] {
        let shift = shift
        let travel = hypot(shift.dx, shift.dy)
        switch fingers.count {
        case 1:
            // The last finger to lift often slides a little. Only one that stays goes back to pointing.
            if most > 1, time - lastLift < 0.1 {
                settle()
                return []
            }
            guard travel > Limit.pointerSlop else { return [] }
            if dragAt != nil { return startDrag() + [.move(dx: shift.dx, dy: shift.dy, seconds: seconds)] }
            mode = .moving
            return [.move(dx: shift.dx, dy: shift.dy, seconds: seconds)]
        case 2:
            let growth = spread - spreadFrom
            if abs(growth) > Limit.pinchSlop, abs(growth) > travel * 1.2 {
                mode = .pinching
                spreadFrom = spread
                return []
            }
            guard travel > Limit.scrollSlop else { return [] }
            mode = .scrolling
            (scrollBegan, scrolled, recent) = (time, (0, 0), [])
            return [scroll(shift.dx, shift.dy, at: time)]
        default:
            if fingers.count >= 4, spreadFrom > 0 {
                let ratio = spread / spreadFrom
                if ratio < 0.76 || ratio > 1.3 {
                    mode = .spent
                    return [ratio < 1 ? .gather : .spread]
                }
            }
            guard travel > Limit.swipeTravel else { return [] }
            mode = .swiping
            return [.swipe(abs(shift.dx) > abs(shift.dy) ? (shift.dx > 0 ? .right : .left) : (shift.dy > 0 ? .down : .up))]
        }
    }

    /// When the contact felt now counts as a press, if it lasts. Nil when nothing is pressing, or a press means nothing here.
    private var pressAt: Double? {
        guard options.pressRatio != nil, mode == .deciding || mode == .moving, let since = fingers.values.compactMap(\.press.since).min() else { return nil }
        switch fingers.count {
        // The last finger to lift rolls off the glass, which can feel like a press.
        case 1: return max(since + Limit.pressTime, most > 1 ? lastLift + 0.1 : 0)
        case 2: return wander <= Limit.tapTravel ? since + Limit.pressTime : nil
        default: return nil
        }
    }

    private mutating func pressIfFelt(at time: Double) -> Event? {
        guard let due = pressAt, time >= due, let finger = fingers.values.first(where: { $0.press.since != nil }) else { return nil }
        guard fingers.count == 1 else {
            mode = .spent
            return .secondaryPress(x: start.x, y: start.y)
        }
        (holdAt, dragAt) = (nil, nil)
        mode = .pressed
        settle()
        return .buttonDown(x: finger.x, y: finger.y, by: .press)
    }

    private mutating func startDrag() -> [Event] {
        dragAt = nil
        mode = .dragging
        return [.buttonDown(x: start.x, y: start.y, by: .secondTap)]
    }

    private mutating func tapped(at time: Double) -> [Event] {
        guard most <= 3 else { return [] }
        let waited = waitingTap
        waitingTap = nil
        if most == 1 { lastTap = (time, start.x, start.y) }
        guard most == 2, options.smartZoom else {
            return (waited.map { [.tap(fingers: 2, x: $0.x, y: $0.y)] } ?? []) + [.tap(fingers: most, x: start.x, y: start.y)]
        }
        guard waited == nil else { return [.smartZoom(x: start.x, y: start.y)] }
        waitingTap = (time + Limit.secondTapTime, start.x, start.y)
        return []
    }

    private mutating func scroll(_ dx: Double, _ dy: Double, at time: Double) -> Event {
        scrolled = (scrolled.x + dx, scrolled.y + dy)
        recent.removeAll { time - $0.time > Limit.flickWindow }
        recent.append((time, dx, dy))
        return .scroll(dx: dx, dy: dy)
    }

    private func endScroll(at time: Double) -> Event {
        guard time - lastMove < 0.05 else { return .scrollEnded(vx: 0, vy: 0, flick: nil) }
        let sum = recent.reduce((x: 0.0, y: 0.0)) { ($0.x + $1.dx, $0.y + $1.dy) }
        let isFlick = time - began < 0.35 && abs(scrolled.x) > 70 && abs(scrolled.x) > abs(scrolled.y) * 3
        return .scrollEnded(vx: sum.x / Limit.flickWindow, vy: sum.y / Limit.flickWindow, flick: isFlick ? (scrolled.x > 0 ? .right : .left) : nil)
    }

    // MARK: Geometry

    private var centre: (x: Double, y: Double) {
        let count = Double(max(fingers.count, 1))
        return (fingers.values.reduce(0) { $0 + $1.x } / count, fingers.values.reduce(0) { $0 + $1.y } / count)
    }

    /// How far the fingers have moved together since their number last changed.
    private var shift: (dx: Double, dy: Double) {
        let count = Double(max(fingers.count, 1))
        return (fingers.values.reduce(0) { $0 + $1.x - $1.fromX } / count, fingers.values.reduce(0) { $0 + $1.y - $1.fromY } / count)
    }

    /// With two fingers, the distance between them. With more, twice the average distance from their centre.
    private var spread: Double {
        let centre = centre
        return fingers.values.reduce(0) { $0 + hypot($1.x - centre.x, $1.y - centre.y) } / Double(max(fingers.count, 1)) * 2
    }

    private mutating func settle() {
        for id in fingers.keys { (fingers[id]!.fromX, fingers[id]!.fromY) = (fingers[id]!.x, fingers[id]!.y) }
        spreadFrom = spread
    }
}

/// Tells a press from a touch. The iPhone has no pressure sensor, but a fingertip pressed harder flattens and covers more
/// glass. Fingers differ in size, so each contact is compared with itself at rest.
struct PressSense: Sendable {
    private let landed: Double
    /// The radius with the finger just resting. Follows a finger that eases at once, and one that settles in slowly.
    private var rest: Double
    private var peak = 0.0
    private var radius: Double
    private var limit = Double.infinity
    private var last: Double
    private var spot: (x: Double, y: Double, time: Double)
    /// When the contact grew past the limit.
    private(set) var since: Double?

    init(radius: Double, x: Double, y: Double, time: Double) {
        (landed, last, rest, self.radius) = (time, time, radius, radius)
        spot = (x, y, time)
    }

    mutating func feel(radius: Double, x: Double, y: Double, time: Double, ratio: Double?) {
        let seconds = time - last
        (self.radius, last) = (radius, time)
        if hypot(x - spot.x, y - spot.y) > 5 { spot = (x, y, time) }
        guard let ratio else { return }
        // A finger spreads out as it lands, pressed or not.
        guard time - landed > 0.1 else {
            rest = max(rest, radius)
            return
        }
        limit = max(rest * ratio, rest + 3)
        if radius < limit {
            rest += (radius - rest) * (radius < rest ? 0.3 : min(seconds / 2, 1))
            since = nil
        } else {
            peak = since == nil ? radius : max(peak, radius)
            // A finger on the move changes shape all the time.
            if since == nil, time - spot.time > 0.06 { since = time }
        }
    }

    /// 0 at rest, 1 where a press begins.
    var level: Double { limit.isFinite ? max(radius - rest, 0) / (limit - rest) : 0 }

    /// On its way from resting to pressed.
    var isGrowing: Bool { limit.isFinite && radius > rest + (limit - rest) * 0.4 }

    /// Has come most of the way back from the press.
    var hasEased: Bool { radius < rest + (max(peak, limit) - rest) * 0.45 }
}
