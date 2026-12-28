import CoreGraphics
import Testing
@testable import OrgoKit

/// Presses key caps, and writes down what the computer would see, such as "ctrl+shift+c".
struct Typist {
    var state: KeyboardState
    private(set) var down: Set<UInt32> = []

    init(_ os: OperatingSystem = .linux, _ app: AppKind = .other) {
        state = KeyboardState(os: os)
        state.app = app
    }

    private static let names: [UInt32: String] = [
        0xFFE3: "ctrl", 0xFFE1: "shift", 0xFFE9: "alt", 0xFFEB: "super", 0xFFE7: "meta", 0xFF50: "home", 0xFF57: "end", 0xFF55: "pgup", 0xFF56: "pgdn",
        0xFF51: "left", 0xFF52: "up", 0xFF53: "right", 0xFF54: "down", 0xFF08: "back", 0xFFFF: "del", 0xFF63: "ins", 0xFF61: "print",
        0xFF0D: "enter", 0xFF09: "tab", 0xFF1B: "esc", 0x20: "space",
    ]
    private static let modifiers: [UInt32] = [0xFFE3, 0xFFE1, 0xFFE9, 0xFFEB, 0xFFE7]

    static func name(_ keysym: UInt32) -> String {
        if let name = names[keysym] { return name }
        if (0xFFBE...0xFFC9).contains(keysym) { return "f\(keysym - 0xFFBD)" }
        return String(Character(Unicode.Scalar(keysym >= 0x0100_0000 ? keysym - 0x0100_0000 : keysym)!))
    }

    @discardableResult mutating func apply(_ strokes: [KeyboardState.Stroke]) -> String {
        var seen: [String] = []
        for stroke in strokes {
            guard stroke.down else {
                #expect(down.remove(stroke.keysym) != nil, "Released \(Self.name(stroke.keysym)), which was not down")
                continue
            }
            if !Self.modifiers.contains(stroke.keysym) || strokes == [.init(stroke.keysym, down: true), .init(stroke.keysym, down: false)] {
                seen.append((Self.modifiers.filter { down.contains($0) && $0 != stroke.keysym } + [stroke.keysym]).map(Self.name).joined(separator: "+"))
            }
            down.insert(stroke.keysym)
        }
        return seen.joined(separator: " ")
    }

    @discardableResult mutating func press(_ id: String) -> String { apply(state.press(KeyboardLayout.cap(id)!)) }
    @discardableResult mutating func release(_ id: String) -> String { apply(state.release(KeyboardLayout.cap(id)!)) }

