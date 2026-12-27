import OrgoKit
import SwiftUI

struct Keyboard: UIViewRepresentable {
    let connection: Connection

    func makeUIView(context: Context) -> KeyboardView {
        let view = KeyboardView()
        view.send = { [weak connection] in connection?.send($0) }
        return view
    }

    func updateUIView(_ view: KeyboardView, context: Context) {}

    static func dismantleUIView(_ view: KeyboardView, coordinator: ()) { view.letGo() }
}

/// A laptop keyboard. One view takes every touch, so fast typing with overlapping presses keeps its order, and a tap in
/// the gap between two keys still counts for the nearest one.
final class KeyboardView: UIView {
    var send: ([KeyboardState.Stroke]) -> Void = { _ in }

    private var state = KeyboardState()
    private let rows = KeyboardLayout.rows.map { row in row.map { KeyCapView($0) } }
    private var active: [UITouch: KeyCapView] = [:]
    private var repeats: [String: Task<Void, Never>] = [:]
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        for key in rows.joined() {
            key.activate = { [weak self, unowned key] in
                self?.press(key)
                self?.release(key)
            }
            addSubview(key)
        }
        refresh()
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let rowHeight = bounds.height / CGFloat(rows.count)
        let gap = min(5, bounds.width / 110)
        for (index, row) in rows.enumerated() {
            let unit = bounds.width / row.reduce(0) { $0 + $1.cap.width }
            var x = 0.0
            for key in row {
                let width = unit * key.cap.width
                key.frame = CGRect(x: x, y: CGFloat(index) * rowHeight, width: width, height: rowHeight).insetBy(dx: gap / 2, dy: gap / 2)
                x += width
            }
        }
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches.sorted(by: { $0.timestamp < $1.timestamp }) {
            guard let key = key(at: touch.location(in: self)), !active.values.contains(key) else { continue }
            active[touch] = key
            press(key)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches { if let key = active.removeValue(forKey: touch) { release(key) } }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { touchesEnded(touches, with: event) }

    private func key(at point: CGPoint) -> KeyCapView? {
        guard bounds.contains(point) else { return nil }
        let row = rows[min(Int(point.y / (bounds.height / CGFloat(rows.count))), rows.count - 1)]
        return row.min { abs($0.distance(toX: point.x)) < abs($1.distance(toX: point.x)) }
    }

    private func press(_ key: KeyCapView) {
        haptic.impactOccurred(intensity: 0.7)
        send(state.press(key.cap))
        key.isDown = true
        refresh()
        guard key.cap.repeats else { return }
        repeats[key.cap.id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(420))
            while !Task.isCancelled, let self {
                send(state.repeated(key.cap))
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
    }

    private func release(_ key: KeyCapView) {
        repeats.removeValue(forKey: key.cap.id)?.cancel()
        send(state.release(key.cap))
        key.isDown = false
        refresh()
    }

    func letGo() {
        repeats.values.forEach { $0.cancel() }
        repeats.removeAll()
        active.values.forEach { $0.isDown = false }
        active.removeAll()
        send(state.releaseAll())
        refresh()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { letGo() }
    }

    private func refresh() { for key in rows.joined() { key.show(state) } }
}

final class KeyCapView: UIView {
    let cap: KeyCap
    var activate: () -> Void = {}
    var isDown = false

    private let label = UILabel()
    private let upper = UILabel()

    init(_ cap: KeyCap) {
        self.cap = cap
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        layer.cornerRadius = 6
        layer.cornerCurve = .continuous
        for text in [label, upper] {
            text.textAlignment = .center
            text.textColor = .white
            text.adjustsFontSizeToFitWidth = true
            text.minimumScaleFactor = 0.6
            addSubview(text)
        }
        label.text = cap.label
        upper.text = cap.shiftedLabel
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        accessibilityLabel = Self.spokenNames[cap.label] ?? cap.label
    }

    required init?(coder: NSCoder) { fatalError("Not used") }

    private static let spokenNames = [
        "": "space", "⌃": "control", "⌥": "option", "⌘": "command", "←": "left arrow", "→": "right arrow", "↑": "up arrow", "↓": "down arrow",
    ]

    override func accessibilityActivate() -> Bool {
        activate()
        return true
    }

    func distance(toX x: CGFloat) -> CGFloat { x < frame.minX ? frame.minX - x : max(x - frame.maxX, 0) }

    override func layoutSubviews() {
        super.layoutSubviews()
        let isWord = cap.label.count > 1
        let size = min(bounds.height * (isWord ? 0.28 : 0.42), isWord ? 13 : 19)
        if cap.shiftedLabel == nil {
            label.font = .systemFont(ofSize: size, weight: isWord ? .medium : .regular)
            label.frame = bounds.insetBy(dx: 3, dy: 0)
        } else {
            upper.font = .systemFont(ofSize: size * 0.78)
            label.font = .systemFont(ofSize: size * 0.88)
            upper.frame = CGRect(x: 0, y: bounds.height * 0.08, width: bounds.width, height: bounds.height * 0.42)
            label.frame = CGRect(x: 0, y: bounds.height * 0.48, width: bounds.width, height: bounds.height * 0.44)
        }
    }

    func show(_ state: KeyboardState) {
        var isOn = false
        switch cap.action {
        case .modifier(let modifier): isOn = state.isOn(modifier)
        case .capsLock: isOn = state.capsLock
        case .character(let plain, let shifted):
            if plain.isLetter {
                label.text = String(state.showsUppercase(plain) ? shifted : plain)
            } else {
                label.alpha = state.showsShifted ? 0.4 : 1
                upper.alpha = state.showsShifted ? 1 : 0.55
            }
        case .key: break
        }
        backgroundColor = isOn ? .white : UIColor(white: isDown ? 0.42 : 0.17, alpha: 1)
        label.textColor = isOn ? .black : .white
        if isOn { accessibilityTraits.insert(.selected) } else { accessibilityTraits.remove(.selected) }
    }
}
