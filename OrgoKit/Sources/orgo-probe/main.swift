// Checks the engine against a real computer from a Mac:
//   ORGO_KEY_FILE=<file> orgo-probe list
//   ORGO_KEY_FILE=<file> orgo-probe watch <computer id> <seconds> <out.png>
//   ORGO_KEY_FILE=<file> orgo-probe type <computer id> <text> <out.png>
//   ORGO_KEY_FILE=<file> orgo-probe mouse <computer id> <x> <y> left|right|scroll <out.png>
//   ORGO_KEY_FILE=<file> orgo-probe copy <computer id> <text>      sets the computer's clipboard
//   ORGO_KEY_FILE=<file> orgo-probe lag <computer id>              times key presses until the picture changes
//   ORGO_KEY_FILE=<file> orgo-probe raw <computer id> <step>...    sends steps in order: +ffe3 and -ffe3 press and release a
//                                                                  keysym, 800,400 moves, 800,400:1 also holds buttons, 200ms waits,
//                                                                  copy=text sets the clipboard, size=1280x800 asks for a size,
//                                                                  scroll=9 turns the wheel down 9 notches, scroll=-9 up
//   ORGO_KEY_FILE=<file> orgo-probe keys <computer id> <shortcut>...  presses Mac shortcuts such as ⇧⌘4 as the app does, after
//                                                                  asking which program is in front. type=text types, 200ms waits
//   ORGO_KEY_FILE=<file> orgo-probe front <computer id>            says what kind of program is in front
import Foundation
import ImageIO
import OrgoKit
import UniformTypeIdentifiers

setlinebuf(stdout)  // So a run that is cut short still shows what it saw.
guard let path = ProcessInfo.processInfo.environment["ORGO_KEY_FILE"],
      let key = try? String(contentsOfFile: path, encoding: .utf8) else { fatalError("Set ORGO_KEY_FILE") }
let client = OrgoClient(key: key)
let arguments = CommandLine.arguments.dropFirst().map { String($0) }

func save(_ image: CGImage?, to path: String) {
    guard let image, let out = CGImageDestinationCreateWithURL(URL(filePath: path) as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        return print("no picture")
    }
    CGImageDestinationAddImage(out, image, nil)
    print(CGImageDestinationFinalize(out) ? "saved \(path)" : "could not save")
}

func connect(_ id: String) async throws -> RFBSession {
    let start = ContinuousClock.now
    let password = try await client.screenPassword(id)
    let session = RFBSession(transport: WebSocketTransport(url: OrgoClient.streamURL(computer: id, password: password)), password: password)
    Task {
        do { try await session.run() } catch { print("ended:", error) }
    }
    Task {
        for await event in session.events {
            switch event {
            case .connected(let name, let size): print("connected \(name) \(size.width)x\(size.height) after \(ContinuousClock.now - start)")
            case .resized(let size): print("resized \(size.width)x\(size.height)")
            case .cursor(let cursor): print("cursor \(cursor.size.width)x\(cursor.size.height) hot \(cursor.hotspotX),\(cursor.hotspotY)")
            case .clipboard(let text): print("clipboard: \(text)")
            case .canResize: print("can resize")
            }
        }
    }
    return session
}

