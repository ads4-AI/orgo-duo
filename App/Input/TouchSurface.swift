import OrgoKit
import UIKit

/// Feeds touches to a `TouchReader`, and passes on what it makes of them.
class TouchSurface: UIView {
    var options: TouchReader.Options {
        get { reader.options }
        set { reader.options = newValue }
    }
    var pressure: Double { reader.pressure }
    var isTouched: Bool { !fingers.isEmpty }
    /// The middle of the fingers down now.
    var centre: CGPoint {
        let points = fingers.keys.map { $0.location(in: self) }, count = CGFloat(max(points.count, 1))
        return CGPoint(x: points.reduce(0) { $0 + $1.x } / count, y: points.reduce(0) { $0 + $1.y } / count)
    }

    private var reader = TouchReader()
    /// The fingers down now, each with the contact size last read.
    private var fingers: [UITouch: (id: Int, radius: Double)] = [:]
    private var nextID = 0
    private var alarm: Task<Void, Never>?
    private var link: CADisplayLink?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("Not used") }

    func handle(_ event: TouchReader.Event) {}
    /// A finger landed. `isFirst` when there was none before.
    func fingerLanded(isFirst: Bool) {}

    /// Three-finger swipes are for the computer here, not for undoing text on the phone.
    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let time = touches.first?.timestamp else { return }
        emit(reader.tick(at: time))
        fingerLanded(isFirst: fingers.isEmpty)
        for touch in touches {
            nextID += 1
            fingers[touch] = (nextID, touch.majorRadius)
        }
        reader.began(touches.map(read), at: time)
        setAlarm()
        if link == nil, options.pressRatio != nil {
            link = CADisplayLink(target: self, selector: #selector(feel))
            link?.add(to: .main, forMode: .common)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let time = touches.first?.timestamp else { return }
        emit(reader.moved(touches.filter { fingers[$0] != nil }.map(read), at: time))
        setAlarm()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let time = touches.first?.timestamp else { return }
        emit(reader.ended(touches.compactMap { fingers.removeValue(forKey: $0)?.id }, at: time))
        setAlarm()
        if fingers.isEmpty { stopFeeling() }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { letGo() }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { letGo() }
    }

    private func letGo() {
        fingers.removeAll()
        emit(reader.cancelled())
        setAlarm()
        stopFeeling()
    }

    private func read(_ touch: UITouch) -> TouchReader.Touch {
        let point = touch.location(in: self), radius = touch.majorRadius
        fingers[touch]?.radius = radius
        return TouchReader.Touch(id: fingers[touch]?.id ?? 0, x: point.x, y: point.y, radius: radius)
    }

    /// A finger that presses without moving may bring no event, so the size of each contact is also looked at every frame.
    @objc private func feel() {
        let changed = fingers.filter { $0.key.majorRadius != $0.value.radius }.map(\.key)
        guard !changed.isEmpty else { return }
        emit(reader.moved(changed.map(read), at: CACurrentMediaTime()))
        setAlarm()
    }

    private func stopFeeling() {
        link?.invalidate()
        link = nil
    }

    private func emit(_ events: [TouchReader.Event]) { events.forEach(handle) }

    /// Some things are decided by time passing with nothing happening, such as a finger held still.
    private func setAlarm() {
        alarm?.cancel()
        guard let deadline = reader.deadline else { return }
        alarm = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(deadline - CACurrentMediaTime(), 0)))
            guard !Task.isCancelled, let self else { return }
            emit(reader.tick(at: max(CACurrentMediaTime(), deadline)))
            setAlarm()
        }
    }
}
