import Foundation
import Supabase
#if os(iOS)
import Security
#endif

/// Where supabase-swift keeps the sign-in, and whether it could be read.
///
/// supabase-swift takes a stored session it cannot read for "nobody is signed in". The
/// Keychain can refuse a read for a while, such as before the first unlock after a restart,
/// and a sign-out deletes the copy of the key records and the Face ID key. So this
/// remembers the last session it read or stored, answers with that when a read fails, and
/// says when a read failed with nothing to answer.
final class SignInStorage: AuthLocalStorage, @unchecked Sendable {
    private let base: any AuthLocalStorage
    /// Asked after a read that threw: whether nothing is stored under the key.
    private let isMissing: @Sendable (String) -> Bool
    private let lock = NSLock()
    private var last: [String: Data] = [:]
    private var unreadable: Set<String> = []

    init(_ base: any AuthLocalStorage, isMissing: @escaping @Sendable (String) -> Bool) {
        self.base = base
        self.isMissing = isMissing
    }

    func isUnreadable(key: String) -> Bool {
        lock.withLock { unreadable.contains(key) }
    }

    func store(key: String, value: Data) throws {
        try base.store(key: key, value: value)
        remember(value, for: key)
    }

    func retrieve(key: String) throws -> Data? {
        do {
            let value = try base.retrieve(key: key)
            remember(value, for: key)
            return value
        } catch {
            if isMissing(key) {
                remember(nil, for: key)
                return nil
            }
            let known = lock.withLock {
                if last[key] == nil { unreadable.insert(key) }
                return last[key]
            }
            guard let known else { throw error }
            return known
        }
    }

    func remove(key: String) throws {
        remember(nil, for: key)
        try base.remove(key: key)
    }

    private func remember(_ value: Data?, for key: String) {
        lock.withLock {
            last[key] = value
            unreadable.remove(key)
        }
    }

    /// `KeychainLocalStorage` throws both for a missing item and for one it could not read,
    /// with an error type of its own. So the Keychain is asked for the item's status.
    static func isMissingInKeychain(service: String) -> @Sendable (String) -> Bool {
        #if os(iOS)
        return { key in
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: key,
                kSecMatchLimit as String: kSecMatchLimitOne,
            ]
            return SecItemCopyMatching(query as CFDictionary, nil) == errSecItemNotFound
        }
        #else
        return { _ in false }
        #endif
    }
}
