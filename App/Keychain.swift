import Foundation
import Security

/// The Orgo API key, kept on this phone only: not in backups, and not in iCloud.
enum Keychain {
    private static let item: [CFString: Any] = [
        kSecClass: kSecClassGenericPassword, kSecAttrService: "orgo-api-key", kSecAttrAccount: "default",
    ]

    static func read() -> String? {
        var result: CFTypeRef?
        let query = item.merging([kSecReturnData: true]) { $1 }
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ key: String) {
        delete()
        let values: [CFString: Any] = [
            kSecValueData: Data(key.utf8), kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        SecItemAdd(item.merging(values) { $1 } as CFDictionary, nil)
    }

    static func delete() { SecItemDelete(item as CFDictionary) }
}
