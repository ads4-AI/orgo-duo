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
    let trackpad = TrackpadSettings()

    private var client: OrgoClient?
    private static let lastComputer = "lastComputer"

    init() {
        let key = Keychain.read()
        client = key.map { OrgoClient(key: $0) }
        hasKey = key != nil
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
        await refresh()
        guard let id = UserDefaults.standard.string(forKey: Self.lastComputer),
              let computer = computers.first(where: { $0.id == id }) else { return }
        open(computer)
    }

    func open(_ computer: Computer) {
        guard let client else { return }
        UserDefaults.standard.set(computer.id, forKey: Self.lastComputer)
        connection = Connection(computer: computer, client: client, trackpad: trackpad)
        connection?.resume()
    }

    func leave() {
        connection?.pause()
        connection = nil
        UserDefaults.standard.removeObject(forKey: Self.lastComputer)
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
