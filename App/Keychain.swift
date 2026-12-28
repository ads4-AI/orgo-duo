import Foundation
import Security

/// Secrets kept on this phone only: not in backups, and not in iCloud.
enum Keychain {
    private static let apiKey: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword, kSecAttrService: "orgo-api-key", kSecAttrAccount: "default",
    ]

    static func read() -> String? { read(apiKey) }

    static func write(_ key: String) { write(key, query: apiKey) }

    static func delete() { SecItemDelete(apiKey as CFDictionary) }

    static func vncPassword(for id: UUID) -> String? { read(vncItem(id)) }

    static func writeVNCPassword(_ password: String, for id: UUID) {
        if password.isEmpty { deleteVNCPassword(for: id) } else { write(password, query: vncItem(id)) }
    }

    static func deleteVNCPassword(for id: UUID) { SecItemDelete(vncItem(id) as CFDictionary) }

    private static func vncItem(_ id: UUID) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "vnc-password", kSecAttrAccount: id.uuidString]
    }

    private static func read(_ item: [CFString: Any]) -> String? {
        var result: CFTypeRef?
        let query = item.merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func write(_ value: String, query: [CFString: Any]) {
        SecItemDelete(query as CFDictionary)
        let values: [CFString: Any] = [
            kSecValueData: Data(value.utf8), kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        SecItemAdd(query.merging(values) { $1 } as CFDictionary, nil)
    }
}
