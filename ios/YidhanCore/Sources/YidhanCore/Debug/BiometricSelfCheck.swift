#if DEBUG && os(iOS)
import CryptoKit
import Foundation

/// Debug builds on iOS only: drives the real Keychain item with a made-up key for a
/// made-up user, so the simulator can show enrol, match, no match, a changed biometric
/// set and the install sweep. It never touches a real account's item: the user id is
/// fixed and fake, and the key is random.
public enum BiometricSelfCheck {
    /// Not a real account.
    static let userId = LowercaseUUID("00000000-0000-4000-8000-000000000106")!
    private static let fingerprintKey = "yidhan-debug-biometric-self-check-fingerprint"

    private static let keychain = SystemBiometricKeychain()

    public static func availability() -> String {
        switch keychain.availability() {
        case .available(let kind): "available: \(kind.name)"
        case .noPasscode: "no passcode"
        case .notEnrolled(let kind): "not enrolled: \(kind.name)"
        case .lockedOut(let kind): "locked out: \(kind.name)"
        case .notAvailable: "not available"
        }
    }

    public static func hasBiometricState() -> Bool {
        keychain.biometricState() != nil
    }

    /// Stores a fresh random key. Returns what happened.
    public static func store() -> String {
        let bytes = SymmetricKey(size: SymmetricKeySize(bitCount: 512)).withUnsafeBytes { Array($0) }
        guard let keys = try? MasterKey(bytes: bytes) else { return "store: bad key" }
        defer { keys.wipe() }
        let info = BiometricItemInfo(format: BiometricItemInfo.currentFormat, userId: userId.value, keyCheckVersion: 1, keyCheck: nil, keyCheckIv: nil)
        do {
            try keychain.store(keys, info: info, for: userId)
        } catch {
            return "store: failed \(error)"
        }
        UserDefaults.standard.set(fingerprint(keys), forKey: fingerprintKey)
        return "store: stored"
    }

    /// Whether an item exists, read without a prompt, and its stored version.
    public static func status() -> String {
        guard let info = keychain.info(for: userId) else { return "item: none" }
        return "item: present, keyCheckVersion \(info.keyCheckVersion.map(String.init) ?? "none")"
    }

    /// Shows the prompt and reads the key back.
    public static func read() async -> String {
        switch await keychain.readKey(for: userId, reason: BiometricCopy.promptReason) {
        case .key(let keys, let info):
            defer { keys.wipe() }
            let same = fingerprint(keys) == UserDefaults.standard.string(forKey: fingerprintKey)
            return "read: key returned, \(same ? "same key as stored" : "DIFFERENT KEY"), keyCheckVersion \(info.keyCheckVersion.map(String.init) ?? "none")"
        case .prompt(let result):
            return "read: prompt \(result)"
        case .invalidated:
            return "read: invalidated"
        case .failure(let status):
            return "read: failure \(status)"
        }
    }

    public static func confirm() async -> String {
        "confirm: \(await keychain.confirmUser(reason: BiometricCopy.enrolReason))"
    }

    public static func delete() -> String {
        keychain.delete(for: userId)
        return "delete: done"
    }

    /// Runs the first-launch sweep against a fresh, empty defaults suite, as a new
    /// install would see it.
    @MainActor
    public static func sweepAsIfNewInstall() -> String {
        let suite = "yidhan-debug-biometric-sweep-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else { return "sweep: no suite" }
        defer { defaults.removePersistentDomain(forName: suite) }
        BiometricUnlock(keychain: keychain, defaults: defaults).sweepAfterInstall()
        return "sweep: done"
    }

    private static func fingerprint(_ keys: MasterKey) -> String {
        guard let digest = try? keys.withBytes({ SHA256.hash(data: $0) }) else { return "wiped" }
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}
#endif
