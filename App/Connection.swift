import Foundation
import Observation
import OrgoKit
import UIKit

/// One open computer: keeps its stream alive, and turns touches into pointer and key messages.
@Observable
final class Connection {
    enum State: Equatable {
        case working(String)
        case live
        /// Stopped until the person taps: it went idle, or trying again cannot help.
        case stopped(String)
    }

    let computer: Computer
    private(set) var state = State.working("Connecting…")
    private(set) var size = PixelSize(width: 1280, height: 720)

    // Read by the display every frame, so kept out of SwiftUI's observation.
    @ObservationIgnored private(set) var session: RFBSession?
    @ObservationIgnored private(set) var pointer = TrackpadPointer(size: PixelSize(width: 1280, height: 720))
    @ObservationIgnored private(set) var cursor: RemoteCursor?
    /// Remote pixels per point, as the screen is shown now. Set by the display.
    @ObservationIgnored var pixelsPerPoint = 2.0

    @ObservationIgnored private var buttons: PointerButtons = []
    @ObservationIgnored private var controlIsDown = false
    /// When the person last did something that can copy on the computer: Ctrl+C or Ctrl+X, or a click, as on a menu's Copy.
    @ObservationIgnored private var mayHaveCopied: ContinuousClock.Instant?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private let client: OrgoClient

    init(computer: Computer, client: OrgoClient) {
        self.computer = computer
        self.client = client
    }

    // MARK: Staying connected

    func resume() {
        guard task == nil else { return }
        task = Task { await run() }
    }

    func pause() {
        task?.cancel()
        task = nil
        session = nil
        state = .working("Connecting…")
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func retry() {
        pause()
        resume()
    }

    private func run() async {
        var failures = 0
        var wasLive = false
        while !Task.isCancelled {
            do {
                state = .working(failures == 0 ? "Connecting…" : "Reconnecting…")
                let current = try await client.computer(computer.id)
                if !current.isRunning {
                    // Someone turned it off while it was in use here. Waking it by itself would undo that.
                    guard !wasLive else {
                        UIApplication.shared.isIdleTimerDisabled = false
                        state = .stopped("\(computer.name) was turned off.")
                        task = nil
                        return
                    }
                    state = .working("Waking \(computer.name)…")
                }
                try await client.wake(current)
                let password = try await client.screenPassword(computer.id)
                try Task.checkCancellation()

                let url = OrgoClient.streamURL(computer: computer.id, password: password)
                let session = RFBSession(transport: WebSocketTransport(url: url), password: password)
                self.session = session
                let events = Task {
                    for await event in session.events {
                        if case .connected = event { (failures, wasLive) = (0, true) }
                        handle(event)
                    }
                }
                defer { events.cancel() }
                try await session.run()
            } catch {
                guard !Task.isCancelled else { return }
                UIApplication.shared.isIdleTimerDisabled = false
                if let message = Self.finalMessage(for: error) {
                    state = .stopped(message)
                    task = nil
                    return
                }
            }
            failures += 1
            if failures > 1 { try? await Task.sleep(for: .seconds(min(pow(2, Double(failures - 2)), 10))) }
        }
    }

    /// What to say when trying again by itself is wrong or pointless. Nil means retry.
    private static func finalMessage(for error: any Error) -> String? {
        switch error {
        case StreamError.closed(let code, _):
            switch code {
            case 4004: "This computer no longer exists."
            case 4005: "This computer is locked. Check your plan on orgo.ai."
            case 4006: "Your API key can't open this computer."
            case 4007: "Orgo wants a second sign-in step. Finish it on orgo.ai."
            case 4008: "Paused after 30 minutes without input."
            case 4011: "You can only view this computer on orgo.ai."
            default: nil
            }
        case StreamError.refused(let reason): reason
        case StreamError.malformed(let detail): "The screen sent something this app can't read. (\(detail))"
        case let error as OrgoError where error.status == 0 || (400..<500).contains(error.status) && error.status != 429: error.message
        default: nil
        }
    }

    private func handle(_ event: RFBSession.Event) {
        switch event {
        case .connected(_, let size):
            self.size = size
            pointer.resize(to: size)
            state = .live
            UIApplication.shared.isIdleTimerDisabled = true
        case .resized(let size):
            self.size = size
            pointer.resize(to: size)
        case .cursor(let cursor):
            self.cursor = cursor
        case .clipboard(let text):
            // The computer also announces text that is merely selected, or copied by an agent. That must not replace what
            // is on the phone's clipboard.
            if let mayHaveCopied, mayHaveCopied.duration(to: .now) < .seconds(3) { UIPasteboard.general.string = text }
        }
    }

    // MARK: Pointer

    func movePointer(dx: Double, dy: Double, seconds: Double) {
        pointer.move(dx: dx, dy: dy, seconds: seconds, scale: pixelsPerPoint)
        sendPointer()
    }

    func jumpPointer(toX x: Double, y: Double) {
        pointer.jump(toX: x, y: y)
        sendPointer()
    }

    func press(_ button: PointerButtons) {
        mayHaveCopied = nil
        buttons.insert(button)
        sendPointer()
    }

    func release(_ button: PointerButtons) {
        buttons.remove(button)
        sendPointer()
    }

    func click(_ button: PointerButtons) {
        press(button)
        release(button)
        mayHaveCopied = .now
    }

    func scroll(dx: Double, dy: Double) {
        for notch in pointer.scroll(dx: dx, dy: dy) {
            session?.scroll(notch, x: pointer.pixel.x, y: pointer.pixel.y, held: buttons)
        }
    }

    func endScroll() { pointer.endScroll() }

    private func sendPointer() { session?.pointer(x: pointer.pixel.x, y: pointer.pixel.y, buttons: buttons) }

    // MARK: Keys

    private static let control: UInt32 = 0xFFE3
    private static let copyKeys = Set("cCxX".map { Keysym.of($0) })

    func send(_ strokes: [KeyboardState.Stroke]) {
        for stroke in strokes {
            session?.key(stroke.keysym, down: stroke.down)
            if stroke.keysym == Self.control {
                controlIsDown = stroke.down
            } else if stroke.down {
                mayHaveCopied = controlIsDown && Self.copyKeys.contains(stroke.keysym) ? .now : nil
            }
        }
    }

    /// Puts the phone's clipboard on the computer's, then presses Ctrl+V.
    func paste(_ text: String) {
        guard let session else { return }
        session.setClipboard(text)
        Task {
            // The computer fetches the text after it hears there is some: one round trip.
            try? await Task.sleep(for: .milliseconds(350))
            send([.init(Self.control, down: true), .init(Keysym.of("v"), down: true), .init(Keysym.of("v"), down: false), .init(Self.control, down: false)])
        }
    }

    /// Gives the computer's screen the shape of the space it is shown in.
    func fitScreen(to space: CGSize) {
        guard space.width > 0, space.height > 0 else { return }
        let width = space.width >= space.height * 1.2 ? 1280.0 : 900.0
        session?.requestSize(PixelSize(width: Int(width), height: Int(width * space.height / space.width / 2) * 2))
    }
}
