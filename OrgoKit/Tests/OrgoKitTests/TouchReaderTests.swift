import Foundation
import Testing
@testable import OrgoKit

/// Fingers on a trackpad. Time moves in 120ths of a second, as on the phone, and the reader's timers run on time.
private struct Hand {
    var reader = TouchReader()
    var time = 100.0
    var events: [TouchReader.Event] = []
    private var fingers: [Int: (x: Double, y: Double, radius: Double)] = [:]

    init(_ options: (inout TouchReader.Options) -> Void = { _ in }) { options(&reader.options) }

    private func touch(_ id: Int) -> TouchReader.Touch { .init(id: id, x: fingers[id]!.x, y: fingers[id]!.y, radius: fingers[id]!.radius) }

    mutating func land(_ id: Int, _ x: Double, _ y: Double, radius: Double = 20) {
        fingers[id] = (x, y, radius)
        reader.began([touch(id)], at: time)
    }

    mutating func lift(_ ids: Int...) {
        for id in ids { fingers[id] = nil }
        events += reader.ended(ids, at: time)
    }

    mutating func wait(_ seconds: Double) {
        let end = time + seconds
        var ticks = 0
        while let due = reader.deadline, due <= end {
            ticks += 1
            guard ticks < 20 else { return #expect(Bool(false), "A timer that never goes off for good") }
            time = max(time, due)
            events += reader.tick(at: time)
        }
        time = end
    }

    /// Moves every finger down now, over the given time.
    mutating func slide(_ dx: Double, _ dy: Double, over seconds: Double, only: Int? = nil) {
        change(over: seconds) { id, start, part in (start.x + dx * part, start.y + dy * part, start.radius) } only: { only == nil || $0 == only }
    }

    mutating func squeeze(to radius: Double, over seconds: Double) {
        change(over: seconds) { _, start, part in (start.x, start.y, start.radius + (radius - start.radius) * part) } only: { _ in true }
    }

    /// Moves the fingers away from their centre, or towards it.
    mutating func stretch(by factor: Double, over seconds: Double) {
        let count = Double(fingers.count)
        let (cx, cy) = (fingers.values.reduce(0) { $0 + $1.x } / count, fingers.values.reduce(0) { $0 + $1.y } / count)
        change(over: seconds) { _, start, part in
            let now = 1 + (factor - 1) * part
            return (cx + (start.x - cx) * now, cy + (start.y - cy) * now, start.radius)
        } only: { _ in true }
    }

    private mutating func change(
        over seconds: Double, _ path: (Int, (x: Double, y: Double, radius: Double), Double) -> (Double, Double, Double), only: (Int) -> Bool
    ) {
        let starts = fingers.filter { only($0.key) }
        let steps = max(Int(seconds * 120), 1)
        for step in 1...steps {
            wait(seconds / Double(steps))
            for (id, start) in starts { fingers[id] = path(id, start, Double(step) / Double(steps)) }
            events += reader.moved(starts.keys.map { touch($0) }, at: time)
        }
    }

    /// What happened, without the numbers, and with repeats folded together.
    var story: [String] {
        events.map { event in
            switch event {
            case .move: "move"
            case .tap(let fingers, _, _): "tap \(fingers)"
            case .buttonDown(_, _, let cause): "down by \(cause)"
            case .buttonUp: "up"
            case .secondaryPress: "right"
            case .scroll: "scroll"
            case .scrollEnded(_, _, let flick): flick.map { "flick \($0)" } ?? "scroll end"
            case .pinch: "pinch"
            case .pinchEnded: "pinch end"
            case .smartZoom: "smart zoom"
            case .swipe(let direction): "swipe \(direction)"
            case .swipeMoved: "slide"
            case .swipeEnded: "swipe end"
            case .gather: "gather"
            case .spread: "spread"
            }
        }.reduce(into: []) { if $0.last != $1 || $1.hasPrefix("tap") { $0.append($1) } }
    }
}

@Suite struct TouchReaderTests {
    @Test(arguments: [1, 2, 3]) func quickTouchesAreTaps(_ count: Int) {
        var hand = Hand()
        for id in 1...count {
            hand.land(id, Double(id) * 60, 50)
            hand.wait(0.012)
        }
        hand.wait(0.06)
        for id in 1...count {
            hand.lift(id)
            hand.wait(0.012)
        }
        #expect(hand.story == ["tap \(count)"])
        #expect(hand.events == [.tap(fingers: count, x: Double(count + 1) * 30, y: 50)])  // In the middle of the fingers.
    }

