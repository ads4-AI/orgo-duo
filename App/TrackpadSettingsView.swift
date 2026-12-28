import OrgoKit
import SwiftUI

/// The Trackpad pane of System Settings, for a phone.
struct TrackpadSettingsView: View {
    @Bindable var settings: TrackpadSettings
    let os: OperatingSystem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Press to click", selection: $settings.press) {
                        ForEach(TrackpadSettings.Press.allCases) { Text($0.rawValue.capitalized).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if settings.press != .off {
                        PressPad(settings: settings)
                            .frame(height: 110)
                            .listRowInsets(EdgeInsets())
                    }
                } header: {
                    Text("Press to click")
                } footer: {
                    Text("Your iPhone has no force sensor. It feels how much of your fingertip touches the glass, which grows as you press. If moving the pointer clicks by accident, choose Firm. Tapping always clicks.")
                }
                Section {
                    LabeledContent("Tracking speed") {
                        Slider(value: $settings.speed, in: 0.5...2, step: 0.25) { Text("Tracking speed") } minimumValueLabel: {
                            Image(systemName: "tortoise")
                        } maximumValueLabel: {
                            Image(systemName: "hare")
                        }
                        .frame(maxWidth: 260)
                    }
                    Toggle("Click buttons", isOn: $settings.showsButtons)
                    Toggle("Natural scrolling", isOn: $settings.naturalScrolling)
                    Toggle("Swipe between pages", isOn: $settings.swipesPages)
                    Toggle("Smart zoom", isOn: $settings.smartZoom)
                } footer: {
                    Text("Smart zoom magnifies when you double-tap with two fingers. Right-clicking by tapping then waits a moment for a second tap.")
                }
                Section("Gestures") {
                    ForEach(gestures, id: \.0) { gesture, result in
                        LabeledContent(gesture) { Text(result).multilineTextAlignment(.trailing) }
                    }
                }
            }
            .navigationTitle("Trackpad")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done", role: .close) { dismiss() } }
        }
        .tint(.green)
        // The strip that opens this is small and grey.
        .font(.body)
        .foregroundStyle(.primary)
    }

    private var gestures: [(String, String)] {
        let (up, down, tap, apps) = switch os {
        case .linux: ("Pick a window: keep sliding", "Pick a window of this app", "Middle click", "Applications menu")
        case .windows: ("Task View", "Task View", "Middle click", "Start menu")
        case .mac: ("Mission Control", "Windows of this app", "Look up", "Apps")
        }
        return [
            ("Tap, or press", "Click"),
            ("Press or hold, then slide", "Drag"),
            ("Hold a click button, then slide", settings.showsButtons ? "Drag" : "Off"),
            ("Two fingers: tap, or press", "Right-click"),
            ("Two fingers: slide", os == .mac ? "Scroll up and down" : "Scroll"),
            ("Two fingers: flick sideways", settings.swipesPages ? "Back and forward" : "Off"),
            ("Pinch the trackpad", "Zoom in the app"),
            ("Pinch the screen", "Magnify the screen"),
            ("Three fingers: tap", tap),
            ("Three fingers: swipe up", up),
            ("Three fingers: swipe down", down),
            ("Three fingers: swipe sideways", "Next or previous desktop"),
            ("Four fingers: draw together", apps),
            ("Four fingers: spread apart", "Show the desktop"),
        ]
    }
}

/// A small trackpad that shows how hard it feels a press.
private struct PressPad: UIViewRepresentable {
    let settings: TrackpadSettings

    func makeUIView(context: Context) -> PressPadView { PressPadView(settings: settings) }
    func updateUIView(_ view: PressPadView, context: Context) {}
}

private final class PressPadView: TouchSurface {
    private let settings: TrackpadSettings
    private let label = UILabel()
    private let fill = CALayer()
    private let click = UIImpactFeedbackGenerator(style: .rigid)
    private var link: CADisplayLink?
    private var isPressed = false

    init(settings: TrackpadSettings) {
        self.settings = settings
        super.init(frame: .zero)
        clipsToBounds = true
        layer.addSublayer(fill)
        label.font = .preferredFont(forTextStyle: .callout)
        label.textColor = .secondaryLabel
        label.textAlignment = .center
        addSubview(label)
        isAccessibilityElement = true
        accessibilityLabel = "Try pressing here"
        accessibilityTraits = .allowsDirectInteraction
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate()
        guard window != nil else { return }
        link = CADisplayLink(target: self, selector: #selector(showPressure))
        link?.add(to: .main, forMode: .common)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds
    }

    override func fingerLanded(isFirst: Bool) {
        if isFirst { options = settings.touchOptions }
    }

    /// So that pressing here doesn't scroll the form.
    override func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool { !(recognizer is UIPanGestureRecognizer) }

    override func handle(_ event: TouchReader.Event) {
        switch event {
        case .buttonDown(_, _, by: .press):
            isPressed = true
            click.impactOccurred()
        case .buttonUp where isPressed:
            isPressed = false
            click.impactOccurred(intensity: 0.5)
        default: break
        }
    }

    @objc private func showPressure() {
        let level = isPressed ? 1 : min(pressure, 1)
        label.text = isPressed ? "Click" : "Rest a finger here, then press"
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.backgroundColor = (isPressed ? UIColor.systemGreen : .systemFill).cgColor
        fill.frame = CGRect(x: 0, y: 0, width: bounds.width * level, height: bounds.height)
        CATransaction.commit()
    }
}
