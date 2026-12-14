import CryptoKit
import Foundation

/// How a key check was encrypted. This is the **format**, not `vault.keyCheckVersion`.
public enum KeyCheckFormat: Int, Sendable, CaseIterable {
    /// No AAD. Written by early web builds; still stored on some unmigrated accounts.
    case v1 = 1
    /// AAD `yidhan-key-check:<userId>:v2`. Everything written today.
    case v2 = 2

    public static let current: KeyCheckFormat = .v2

    /// The format of `vault.keyCheck`. It is always the current format.
    ///
    /// `vault.keyCheckVersion` is a generation counter that starts at 1 and rises with
    /// every key change. It says nothing about the format. Reading a counter of 1 as
    /// format v1 fails every vault unlock, so the counter is taken here and ignored, to
    /// make the wrong reading hard to write.
    public static func ofVaultKeyCheck(keyCheckVersion _: Int) -> KeyCheckFormat {
        .current
    }

    /// The format named by `encryption_key_check_version` on an account that has not
    /// migrated (`parseKeyCheckVersion` in `src/lib/vaultMetadata.ts`).
    ///
    /// Pass the value as `JSONSerialization` gives it, or nil when the field is absent.
    /// Absent or null means v1. The number or the string `1` or `2` means that format.
    /// Anything else is a format this build does not know: the result is nil and the
    /// caller must refuse to unlock.
    public static func ofLegacyKeyCheck(storedVersion: Any?) -> KeyCheckFormat? {
        guard let storedVersion, !(storedVersion is NSNull) else { return .v1 }
        if let string = storedVersion as? String {
            // Exact strings only, compared by bytes: " 1", "01" and "1.0" are unknown.
            if string.utf8.elementsEqual("1".utf8) { return .v1 }
            if string.utf8.elementsEqual("2".utf8) { return .v2 }
            return nil
        }
        if let number = storedVersion as? NSNumber {
            // JSON `true` arrives as an NSNumber that equals 1. On the web `true === 1`
            // is false, so a boolean is an unknown version.
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return nil }
            let value = number.doubleValue
            if value == 1 { return .v1 }
            if value == 2 { return .v2 }
            return nil
        }
        return nil
    }
}

/// A key check: the sentinel `yidhan-key-check-v1` encrypted under the AES half of `K`
/// (`createKeyCheck` and `verifyKeyCheck` in `src/lib/encryption.ts`). Decrypting it
/// proves a key is the account's key without storing the key or the passphrase.
///
/// It is always under `K`, never under the KEK.
public enum KeyCheck {
    static let sentinel = Data("yidhan-key-check-v1".utf8)

    public struct Sealed: Equatable, Sendable {
        /// Base64 of `ciphertext || tag`.
        public let keyCheck: String
        /// Base64 of the 12-byte IV.
        public let keyCheckIv: String
        /// Always the current format.
        public let format: KeyCheckFormat
    }

    /// Makes a key check in the current format, with a fresh random IV.
    public static func create(key: SymmetricKey, userId: LowercaseUUID) throws -> Sealed {
        try create(key: key, userId: userId, iv: AESGCM.randomIV())
    }

    /// Not public: a caller must never choose the IV. Tests and the vector writer do.
    static func create(key: SymmetricKey, userId: LowercaseUUID, iv: Data) throws -> Sealed {
        let sealed = try AESGCM.seal(sentinel, key: key, iv: iv, aad: aad(userId: userId, format: .current))
        return Sealed(keyCheck: Base64.encode(sealed), keyCheckIv: Base64.encode(iv), format: .current)
    }

    /// Whether `key` opens the key check. False for every failure: a wrong key, a wrong
    /// user, the wrong format, changed bytes, or text that is not base64. Never throws.
    public static func verify(
        key: SymmetricKey,
        keyCheck: String,
        keyCheckIv: String,
        userId: LowercaseUUID,
        format: KeyCheckFormat
    ) -> Bool {
        guard
            let sealed = Base64.decode(keyCheck),
            let iv = Base64.decode(keyCheckIv),
            let opened = try? AESGCM.open(sealed, key: key, iv: iv, aad: aad(userId: userId, format: format))
        else {
            return false
        }
        return opened.elementsEqual(sentinel)
    }

    /// Whether `keys` open the key check, under their AES half. False for a wiped key,
    /// and for every failure `verify(key:…)` answers false to.
    public static func verify(
        keys: MasterKey,
        keyCheck: String,
        keyCheckIv: String,
        userId: LowercaseUUID,
        format: KeyCheckFormat
    ) -> Bool {
        guard let key = try? keys.encryptionKey else { return false }
        return verify(key: key, keyCheck: keyCheck, keyCheckIv: keyCheckIv, userId: userId, format: format)
    }

    /// Makes a key check under `keys`' AES half. Throws `KeyMemoryError.wiped` for a
    /// wiped key.
    public static func create(keys: MasterKey, userId: LowercaseUUID) throws -> Sealed {
        try create(key: keys.encryptionKey, userId: userId)
    }

    static func aad(userId: LowercaseUUID, format: KeyCheckFormat) -> Data {
        switch format {
        case .v1: Data()
        case .v2: Data("yidhan-key-check:\(userId.value):v2".utf8)
        }
    }
}