    @Test func aSlidingFingerPointsAndNeverClicks() {
        var hand = Hand()
        hand.land(1, 0, 0)
        hand.slide(90, 40, over: 0.2)
        hand.wait(1)
        hand.lift(1)
        #expect(hand.story == ["move"])
        let travel = hand.events.reduce(0.0) { if case .move(let dx, _, _) = $1 { $0 + dx } else { $0 } }
        #expect(abs(travel - 90) < 0.01)
    }

    @Test func aShakyTapDoesNotNudgeThePointer() {
        var hand = Hand()
        hand.land(1, 0, 0)
        hand.slide(1.2, 0.8, over: 0.08)
        hand.lift(1)
        #expect(hand.story == ["tap 1"])
    }

    @Test func aSlowPreciseMoveIsNotADrag() {
        var hand = Hand()
        hand.land(1, 0, 0)
        hand.slide(7, 0, over: 0.6)
        hand.lift(1)
        #expect(hand.story == ["move"])
    }

    @Test func twoTapsAreADoubleClickAndASlideAfterATapIsADrag() {
        var hand = Hand()
        hand.land(1, 0, 0)
        hand.wait(0.05)
        hand.lift(1)
        hand.wait(0.1)
        hand.land(1, 3, 0)
        hand.wait(0.05)
        hand.lift(1)
        #expect(hand.story == ["tap 1", "tap 1"])

        hand.events = []
        hand.wait(0.1)
        hand.land(1, 0, 0)
        hand.slide(60, 0, over: 0.2)
        hand.lift(1)
        #expect(hand.story == ["down by secondTap", "move", "up"])
    }

    @Test func scrollingRightAfterATapIsNotADrag() {
        var hand = Hand()
        hand.land(1, 0, 0)
        hand.wait(0.05)
        hand.lift(1)
        hand.wait(0.1)
        hand.land(1, 0, 0)
        hand.wait(0.02)
        hand.land(2, 60, 0)
        hand.slide(0, 50, over: 0.2)
        hand.lift(1, 2)
        #expect(hand.story == ["tap 1", "scroll", "scroll end"])
    }

    @Test func holdingStillDrags() {
        var hand = Hand()
        hand.land(1, 10, 20)
        hand.wait(0.5)
        hand.slide(50, 0, over: 0.2)
        hand.lift(1)
        #expect(hand.story == ["down by hold", "move", "up"])
        #expect(hand.events.first == .buttonDown(x: 10, y: 20, by: .hold))
    }

    // MARK: Pressing

    @Test func pressingClicksAndEasingLetsGo() {
        var hand = Hand()
        hand.land(1, 0, 0)
        hand.squeeze(to: 22, over: 0.05)  // Spreading out as it lands is not a press.
        hand.wait(0.1)
        hand.slide(40, 0, over: 0.2)
        hand.wait(0.1)
        hand.squeeze(to: 31, over: 0.1)
        hand.wait(0.05)
        #expect(hand.story == ["move", "down by press"])
        hand.squeeze(to: 22, over: 0.1)
        #expect(hand.story == ["move", "down by press", "up"])
        hand.squeeze(to: 31, over: 0.1)
        hand.wait(0.05)
        hand.squeeze(to: 22, over: 0.1)
        hand.lift(1)
        #expect(hand.story == ["move", "down by press", "up", "down by press", "up"])
    }

    @Test func aPressCanDragUntilTheFingerLifts() {
        var hand = Hand()
        hand.land(1, 0, 0)
        hand.wait(0.15)
        hand.squeeze(to: 28, over: 0.08)
        hand.wait(0.05)
        hand.slide(5, 0, over: 0.1)
        #expect(hand.story == ["down by press"])  // A finger rolls as it presses; that is not a drag.
        hand.slide(60, 0, over: 0.2)
        hand.squeeze(to: 20, over: 0.1)
        #expect(hand.story == ["down by press", "move"])
        hand.lift(1)
        #expect(hand.story == ["down by press", "move", "up"])
    }

