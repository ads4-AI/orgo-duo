import Foundation

/// A saved way into a computer: Orgo's list, or a Mac reached by VNC.
struct ConnectionProfile: Identifiable, Codable, Hashable {
    enum Kind: String, Codable {
        case orgo
        case direct
    }

    var id: UUID
    var name: String
    var kind: Kind
    var host: String
    var port: UInt16
    var username: String

    static let macMiniHost = "adams-mac-mini.tail7fb18e.ts.net"
    static let macMiniPort: UInt16 = 5900

    static func macMini() -> ConnectionProfile {
        ConnectionProfile(id: UUID(), name: "Mac mini (Tailscale)", kind: .direct, host: macMiniHost, port: macMiniPort, username: "")
    }

    static func orgo() -> ConnectionProfile {
        ConnectionProfile(id: UUID(), name: "Orgo", kind: .orgo, host: "", port: 0, username: "")
    }
}

enum ProfileStore {
    private static let key = "connectionProfiles"
    private static let seeded = "seededMacMiniProfile"

    static func load() -> [ConnectionProfile] {
        var profiles: [ConnectionProfile] = []
        if let data = UserDefaults.standard.data(forKey: key), let saved = try? JSONDecoder().decode([ConnectionProfile].self, from: data) {
            profiles = saved
        }
        if !UserDefaults.standard.bool(forKey: seeded) {
            if !profiles.contains(where: { $0.kind == .direct && $0.host == ConnectionProfile.macMiniHost }) {
                profiles.insert(.macMini(), at: 0)
            }
            if !profiles.contains(where: { $0.kind == .orgo }) {
                profiles.append(.orgo())
            }
            save(profiles)
            UserDefaults.standard.set(true, forKey: seeded)
        }
        return profiles
    }

    static func save(_ profiles: [ConnectionProfile]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(profiles), forKey: key)
    }
}
