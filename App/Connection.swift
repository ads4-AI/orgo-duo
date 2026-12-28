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

    let computer: Computer?
    let title: String
    private(set) var state = State.working("Connecting…")
    private(set) var keyboard: KeyboardState
    private(set) var canResize = false
    /// Something to tell the person for a few seconds.
    private(set) var notice: String?
    let trackpad: TrackpadSettings
    let os: OperatingSystem
    let usesOrgo: Bool

    // Read by the display every frame, so kept out of SwiftUI's observation.
    @ObservationIgnored private(set) var session: RFBSession?
    @ObservationIgnored private(set) var pointer: TrackpadPointer
    @ObservationIgnored private(set) var cursor: RemoteCursor?
    @ObservationIgnored private(set) var viewport = Viewport()

    @ObservationIgnored private var buttons = HeldButtons()
    /// Where and when a mouse button last went down.
    @ObservationIgnored private var lastPress: (spot: CGPoint, time: ContinuousClock.Instant)?
    @ObservationIgnored private var isSecondClick = false
    /// How often a click button went down.
    @ObservationIgnored private(set) var buttonPresses = 0
    @ObservationIgnored private let client: OrgoClient?
    @ObservationIgnored private let direct: ConnectionProfile?
    @ObservationIgnored private let directPassword: String
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    // Copying.
    /// When the person last did something that can copy on the computer: ⌘C or ⌘X, or a click, as on a menu's Copy.
    @ObservationIgnored private var mayHaveCopied: ContinuousClock.Instant?
    @ObservationIgnored private var fetchingCopy: Task<Void, Never>?
    /// What the computer's clipboard held when last seen. Mac and Windows computers are asked, so this tells old from new.
    @ObservationIgnored private var knownClipboard: String?

    // The program in front.
    @ObservationIgnored private var focusTask: Task<Void, Never>?
    @ObservationIgnored private var focusChecked = ContinuousClock.now

    // Gestures.
    /// The overview a gesture opened last. The opposite gesture closes it, as on a Mac.
    @ObservationIgnored private var overview: DesktopAction?
    @ObservationIgnored private var slid = 0.0
    @ObservationIgnored private var zoomed = 0.0
    /// Ctrl is down for a pinch: with it, the wheel zooms.
    @ObservationIgnored private var holdsZoom = false
    @ObservationIgnored private var lettingGo: Task<Void, Never>?

    init(computer: Computer, client: OrgoClient, trackpad: TrackpadSettings) {
        self.computer = computer
        self.client = client
        self.direct = nil
        self.directPassword = ""
        self.trackpad = trackpad
        title = computer.name
        os = computer.system ?? .linux
        usesOrgo = true
        keyboard = KeyboardState(os: os)
        pointer = TrackpadPointer(size: PixelSize(width: 1280, height: 720), os: os)
    }

    init(profile: ConnectionProfile, password: String, trackpad: TrackpadSettings) {
        computer = nil
        client = nil
        direct = profile
        directPassword = password
        self.trackpad = trackpad
        title = profile.name
        os = .mac
        usesOrgo = false
        keyboard = KeyboardState(os: .mac)
        pointer = TrackpadPointer(size: PixelSize(width: 1280, height: 720), os: .mac)
    }

    // MARK: Staying connected

    func resume() {
        guard task == nil else { return }
        task = Task { await run() }
    }

    func pause() {
        for running in [task, lettingGo, focusTask, fetchingCopy, noticeTask] { running?.cancel() }
        task = nil
        session = nil
        notice = nil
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
                let session: RFBSession
                if let computer, let client {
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
                    session = RFBSession(transport: WebSocketTransport(url: url), password: password)
                } else if let direct {
                    state = .working(failures == 0 ? "Connecting to \(direct.host)…" : "Reconnecting…")
                    let transport = try await TCPTransport.connect(host: direct.host, port: direct.port)
                    session = RFBSession(transport: transport, password: directPassword, username: direct.username)
                    // run() closes the socket. A cancel between connect and run would otherwise leave it open.
                    do { try Task.checkCancellation() } catch {
                        transport.close()
                        throw error
                    }
                } else {
                    state = .stopped("This connection is missing its computer.")
                    task = nil
                    return
                }
                self.session = session
                canResize = false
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
            pointer.resize(to: size)
            // Nothing is held down on a new connection, whatever was on the last one.
            (buttons, holdsZoom) = (HeldButtons(), false)
            _ = keyboard.releaseAll()
            state = .live
            UIApplication.shared.isIdleTimerDisabled = true
            // A Mac starts listening at the first message, and misses what comes with it. Better this than a click.
            if os == .mac { sendPointer() }
            checkFocus(after: 0, 3)
            noteClipboard()
        case .resized(let size): pointer.resize(to: size)
        case .canResize: canResize = true
        case .cursor(let cursor):
            self.cursor = cursor
        case .clipboard(let text):
            // The computer also announces text that is merely selected, or copied by an agent. That must not replace what
            // is on the phone's clipboard.
            if let mayHaveCopied, mayHaveCopied.duration(to: .now) < .seconds(3) { UIPasteboard.general.string = text }
        }
    }

    private func say(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { notice = nil }
        }
    }

    /// Asks which program is in front, since the same Mac shortcut means different keys in each. A window takes a moment to
    /// open, so this asks more than once. A Mac needs no translation, and is not asked.
    private func checkFocus(after delays: Double...) {
        guard os != .mac, let client, let computer else { return }
        focusTask?.cancel()
        focusTask = Task {
            for delay in delays {
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let app = try? await client.frontApp(of: computer), !Task.isCancelled else { return }
                if keyboard.app != app { keyboard.app = app }
                focusChecked = .now
            }
        }
    }

    // MARK: Pointer

    /// Remote pixels per point of the phone's screen.
    private var pixelsPerPoint: Double { 1 / max(viewport.scale, 0.01) }
    private var pointerSpot: CGPoint { CGPoint(x: pointer.x, y: pointer.y) }

    func movePointer(dx: Double, dy: Double, seconds: Double) {
        pointer.speed = trackpad.speed
        pointer.move(dx: dx, dy: dy, seconds: seconds, scale: pixelsPerPoint)
        viewport.follow(pointerSpot)
        sendPointer()
    }

    func jumpPointer(to point: CGPoint) {
        pointer.jump(toX: point.x, y: point.y)
        viewport.follow(pointerSpot)
        sendPointer()
    }

    /// A click button is held down.
    var holdsButton: Bool { buttons.byButton }

    func press(_ button: PointerButtons, by holder: HeldButtons.Holder = .finger) {
        (overview, mayHaveCopied) = (nil, nil)
        isSecondClick = lastPress.map { $0.time.duration(to: .now) < .milliseconds(500) } ?? false
        lastPress = (pointerSpot, .now)
        if holder != .finger { buttonPresses += 1 }
        lettingGo?.cancel()
        let (strokes, isRightClick) = keyboard.willClick()
        send(strokes)
        buttons.press(isRightClick ? .right : button, by: holder)
        sendPointer()
    }

    func release(by holder: HeldButtons.Holder = .finger) {
        guard buttons.release(by: holder) else { return }
        sendPointer()
        // A click may have been on a menu's Copy. A drag or a double-click only selects.
        if holder != .finger, !isSecondClick, let spot = lastPress?.spot, hypot(pointer.x - spot.x, pointer.y - spot.y) < 5 {
            mayHaveCopied = .now
        }
        guard buttons.isEmpty else { return }
        letGoOfKeys()
        checkFocus(after: 0.25, 1.25)
    }

    func click(_ button: PointerButtons) {
        press(button)
        release()
        mayHaveCopied = .now
    }

    /// Lets go of the keys that were down for a click or a pinch. On Linux, keys overtake the mouse on their way to a program:
    /// without a pause, a ⌘-click arrives as a plain one.
    private func letGoOfKeys() {
        lettingGo?.cancel()
        lettingGo = Task {
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            if holdsZoom { send([.init(Self.control, down: false)]) }
            holdsZoom = false
            send(keyboard.didClick())
        }
    }

    func scroll(dx: Double, dy: Double) {
        let direction = trackpad.naturalScrolling ? 1.0 : -1
        turnWheel(pointer.scroll(dx: dx * direction, dy: dy * direction, scale: pixelsPerPoint))
    }

    func endScroll() { pointer.endScroll() }

    private func turnWheel(_ notches: [PointerButtons]) {
        for notch in notches { session?.scroll(notch, x: pointer.pixel.x, y: pointer.pixel.y, held: buttons.all) }
    }

    private func sendPointer() { session?.pointer(x: pointer.pixel.x, y: pointer.pixel.y, buttons: buttons.all) }

    // MARK: Gestures

    /// Back or forward, where there are pages to turn. Returns whether the flick was used up.
    func turnPage(_ flick: TouchReader.Direction) -> Bool {
        guard trackpad.swipesPages else { return false }
        let action = flick == .right ? DesktopAction.back : .forward
        func hasPages(_ app: AppKind) -> Bool { app == .browser || app == .files }
        if os == .mac {
            Task {
                if let client, let computer, let app = try? await client.frontApp(of: computer), hasPages(app) { perform(action) }
                else if !usesOrgo { perform(action) }
            }
            return true
        }
        guard hasPages(keyboard.app) else { return false }
        perform(action)
        return true
    }

    /// Three or four fingers, as on a MacBook.
    func swipe(_ direction: TouchReader.Direction) {
        slid = 0
        switch direction {
        case .left: perform(.nextDesktop)
        case .right: perform(.previousDesktop)
        case .down where overview == .missionControl: close(.missionControl)
        case .up: open(.missionControl)
        case .down: open(.appWindows)
        }
        checkFocus(after: 0.6, 1.5)
    }

    /// Picks another window while a swipe goes on, on computers whose overview is a window switcher. Returns whether it did.
    func slide(dx: Double) -> Bool {
        slid += dx
        guard abs(slid) >= 40 else { return false }
        let strokes = keyboard.choose(next: slid > 0)
        slid = 0
        send(strokes)
        return !strokes.isEmpty
    }

    func endSwipe() {
        send(keyboard.stopChoosing())
        checkFocus(after: 0.25, 1.25)
    }

    func gather() {
        guard overview != .showDesktop else { return close(.showDesktop) }
        perform(.apps)
        if os == .mac { Task { if let client, let computer { try? await client.openApps(on: computer) } } }
        overview = .apps
    }

    func spread() { overview == .apps ? close(.closeApps) : open(.showDesktop) }

    func lookUp() {
        if os == .mac { perform(.lookUp) } else { click(.middle) }
    }

    /// Zooms in the program under the pointer, one step for each fifth larger or smaller.
    func zoomApp(by factor: Double) {
        zoomed += log(factor)
        lettingGo?.cancel()
        while abs(zoomed) >= 0.18 {
            let isIn = zoomed > 0
            zoomed -= isIn ? 0.18 : -0.18
            if os == .mac {
                perform(isIn ? .zoomIn : .zoomOut)
            } else {
                // Zooms around the pointer in maps and drawings too, which Ctrl and + does not.
                if !holdsZoom { send([.init(Self.control, down: true)]) }
                holdsZoom = true
                turnWheel([isIn ? .wheelUp : .wheelDown])
            }
        }
    }

    func endZoom() {
        zoomed = 0
        letGoOfKeys()
    }

    private func open(_ action: DesktopAction) {
        if let strokes = keyboard.startChoosing(action) {
            send(strokes)
        } else {
            perform(action)
            overview = action
        }
    }

    private func close(_ action: DesktopAction) {
        perform(action)
        overview = nil
    }

    private func perform(_ action: DesktopAction) {
        overview = nil
        send(keyboard.perform(action))
    }

    // MARK: The view on the phone

    func fitView(in space: CGSize, showing size: PixelSize) { viewport.fit(size, in: space) }

    func magnify(by factor: Double, around point: CGPoint) { viewport.magnify(by: factor, around: point) }

    /// Twice as large around the pointer, or back to the whole screen.
    func toggleMagnifier() {
        let factor = viewport.zoom > 1.05 ? 1 / viewport.zoom : 2
        let spot = CGPoint(x: viewport.frame.minX + pointer.x * viewport.scale, y: viewport.frame.minY + pointer.y * viewport.scale)
        Task {
            for _ in 0..<12 {
                viewport.magnify(by: pow(factor, 1.0 / 12), around: spot)
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    /// Gives the computer's screen the shape of the space it is shown in.
    func fitScreen(to space: CGSize) {
        guard space.width > 0, space.height > 0 else { return }
        let width = space.width >= space.height * 1.2 ? 1280.0 : 900.0
        session?.requestSize(PixelSize(width: Int(width), height: Int(width * space.height / space.width / 2) * 2))
    }

    // MARK: Keys

    private static let control: UInt32 = 0xFFE3

    func press(_ cap: KeyCap) {
        if case .modifier(let modifier) = cap.action {
            send(keyboard.press(cap))
            // An agent, or a page that opened by itself, may have changed what is in front.
            if modifier == .command, focusChecked.duration(to: .now) > .seconds(5) { checkFocus(after: 0) }
            return
        }
        let copies = keyboard.copies(cap)
        let isShortcut = keyboard.isOn(.command) || keyboard.isOn(.control) || keyboard.isOn(.option)
        (overview, mayHaveCopied) = (nil, copies ? .now : nil)
        send(keyboard.press(cap))
        if copies, keyboard.isOn(.command) { fetchCopy() }
        if let request = keyboard.screenshot { takeScreenshot(request) }
        if isShortcut || cap.action == .key(Keysym.enter) { checkFocus(after: 0.25, 1.25) }
    }

    func repeatPress(_ cap: KeyCap) { send(keyboard.repeated(cap)) }
    func release(_ cap: KeyCap) { send(keyboard.release(cap)) }
    func releaseKeys() { send(keyboard.releaseAll()) }

    private func send(_ strokes: [KeyboardState.Stroke]) {
        for stroke in strokes { session?.key(stroke.keysym, down: stroke.down) }
    }

    private func takeScreenshot(_ request: ScreenshotRequest) {
        Task {
            guard let client, let computer else { return }
            do {
                try await client.takeScreenshot(request, on: computer)
                say(request.choosesArea ? "Drag over the part to keep" : request.copies ? "Screenshot copied" : "Screenshot saved to the desktop")
            } catch {
                say("No screenshot: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Clipboard

    /// Puts the phone's clipboard on the computer's, then presses ⌘V.
    func paste(_ text: String) {
        guard let session else { return }
        knownClipboard = text
        Task {
            do {
                if session.setClipboard(text) {
                    // The computer fetches the text after it hears there is some: one round trip.
                    try await Task.sleep(for: .milliseconds(350))
                } else if let client, let computer {
                    try await client.setClipboard(text, of: computer)
                } else {
                    say("That text can't go on this Mac's clipboard.")
                    return
                }
                send(keyboard.paste())
            } catch {
                say("Not pasted: \(error.localizedDescription)")
            }
        }
    }

    /// Remembers what was on the computer's clipboard already, so that ⌘C with nothing selected leaves the phone's alone.
    private func noteClipboard() {
        guard os != .linux, knownClipboard == nil, let client, let computer else { return }
        fetchingCopy = Task {
            let text = try? await client.clipboard(of: computer)
            if !Task.isCancelled, knownClipboard == nil { knownClipboard = text }
        }
    }

    /// Mac and Windows computers don't tell when something was copied, so after ⌘C this asks.
    private func fetchCopy() {
        guard os != .linux else { return }
        fetchingCopy?.cancel()
        fetchingCopy = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard let client, let computer else { return }
            guard !Task.isCancelled, let text = try? await client.clipboard(of: computer), !Task.isCancelled, text != knownClipboard else { return }
            knownClipboard = text
            UIPasteboard.general.string = text
        }
    }
}