    @Test func pressingWithTwoFingersIsARightClickAtOnce() {
        var hand = Hand { $0.smartZoom = true }
        hand.land(1, 0, 0)
        hand.land(2, 60, 0)
        hand.wait(0.15)
        hand.squeeze(to: 28, over: 0.08)
        hand.wait(0.03)
        #expect(hand.story == ["right"])
        hand.squeeze(to: 20, over: 0.1)
        hand.lift(1, 2)
        hand.wait(1)
        #expect(hand.story == ["right"])
    }

    @Test func aMovingFingerThatChangesShapeIsNotAPress() {
        var hand = Hand()
        hand.land(1, 0, 0)
        hand.slide(30, 0, over: 0.12)
        for radius in [26.0, 20, 27, 21] {
            hand.land(1, 0, 0, radius: radius)
            hand.slide(200, 0, over: 0.15)
        }
        hand.lift(1)
        #expect(!hand.story.contains { $0.hasPrefix("down") })
    }

    @Test func pressingCanBeTurnedOff() {
        var hand = Hand { $0.pressRatio = nil }
        hand.land(1, 0, 0)
        hand.slide(30, 0, over: 0.1)
        hand.wait(0.2)
        hand.squeeze(to: 40, over: 0.1)
        hand.wait(0.3)
        hand.lift(1)
        #expect(hand.story == ["move"])
    }

    // MARK: Two fingers