    mutating func tap(_ id: String, holding others: [String] = []) -> String {
        var seen = [press(id)]
        for other in others { seen.append(tap(other)) }
        seen.append(release(id))
        return seen.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// "⇧⌘3": the modifiers go down, the key is tapped, and they come up again.
    mutating func shortcut(_ text: String) -> String {
        let caps: [Character: String] = ["⌃": "control-left", "⌥": "option-left", "⇧": "shift-left", "⌘": "command-left", "🌐": "function-left"]
        let keys: [String: String] = ["⌫": "delete", "⇥": "tab", "⎋": "esc", "⏎": "return", "␣": "space"]
        let held = text.prefix { caps[$0] != nil && text.count > 1 }.map { caps[$0]! }
        let key = String(text.dropFirst(held.count))
        var seen = held.map { press($0) }
        seen.append(tap(keys[key] ?? (key.count == 1 ? key.lowercased() : key)))
        seen += held.reversed().map { release($0) }
        #expect(down.isEmpty, "\(text) left keys down")
        return seen.filter { !$0.isEmpty }.joined(separator: " ")
    }
}

@Suite struct KeyboardTests {
    @Test func everyRowIsTheSameWidthAndEveryCapIsUnique() {
        for row in KeyboardLayout.rows { #expect(row.reduce(0) { $0 + $1.width } == 14.5) }
        let ids = KeyboardLayout.rows.joined().map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test func everyPrintableASCIICharacterCanBeTyped() {
        var typed = Set<Character>()
        for case .character(let plain, let shifted) in KeyboardLayout.rows.joined().map(\.action) { typed.formUnion([plain, shifted]) }
        let missing = (32...126).map { Character(Unicode.Scalar($0)!) }.filter { !typed.contains($0) }
        #expect(missing.isEmpty)
    }

    @Test func everyCapStaysPutInItsRow() {
        #expect(KeyboardLayout.heights.count == KeyboardLayout.rows.count)
    }

    @Test func heldShiftWrapsEachKey() {
        var keys = Typist()
        #expect(keys.tap("shift-left", holding: ["a", "1"]) == "shift+A shift+!")
        #expect(!keys.state.isOn(.shift))
        #expect(keys.down.isEmpty)
    }

    @Test func tappedCommandAppliesToOneKeyAsControl() {
        var keys = Typist()
        keys.press("command-left")
        keys.release("command-left")
        #expect(keys.down.isEmpty)  // A bare modifier is not sent: alone, it could open a menu.
        #expect(keys.state.isOn(.command))
        #expect(keys.tap("c") == "ctrl+c")
        #expect(!keys.state.isOn(.command))
        #expect(keys.tap("c") == "c")
    }

    @Test func tappingALatchedModifierAgainTurnsItOff() {
        var keys = Typist()
        _ = keys.tap("option-left")
        _ = keys.tap("option-left")
        #expect(!keys.state.isOn(.option))
        #expect(keys.tap("a") == "a")
    }

    @Test func capsLockChangesLettersOnly() {
        var keys = Typist()
        _ = keys.tap("caps")
        #expect(keys.tap("q") == "Q")
        #expect(keys.tap("1") == "1")
        #expect(keys.tap("command-left", holding: ["c"]) == "ctrl+c")
    }

    @Test func overlappingKeysKeepTheirOrder() {
        var keys = Typist()
        #expect(keys.press("t") == "t")
        #expect(keys.press("h") == "h")
        keys.release("t")
        #expect(keys.press("e") == "e")
        keys.release("h")
        keys.release("e")
        #expect(keys.down.isEmpty)
    }

    @Test func releaseAllLeavesNothingDown() {
        var keys = Typist()
        keys.press("shift-left")
        keys.press("command-left")
        keys.press("t")
        #expect(keys.down.count == 3)
        keys.apply(keys.state.releaseAll())
        #expect(keys.down.isEmpty)
        #expect(keys.tap("a") == "a")
    }

    @Test func charactersBeyondLatinUseTheUnicodeRange() {
        #expect(Keysym.of("é") == 0xE9)
        #expect(Keysym.of("€") == 0x20AC)
        #expect(Keysym.of("→") == 0x0100_2192)
        #expect(Keysym.of("\n") == Keysym.enter)
    }
}

@Suite struct TrackpadTests {
    @Test func fastSwipesTravelFurtherThanSlowOnes() {
        var slow = TrackpadPointer(size: PixelSize(width: 1280, height: 910))
        var fast = slow
        slow.move(dx: 10, dy: 0, seconds: 1, scale: 2)
        fast.move(dx: 10, dy: 0, seconds: 0.008, scale: 2)
        #expect(abs(slow.x - 640 - 18) < 0.01)
        #expect(abs(fast.x - 640 - 54) < 0.01)
    }

    @Test func thePointerStaysOnScreen() {
        var pointer = TrackpadPointer(size: PixelSize(width: 100, height: 50))
        pointer.move(dx: 9999, dy: -9999, seconds: 0.01, scale: 1)
        #expect(pointer.pixel == (99, 0))
        pointer.resize(to: PixelSize(width: 50, height: 50))
        #expect(pointer.pixel.x <= 49)
    }

    @Test func scrollingKeepsTheRemainderBetweenSwipes() {
        var pointer = TrackpadPointer(size: PixelSize(width: 100, height: 100))
        #expect(pointer.scroll(dx: 0, dy: 20, scale: 2).isEmpty)
        #expect(pointer.scroll(dx: 0, dy: 20, scale: 2) == [.wheelUp])
        #expect(pointer.scroll(dx: 0, dy: -70, scale: 2) == [.wheelDown, .wheelDown])
        #expect(pointer.scroll(dx: -60, dy: 0, scale: 2) == [.wheelRight, .wheelRight])
    }

    @Test func aMacScrollsByThePixelAndNeverSideways() {
        var pointer = TrackpadPointer(size: PixelSize(width: 1920, height: 1080), os: .mac)
        // Shown at 2 pixels a point, 10 points of finger are 20 pixels of screen, and scrolling runs half as far again.
        let notches = pointer.scroll(dx: 40, dy: 10.01, scale: 2)
        #expect(notches == Array(repeating: .wheelUp, count: 30))
        #expect(pointer.scroll(dx: 0, dy: -5, scale: 0).count < 100)
    }

    @Test func trackingSpeedChangesHowFarTheSameSwipeGoes() {
        var normal = TrackpadPointer(size: PixelSize(width: 1000, height: 1000))
        var quick = normal
        quick.speed = 2
        normal.move(dx: 10, dy: 0, seconds: 1, scale: 1)
        quick.move(dx: 10, dy: 0, seconds: 1, scale: 1)
        #expect(abs((quick.x - 500) - 2 * (normal.x - 500)) < 0.01)
    }
}

struct HeldButtonsTests {
    /// `#expect` can't change a value itself.
    private func release(_ holder: HeldButtons.Holder, _ buttons: inout HeldButtons) -> Bool { buttons.release(by: holder) }

    @Test func aTapDoesNotDropWhatAClickButtonDrags() {
        var buttons = HeldButtons()
        buttons.press(.left, by: .leftButton)
        buttons.press(.left, by: .finger)
        #expect(release(.finger, &buttons) == true)
        #expect(buttons.all == .left && buttons.byButton)
        buttons.press(.right, by: .rightButton)
        #expect(buttons.all == [.left, .right])
        #expect(release(.leftButton, &buttons) == true)
        #expect(buttons.all == .right && !buttons.isEmpty)
        #expect(release(.rightButton, &buttons) == true)
        #expect(buttons.isEmpty && !buttons.byButton && buttons.all == [])
    }

    @Test func lettingGoOfNothingSaysSo() {
        var buttons = HeldButtons()
        #expect(release(.finger, &buttons) == false)
        // ⌃ made the left button a right click. Letting go of it must let go of that.
        buttons.press(.right, by: .leftButton)
        #expect(release(.leftButton, &buttons) == true)
        #expect(buttons.all == [])
    }
}

@Suite struct ViewportTests {
    private func shown(zoom: Double = 1) -> Viewport {
        var view = Viewport()
        view.fit(PixelSize(width: 1000, height: 500), in: CGSize(width: 500, height: 500))
        view.magnify(by: zoom, around: CGPoint(x: 250, y: 250))
        return view
    }

    @Test func fitsAndCentresTheWholeScreen() {
        #expect(shown().frame == CGRect(x: 0, y: 125, width: 500, height: 250))
        #expect(shown().remote(CGPoint(x: 250, y: 250)) == CGPoint(x: 500, y: 250))
    }

    @Test func magnifyingKeepsWhatIsUnderTheFingers() {
        var view = shown()
        let fingers = CGPoint(x: 350, y: 260)
        let before = view.remote(fingers)
        view.magnify(by: 3, around: fingers)
        let after = view.remote(fingers)
        #expect(abs(before.x - after.x) < 0.01 && abs(before.y - after.y) < 0.01)
        #expect(view.zoom == 3)
        // It never leaves the screen, whatever the pinch.
        for factor in [100, 0.0001, .nan, .infinity, -1, 0] {
            view.magnify(by: factor, around: CGPoint(x: 0, y: 0))
            #expect((1...4).contains(view.zoom))
            #expect(view.frame.minX <= 0 && view.frame.maxX >= 500)
        }
    }

    @Test func followsThePointerOnlyWhenItNearsTheEdge() {
        var view = shown(zoom: 2)
        let still = view
        view.follow(CGPoint(x: 600, y: 250))
        #expect(view == still)
        view.follow(CGPoint(x: 990, y: 250))
        #expect(abs(view.frame.maxX - 500) < 0.01)
        view.follow(CGPoint(x: 0, y: 0))
        #expect(abs(view.frame.minX) < 0.01 && abs(view.frame.minY) < 0.01)
    }

    @Test func aNewScreenSizeStartsUnmagnifiedAndNoSpaceIsHarmless() {
        var view = shown(zoom: 3)
        view.fit(PixelSize(width: 800, height: 600), in: CGSize(width: 500, height: 500))
        #expect(view.zoom == 1)
        view.fit(PixelSize(width: 800, height: 600), in: .zero)
        view.magnify(by: 2, around: .zero)
        view.follow(CGPoint(x: 5, y: 5))
        let point = view.remote(CGPoint(x: 3, y: 3))
        #expect(point.x.isFinite && point.y.isFinite)
    }
}
