import Foundation

public struct Computer: Identifiable, Hashable, Sendable, Decodable {
    public let id: String
    public let name: String
    public let os: String
    public let status: String
    public internal(set) var workspace = ""

    private enum CodingKeys: String, CodingKey { case id, name, os, status }

    public var isRunning: Bool { status == "running" }
    /// Nil for phones, which have no desktop to show.
    public var system: OperatingSystem? { OperatingSystem(rawValue: os) }
}

public struct OrgoError: LocalizedError, Equatable, Sendable {
    public let status: Int
    public let message: String
    public var errorDescription: String? { message }
}

private struct Failure: Decodable { let error: String? }

/// Follows no redirects: requests carry the API key or a computer's password, and both are meant for Orgo's address only.
final class StayPut: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(nil) }
}

extension URLSessionConfiguration {
    /// Writes nothing to disk. The shared session saves whole requests and answers to a cache file, and here those hold the
    /// API key and the screen password.
    static var secret: URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return configuration
    }
}

/// The parts of Orgo's REST API the app uses.
public struct OrgoClient: Sendable {
    private static let host = "www.orgo.ai"
    private static let longestAnswer = 8 << 20
    private let key: String
    private static let session = URLSession(configuration: .secret, delegate: StayPut(), delegateQueue: nil)

    public init(key: String) { self.key = key.trimmingCharacters(in: .whitespacesAndNewlines) }

    public func computers() async throws -> [Computer] {
        struct Workspace: Decodable {
            let name: String
            let desktops: [Computer]?
        }
        struct Answer: Decodable { let workspaces: [Workspace] }
        let answer: Answer = try await send("GET", "workspaces")
        return answer.workspaces.flatMap { workspace in
            (workspace.desktops ?? []).map { computer in
                var computer = computer
                computer.workspace = workspace.name
                return computer
            }
        }
    }

    public func computer(_ id: String) async throws -> Computer { try await send("GET", "computers/\(id)") }

    /// Brings a sleeping or stopped computer up, and returns once it is running.
    public func wake(_ computer: Computer, timeout: Duration = .seconds(120)) async throws {
        struct Ignored: Decodable {}
        var current = computer
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var asked = false
        while !current.isRunning {
            if !asked, let action = ["suspended": "resume", "stopped": "start", "frozen": "start"][current.status] {
                let _: Ignored = try await send("POST", "computers/\(current.id)/\(action)")
                asked = true
            }
            guard current.status != "error", current.status != "deleted", clock.now < deadline else {
                throw OrgoError(status: 0, message: "\(current.name) didn't start (\(current.status)).")
            }
            try await Task.sleep(for: .seconds(1.5))
            current = try await self.computer(current.id)
        }
    }

    /// The computer's screen password. It gives full control of that computer, so it is read fresh each time and never stored.
    public func screenPassword(_ id: String) async throws -> String {
        struct Answer: Decodable { let password: String }
        let answer: Answer = try await send("GET", "computers/\(id)/vnc-password")
        return answer.password
    }

