import Testing
@testable import OrgoKit

private func cap(_ id: String) -> KeyCap { KeyboardLayout.rows.joined().first { $0.id == id }! }
private let shift: UInt32 = 0xFFE1
private let control: UInt32 = 0xFFE3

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

    @Test func heldShiftAppliesUntilReleased() {
        var keys = KeyboardState()
        #expect(keys.press(cap("shift-left")) == [.init(shift, down: true)])
        #expect(keys.press(cap("a")) == [.init(65, down: true)])
        #expect(keys.release(cap("a")) == [.init(65, down: false)])
        #expect(keys.press(cap("1")) == [.init(33, down: true)])
        #expect(keys.release(cap("1")) == [.init(33, down: false)])
        #expect(keys.release(cap("shift-left")) == [.init(shift, down: false)])
        #expect(!keys.isOn(.shift))
    }

    @Test func tappedCommandAppliesToOneKeyAsControl() {
        var keys = KeyboardState()
        #expect(keys.press(cap("command-left")) == [.init(control, down: true)])
        #expect(keys.release(cap("command-left")) == [])
        #expect(keys.isOn(.command))
        #expect(keys.press(cap("c")) == [.init(99, down: true)])
        #expect(keys.release(cap("c")) == [.init(99, down: false), .init(control, down: false)])
        #expect(!keys.isOn(.command))
    }

    @Test func tappingALatchedModifierAgainTurnsItOff() {
        var keys = KeyboardState()
        _ = keys.press(cap("option-left"))
        _ = keys.release(cap("option-left"))
        _ = keys.press(cap("option-left"))
        #expect(keys.release(cap("option-left")) == [.init(0xFFE9, down: false)])
        #expect(!keys.isOn(.option))
    }

    @Test func capsLockChangesLettersOnly() {
        var keys = KeyboardState()
        _ = keys.press(cap("caps"))
        #expect(keys.press(cap("q")) == [.init(81, down: true)])
        _ = keys.release(cap("q"))
        #expect(keys.press(cap("1")) == [.init(49, down: true)])
    }

    @Test func releaseAllLeavesNothingDown() {
        var keys = KeyboardState()
        var down: Set<UInt32> = []
        func apply(_ strokes: [KeyboardState.Stroke]) { for s in strokes { if s.down { down.insert(s.keysym) } else { down.remove(s.keysym) } } }
        apply(keys.press(cap("shift-left")))
        apply(keys.press(cap("command-left")))
        apply(keys.press(cap("t")))
        #expect(down.count == 3)
        apply(keys.releaseAll())
        #expect(down.isEmpty)
        #expect(keys.press(cap("a")) == [.init(97, down: true)])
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
        #expect(pointer.scroll(dx: 0, dy: 20).isEmpty)
        #expect(pointer.scroll(dx: 0, dy: 20) == [.wheelUp])
        #expect(pointer.scroll(dx: 0, dy: -70) == [.wheelDown, .wheelDown])
        #expect(pointer.scroll(dx: -60, dy: 0) == [.wheelRight, .wheelRight])
    }
}