    @Test func twoFingersScrollAndAFlickRunsOn() {
        var hand = Hand()
        hand.land(1, 0, 0)
        hand.wait(0.02)
        hand.land(2, 60, 0)
        hand.slide(0, -120, over: 0.2)
        hand.lift(1)
        hand.wait(0.01)
        hand.slide(0, -6, over: 0.03)
        hand.lift(2)
        #expect(hand.story == ["scroll", "scroll end"])
        guard case .scrollEnded(_, let speed, nil) = hand.events.last else { return #expect(Bool(false)) }
        #expect(speed < -400)
        let travel = hand.events.reduce(0.0) { if case .scroll(_, let dy) = $1 { $0 + dy } else { $0 } }
        #expect(abs(travel + 120) < 0.01)
    }

    @Test func onlyAQuickSidewaysSwipeTurnsPages() {
        var quick = Hand()
        quick.land(1, 0, 0)
        quick.land(2, 60, 0)
        quick.slide(110, 10, over: 0.15)
        quick.lift(1, 2)
        #expect(quick.story == ["scroll", "flick right"])
        var slow = Hand()
        slow.land(1, 0, 0)
        slow.land(2, 60, 0)
        slow.slide(-150, 0, over: 0.8)
        slow.lift(1, 2)
        #expect(slow.story == ["scroll", "scroll end"])
    }

    @Test func pinchingMultipliesToTheWholeStretch() {
        var hand = Hand()
        hand.land(1, 0, 0)
        hand.land(2, 100, 0)
        hand.stretch(by: 2, over: 0.3)
        hand.lift(1, 2)
        #expect(hand.story == ["pinch", "pinch end"])
        let zoom = hand.events.reduce(1.0) { if case .pinch(let factor, _, _) = $1 { $0 * factor } else { $0 } }
        #expect(zoom > 1.6 && zoom <= 2)
    }

    @Test func aFingerLeftAfterScrollingPointsAgain() {
        var hand = Hand()
        hand.land(1, 0, 0)
        hand.land(2, 60, 0)
        hand.slide(0, 60, over: 0.2)
        hand.lift(2)
        hand.wait(0.2)
        hand.slide(30, 0, over: 0.1)
        hand.lift(1)
        #expect(hand.story == ["scroll", "scroll end", "move"])
    }

    @Test func smartZoomTakesTwoTapsAndDelaysARightClick() {
        var hand = Hand { $0.smartZoom = true }
        func tapTwo(_ hand: inout Hand) {
            hand.land(1, 0, 0)
            hand.land(2, 60, 0)
            hand.wait(0.06)
            hand.lift(1, 2)
        }
        tapTwo(&hand)
        #expect(hand.story == [])
        hand.wait(0.15)
        tapTwo(&hand)
        #expect(hand.story == ["smart zoom"])
        hand.events = []
        hand.wait(0.5)
        tapTwo(&hand)
        hand.wait(0.3)
        #expect(hand.story == ["tap 2"])
        hand.events = []
        tapTwo(&hand)
        hand.wait(0.1)
        hand.land(1, 0, 0)
        hand.slide(50, 0, over: 0.1)
        #expect(hand.story == ["tap 2", "move"])
    }

    // MARK: More fingers

    @Test(arguments: [(-60.0, 5.0, "left"), (60, 5, "right"), (4, -60, "up"), (4, 60, "down")])
    func threeFingersSwipeOnce(_ dx: Double, _ dy: Double, _ direction: String) {
        var hand = Hand()
        hand.land(1, 0, 0)
        hand.wait(0.01)
        hand.land(2, 50, 0)
        hand.slide(dx / 10, dy / 10, over: 0.03)  // Two fingers begin to scroll before the third lands.
        hand.land(3, 100, 0)
        hand.slide(dx, dy, over: 0.2)
        hand.lift(1, 2, 3)
        #expect(hand.story.filter { !$0.hasPrefix("scroll") && $0 != "slide" } == ["swipe \(direction)", "swipe end"])
    }

    @Test func fourFingersGatherSpreadAndSwipe() {
        func four(_ move: (inout Hand) -> Void) -> [String] {
            var hand = Hand()
            for (id, x, y) in [(1, 0.0, 60.0), (2, 40, 0), (3, 90, 0), (4, 130, 50)] { hand.land(id, x, y) }
            move(&hand)
            hand.lift(1, 2, 3, 4)
            return hand.story.filter { $0 != "slide" }
        }
        #expect(four { $0.stretch(by: 0.5, over: 0.2) } == ["gather"])
        #expect(four { $0.stretch(by: 1.6, over: 0.2) } == ["spread"])
        #expect(four { $0.slide(0, -80, over: 0.2) } == ["swipe up", "swipe end"])
    }

    @Test func losingTheTouchesLetsGoOfTheButton() {
        var hand = Hand()
        hand.land(1, 0, 0)
        hand.wait(0.5)
        #expect(hand.reader.cancelled() == [.buttonUp])
        #expect(hand.reader.deadline == nil)
        #expect(hand.reader.fingerCount == 0)
        #expect(hand.reader.cancelled() == [])
    }

    /// Whatever the fingers do, the button is never left down and never released twice.
    @Test func anyMixOfTouchesEndsWithTheButtonUp() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            var hand = Hand { $0.smartZoom = Bool.random(using: &random) }
            var down = Set<Int>()
            for _ in 0..<30 {
                switch Int.random(in: 0..<6, using: &random) {
                case 0, 1:
                    let id = Int.random(in: 1...5, using: &random)
                    if down.insert(id).inserted { hand.land(id, .random(in: 0...300, using: &random), .random(in: 0...150, using: &random)) }
                case 2: if let id = down.randomElement(using: &random) { hand.lift(id); down.remove(id) }
                case 3: if !down.isEmpty { hand.slide(.random(in: -60...60, using: &random), .random(in: -60...60, using: &random), over: 0.05) }
                case 4: if !down.isEmpty { hand.squeeze(to: .random(in: 15...40, using: &random), over: 0.05) }
                default: hand.wait(.random(in: 0...0.5, using: &random))
                }
            }
            for id in down { hand.lift(id) }
            hand.wait(1)
            #expect(hand.reader.deadline == nil)
            var isDown = false
            for event in hand.events {
                if case .buttonDown = event { #expect(!isDown); isDown = true }
                if event == .buttonUp { #expect(isDown); isDown = false }
                if case .tap = event { #expect(!isDown) }
            }
            #expect(!isDown)
        }
    }
}
