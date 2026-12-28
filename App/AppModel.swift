import Foundation
import Observation
import OrgoKit

@Observable
final class AppModel {
    private(set) var connection: Connection?
    private(set) var computers: [Computer] = []
    private(set) var problem: String?
    private(set) var isLoading = false
    private(set) var hasKey: Bool
    private(set) var profiles: [ConnectionProfile]
    let trackpad = TrackpadSettings()

    private var client: OrgoClient?
    private static let lastComputer = "lastComputer"
    private static let lastProfile = "lastProfile"

    init() {
        let key = Keychain.read()
        client = key.map { OrgoClient(key: $0) }
        hasKey = key != nil
        profiles = ProfileStore.load()
    }

    /// Saves the key only once Orgo has accepted it.
    func signIn(key: String) async {
        let candidate = OrgoClient(key: key)
        await load(from: candidate)
        guard problem == nil else { return }
        Keychain.write(key.trimmingCharacters(in: .whitespacesAndNewlines))
        client = candidate
        hasKey = true
    }

    func signOut() {
        leave()
        Keychain.delete()
        UserDefaults.standard.removeObject(forKey: Self.lastComputer)
        client = nil
        computers = []
        problem = nil
        hasKey = false
    }

    func refresh() async {
        if let client { await load(from: client) }
    }

    /// Goes straight back to the computer that was open last.
    func reopenLast() async {
        if let id = UserDefaults.standard.string(forKey: Self.lastProfile),
           let uuid = UUID(uuidString: id),
           let profile = profiles.first(where: { $0.id == uuid }),
           profile.kind == .direct
        {
            open(profile)
            return
        }
        await refresh()
        guard let id = UserDefaults.standard.string(forKey: Self.lastComputer),
              let computer = computers.first(where: { $0.id == id }) else { return }
        open(computer)
    }

    func open(_ computer: Computer) {
        guard let client else { return }
        UserDefaults.standard.set(computer.id, forKey: Self.lastComputer)
        UserDefaults.standard.removeObject(forKey: Self.lastProfile)
        connection = Connection(computer: computer, client: client, trackpad: trackpad)
        connection?.resume()
    }

    func open(_ profile: ConnectionProfile) {
        guard profile.kind == .direct else { return }
        UserDefaults.standard.set(profile.id.uuidString, forKey: Self.lastProfile)
        UserDefaults.standard.removeObject(forKey: Self.lastComputer)
        let password = Keychain.vncPassword(for: profile.id) ?? ""
        connection = Connection(profile: profile, password: password, trackpad: trackpad)
        connection?.resume()
    }

    func leave() {
        connection?.pause()
        connection = nil
        UserDefaults.standard.removeObject(forKey: Self.lastComputer)
        UserDefaults.standard.removeObject(forKey: Self.lastProfile)
    }

    func save(_ profile: ConnectionProfile, password: String?) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        ProfileStore.save(profiles)
        if let password { Keychain.writeVNCPassword(password, for: profile.id) }
    }

    func delete(_ profile: ConnectionProfile) {
        profiles.removeAll { $0.id == profile.id }
        ProfileStore.save(profiles)
        Keychain.deleteVNCPassword(for: profile.id)
    }

    private func load(from client: OrgoClient) async {
        isLoading = true
        defer { isLoading = false }
        do {
            computers = try await client.computers().sorted {
                ($0.system == nil ? 1 : 0, $0.name) < ($1.system == nil ? 1 : 0, $1.name)
            }
            problem = nil
        } catch is CancellationError {
        } catch {
            problem = error.localizedDescription
        }
    }
}