switch arguments.first {
case "list":
    for computer in try await client.computers() { print(computer.status, computer.os, computer.workspace, computer.name, separator: " | ") }
case "watch":
    let session = try await connect(arguments[1])
    try await Task.sleep(for: .seconds(Double(arguments[2])!))
    save(session.framebuffer.image(), to: arguments[3])
case "type":
    let session = try await connect(arguments[1])
    try await Task.sleep(for: .seconds(2))
    for character in arguments[2].replacingOccurrences(of: "\\n", with: "\n") {
        session.key(Keysym.of(character), down: true)
        session.key(Keysym.of(character), down: false)
        try await Task.sleep(for: .milliseconds(15))
    }
    try await Task.sleep(for: .seconds(2))
    save(session.framebuffer.image(), to: arguments[3])
case "mouse":
    let session = try await connect(arguments[1])
    let (x, y) = (Int(arguments[2])!, Int(arguments[3])!)
    try await Task.sleep(for: .seconds(2))
    session.pointer(x: x, y: y)
    if arguments[4] == "scroll" {
        for _ in 0..<5 { session.scroll(.wheelDown, x: x, y: y) }
    } else {
        session.pointer(x: x, y: y, buttons: arguments[4] == "right" ? .right : .left)
        session.pointer(x: x, y: y)
    }
    try await Task.sleep(for: .seconds(1.5))
    save(session.framebuffer.image(), to: arguments[5])
case "copy":
    let session = try await connect(arguments[1])
    try await Task.sleep(for: .seconds(2))
    session.setClipboard(arguments[2])
    try await Task.sleep(for: .seconds(20))  // The computer drops the text when we disconnect.
case "lag":
    let session = try await connect(arguments[1])
    try await Task.sleep(for: .seconds(3))
    let size = session.framebuffer.size
    let pixels = UnsafeMutableRawPointer.allocate(byteCount: size.width * size.height * 4, alignment: 16)
    var seen: UInt64 = 0
    func changed() -> Bool { session.framebuffer.copyIfChanged(since: &seen, expected: size, to: pixels, bytesPerRow: size.width * 4) }
    var times: [Double] = []
    for _ in 0..<30 {
        try await Task.sleep(for: .milliseconds(180))
        _ = changed()
        let start = ContinuousClock.now
        session.key(Keysym.of("m"), down: true)
        session.key(Keysym.of("m"), down: false)
        while !changed(), ContinuousClock.now - start < .seconds(1) { try await Task.sleep(for: .milliseconds(1)) }
        times.append((ContinuousClock.now - start) / .milliseconds(1))
    }
    times.sort()
    print("key to picture, ms: median \(Int(times[15])), fastest \(Int(times[0])), slowest \(Int(times[29]))")
case "raw":
    let session = try await connect(arguments[1])
    try await Task.sleep(for: .seconds(1.5))
    var place = (x: 0, y: 0)
    for step in arguments.dropFirst(2) {
        if step.hasSuffix("ms"), let wait = Int(step.dropLast(2)) {
            try await Task.sleep(for: .milliseconds(wait))
        } else if step.hasPrefix("copy=") {
            print("clipboard sent:", session.setClipboard(String(step.dropFirst(5))))
        } else if step.hasPrefix("scroll="), let notches = Int(step.dropFirst(7)) {
            for _ in 0..<abs(notches) { session.scroll(notches > 0 ? .wheelDown : .wheelUp, x: place.x, y: place.y) }
        } else if step.hasPrefix("size=") {
            let side = step.dropFirst(5).split(separator: "x").compactMap { Int($0) }
            session.requestSize(PixelSize(width: side[0], height: side[1]))
        } else if let sign = step.first, "+-".contains(sign), let keysym = UInt32(step.dropFirst(), radix: 16) {
            session.key(keysym, down: sign == "+")
            try await Task.sleep(for: .milliseconds(25))
        } else {
            let parts = step.split(separator: ":"), point = parts[0].split(separator: ",").compactMap { Int($0) }
            place = (point[0], point[1])
            session.pointer(x: place.x, y: place.y, buttons: PointerButtons(rawValue: parts.count > 1 ? UInt8(parts[1])! : 0))
            try await Task.sleep(for: .milliseconds(25))
        }
    }
    try await Task.sleep(for: .seconds(1))
case "front":
    let start = ContinuousClock.now
    print(try await client.frontApp(of: client.computer(arguments[1])), ContinuousClock.now - start)
case "paste":
    try await client.setClipboard(arguments[2], of: client.computer(arguments[1]))
case "keys":
    let computer = try await client.computer(arguments[1])
    let session = try await connect(arguments[1])
    var keys = KeyboardState(os: computer.system!)
    let modifiers: [Character: String] = ["⌃": "control-left", "⌥": "option-left", "⇧": "shift-left", "⌘": "command-left"]
    let names = ["⌫": "delete", "⇥": "tab", "⎋": "esc", "⏎": "return", "␣": "space"]
    func cap(_ id: String) -> KeyCap { KeyboardLayout.rows.joined().first { $0.id == id }! }
    func send(_ strokes: [KeyboardState.Stroke]) { for stroke in strokes { session.key(stroke.keysym, down: stroke.down) } }
    try await Task.sleep(for: .seconds(1))
    for step in arguments.dropFirst(2) {
        if step.hasSuffix("ms"), let wait = Int(step.dropLast(2)) {
            try await Task.sleep(for: .milliseconds(wait))
            continue
        }
        if step.hasPrefix("type=") {
            for character in step.dropFirst(5) {
                session.key(Keysym.of(character), down: true)
                session.key(Keysym.of(character), down: false)
                try await Task.sleep(for: .milliseconds(15))
            }
            continue
        }
        keys.app = try await client.frontApp(of: computer)
        let held = step.prefix { modifiers[$0] != nil }.map { cap(modifiers[$0]!) }
        let key = String(step.dropFirst(held.count))
        let main = cap(names[key] ?? (key.count == 1 ? key.lowercased() : key))
        var sent: [KeyboardState.Stroke] = []
        for modifier in held { sent += keys.press(modifier) }
        sent += keys.press(main)
        sent += keys.release(main)
        send(sent)
        if let screenshot = keys.screenshot { try await client.takeScreenshot(screenshot, on: computer) }
        try await Task.sleep(for: .milliseconds(40))
        for modifier in held.reversed() { send(keys.release(modifier)) }
        print(step, "in", keys.app, "->", sent.filter(\.down).map { String($0.keysym, radix: 16) }.joined(separator: " "))
        try await Task.sleep(for: .milliseconds(250))
    }
    try await Task.sleep(for: .milliseconds(700))
default:
    print("list | watch <id> <seconds> <png> | type <id> <text> <png>")
}
