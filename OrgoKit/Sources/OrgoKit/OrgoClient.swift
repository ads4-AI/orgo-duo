import Foundation

public struct Computer: Identifiable, Hashable, Sendable, Decodable {
    public let id: String
    public let name: String
    public let os: String
    public let status: String
    public internal(set) var workspace = ""

    private enum CodingKeys: String, CodingKey { case id, name, os, status }

    public var isRunning: Bool { status == "running" }
    /// Only Linux is tested so far.
    public var isSupported: Bool { os == "linux" }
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

    private func send<Answer: Decodable>(_ method: String, _ path: String) async throws -> Answer {
        guard let url = Self.url(path) else { throw OrgoError(status: 0, message: "Orgo sent a computer ID this app can't use.") }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.httpMethod = method
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await Self.session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let said = (try? JSONDecoder().decode(Failure.self, from: data))?.error
            throw OrgoError(status: status, message: status == 401 ? "Orgo didn't accept that API key." : said ?? "Orgo answered with error \(status).")
        }
        return try JSONDecoder().decode(Answer.self, from: data.isEmpty ? Data("{}".utf8) : data)
    }
}
