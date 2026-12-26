// The real Keychain, for the app only. It is compiled for iOS, never for the Mac that
// runs `swift test`, so no test can read or write the Mac's own Keychain.
#if os(iOS)
import Foundation
import Security

/// The copy of the key records in the Keychain: one generic-password item.
///
/// `kSecAttrAccessibleWhenUnlockedThisDeviceOnly` and never synchronizable: it is not in a
/// backup that opens on another phone, and cannot be read while the phone is locked. It
/// asks for no face or finger, because the passphrase alone opens the notes too.
///
/// Whoever can read it can try passphrases without the server. Argon2id is what slows that
/// (`DECISIONS.md`, 2026-12-26).
struct SystemKeyRecordStorage: KeyRecordStorage {
    static let service = "com.yidhan.app.key-records"

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "records",
        ]
    }

    func load() -> Data? {
        var query = Self.query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    func save(_ data: Data) -> Bool {
        guard delete() else { return false }
        var item = Self.query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrSynchronizable as String] = kCFBooleanFalse
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    func delete() -> Bool {
        let status = SecItemDelete(Self.query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
#endif
