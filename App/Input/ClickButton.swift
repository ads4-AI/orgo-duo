import OrgoKit
import SwiftUI

/// One of the two buttons under the trackpad. It stays down for as long as a finger does, so one thumb can hold it while
/// another finger drags.
struct ClickButton: UIViewRepresentable {
    let connection: Connection
    let holder: HeldButtons.Holder

    func makeUIView(context: Context) -> ClickButtonView { ClickButtonView(connection: connection, holder: holder) }
    func updateUIView(_ view: ClickButtonView, context: Context) {}
}

final class ClickButtonView: UIView {
    private let connection: Connection
    private let holder: HeldButtons.Holder
    private var button: PointerButtons { holder == .rightButton ? .right : .left }
    private var fingers: Set<UITouch> = []
    private let haptic = UIImpactFeedbackGenerator(style: .rigid)

    init(connection: Connection, holder: HeldButtons.Holder) {
        (self.connection, self.holder) = (connection, holder)
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = holder == .rightButton ? "Right click" : "Left click"
        show(isDown: false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("Not used") }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let isFirst = fingers.isEmpty
        fingers.formUnion(touches)
        guard isFirst else { return }
        connection.press(button, by: holder)
        haptic.impactOccurred()
        show(isDown: true)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        fingers.subtract(touches)
        if fingers.isEmpty { letGo() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { touchesEnded(touches, with: event) }

    /// Folding or turning the phone can take the button away from under a finger.
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil, !fingers.isEmpty { letGo() }
    }

    override func accessibilityActivate() -> Bool {
        connection.click(button)
        return true
    }

    private func letGo() {
        fingers.removeAll()
        connection.release(by: holder)
        haptic.impactOccurred(intensity: 0.5)
        show(isDown: false)
    }

    private func show(isDown: Bool) { backgroundColor = UIColor(white: isDown ? 0.36 : 0.17, alpha: 1) }
}