    /// What kind of program is in front. Asks the computer, which takes about half a second.
    public func frontApp(of computer: Computer) async throws -> AppKind {
        let command = switch computer.system {
        case .linux:
            "export DISPLAY=:99; command -v xdotool xprop >/dev/null || { echo unknown; exit; }; w=$(xdotool getactivewindow 2>/dev/null) && xprop -id $w WM_CLASS | cut -d= -f2"
        case .windows:
            // A window nobody can see, such as this command's own, is only in front when nothing else is.
            """
            Add-Type -Namespace Duo -Name User -MemberDefinition '[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow(); [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h); [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint p); [DllImport("user32.dll")] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);'
            $h = [Duo.User]::GetForegroundWindow()
            if ([Duo.User]::IsWindowVisible($h)) { $p = 0; [void][Duo.User]::GetWindowThreadProcessId($h, [ref]$p); $s = New-Object Text.StringBuilder 200; [void][Duo.User]::GetClassName($h, $s, 200); "$((Get-Process -Id $p).ProcessName) $s" }
            """
        case .mac: "lsappinfo info -only bundleid $(lsappinfo front) | cut -d'\"' -f4"
        case nil: "echo unknown"
        }
        return AppKind(program: try await run(command, on: computer.id).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Puts text on the clipboard with a command, for servers whose own way of doing it takes only Western European letters.
    public func setClipboard(_ text: String, of computer: Computer) async throws {
        guard text.utf8.count <= 64 << 10 else { throw OrgoError(status: 0, message: "That is too much text to paste at once.") }
        // As Base64, the text cannot be read as part of the command, whatever is in it.
        let safe = Data(text.utf8).base64EncodedString()
        let command: String
        switch computer.system {
        case .windows: command = "Set-Clipboard -Value ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('\(safe)')))"
        case .mac: command = "echo '\(safe)' | base64 -D | LC_CTYPE=UTF-8 pbcopy"
        case .linux, nil: throw OrgoError(status: 0, message: "This computer can't take that text.")  // Its server takes any text itself.
        }
        _ = try await run(command, on: computer.id)
    }

    /// Reads the text on the clipboard with a command, for servers that don't tell when something was copied. Nil when there is none.
    public func clipboard(of computer: Computer) async throws -> String? {
        let command: String
        switch computer.system {
        case .windows: command = "$t = Get-Clipboard -Raw; if ($t) { [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($t)) }"
        case .mac: command = "LC_CTYPE=UTF-8 pbpaste | base64"
        case .linux, nil: return nil  // Its server tells.
        }
        let answer = try await run(command, on: computer.id).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty, let data = Data(base64Encoded: answer) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Shows a Mac's applications: the Apps view, or Launchpad before macOS 26.
    public func openApps(on computer: Computer) async throws {
        _ = try await run("open -a Apps 2>/dev/null || open -a Launchpad", on: computer.id)
    }

    /// Takes a picture of the screen, on a Linux computer. Returns at once; the person may still be drawing the frame.
    public func takeScreenshot(_ request: ScreenshotRequest, on computer: Computer) async throws {
        let file = request.copies ? "/tmp/orgo-duo-screenshot.png" : "$HOME/Desktop/Screenshot $(date '+%Y-%m-%d at %H.%M.%S').png"
        let then = request.copies ? " && xclip -selection clipboard -t image/png \"$f\"" : ""
        let area = request.choosesArea ? "-s -f " : ""
        _ = try await run(
            "export DISPLAY=:99 f=\"\(file)\"; mkdir -p \"$HOME/Desktop\"; (timeout 60 scrot -o \(area)\"$f\"\(then)) >/dev/null 2>&1 </dev/null &", on: computer.id)
    }

    private func run(_ command: String, on id: String) async throws -> String {
        struct Order: Encodable { let command: String; let timeout = 10 }
        struct Answer: Decodable { let output: String? }
        let answer: Answer = try await send("POST", "computers/\(id)/bash", body: JSONEncoder().encode(Order(command: command)))
        return answer.output ?? ""
    }

    public static func streamURL(computer id: String, password: String) -> URL {
        var parts = URLComponents()
        parts.scheme = "wss"
        parts.host = host
        parts.path = "/desktops/\(id)/ws/websockify"
        // URLComponents leaves "+" alone, and servers read it as a space.
        parts.queryItems = [URLQueryItem(name: "token", value: password)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url!
    }

    /// Nil when an ID in the path would lead anywhere but to that computer.
    static func url(_ path: String) -> URL? {
        let isPlain = path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy { part in
            !part.isEmpty && part.utf8.allSatisfy { $0 == 0x2D || $0 == 0x5F || (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }
        }
        return isPlain ? URL(string: "https://\(host)/api/\(path)") : nil
    }

    private func send<Answer: Decodable>(_ method: String, _ path: String, body: Data? = nil) async throws -> Answer {
        guard let url = Self.url(path) else { throw OrgoError(status: 0, message: "Orgo sent a computer ID this app can't use.") }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (bytes, response) = try await Self.session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // Part of an answer can come from the computer itself, which could go on forever.
        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            guard data.count <= Self.longestAnswer else { throw OrgoError(status: 0, message: "Orgo sent more than this app expects.") }
        }
        guard (200..<300).contains(status) else {
            let said = (try? JSONDecoder().decode(Failure.self, from: data))?.error
            throw OrgoError(status: status, message: status == 401 ? "Orgo didn't accept that API key." : said ?? "Orgo answered with error \(status).")
        }
        return try JSONDecoder().decode(Answer.self, from: data.isEmpty ? Data("{}".utf8) : data)
    }
}
