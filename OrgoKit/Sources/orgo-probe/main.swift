// Checks the engine against a real computer from a Mac:
//   ORGO_KEY_FILE=<file> orgo-probe list
//   ORGO_KEY_FILE=<file> orgo-probe watch <computer id> <seconds> <out.png>
//   ORGO_KEY_FILE=<file> orgo-probe type <computer id> <text> <out.png>
//   ORGO_KEY_FILE=<file> orgo-probe mouse <computer id> <x> <y> left|right|scroll <out.png>
//   ORGO_KEY_FILE=<file> orgo-probe copy <computer id> <text>      sets the computer's clipboard
//   ORGO_KEY_FILE=<file> orgo-probe lag <computer id>              times key presses until the picture changes
import Foundation
import ImageIO
import OrgoKit
import UniformTypeIdentifiers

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
default:
    print("list | watch <id> <seconds> <png> | type <id> <text> <png>")
}
