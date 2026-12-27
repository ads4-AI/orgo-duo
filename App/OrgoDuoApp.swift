import OrgoKit
import SwiftUI

@main
struct OrgoDuoApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var phase

    init() { Self.removeOldCache() }

    var body: some Scene {
        WindowGroup {
            Group {
                if let connection = model.connection {
                    LaptopView(connection: connection, leave: model.leave)
                } else if model.hasKey {
                    ComputersView(model: model)
                } else {
                    KeyEntryView(model: model)
                }
            }
            .preferredColorScheme(.dark)
            .tint(.white)
            // iOS saves a picture of the app for the app switcher. It should not hold the computer's screen.
            .overlay { if phase == .background { Color.black.ignoresSafeArea() } }
        }
        .onChange(of: phase) { _, phase in
            // The stream costs battery and data, and iOS cuts it in the background anyway.
            switch phase {
            case .active: model.connection?.resume()
            case .background: model.connection?.pause()
            default: break
            }
        }
    }

    /// The first builds let iOS write requests to a cache file, API key included. Nothing uses that file now.
    private static func removeOldCache() {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first, let id = Bundle.main.bundleIdentifier else { return }
        for name in ["Cache.db", "Cache.db-wal", "Cache.db-shm", "fsCachedData"] {
            try? FileManager.default.removeItem(at: caches.appending(path: "\(id)/\(name)"))
        }
    }
}
