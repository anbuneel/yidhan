import Foundation

// Reading `user_metadata.vault` (`src/lib/vaultMetadata.ts`).
//
// These types are for reading only. A write never encodes one of them back as the
// whole vault: it merges `jsonFields` into the raw object the server returned, so a
// field this build does not know survives.

/// `vault.recoveryWrap`: `K` wrapped under the recovery key.
public struct RecoveryWrapMetadata: Equatable, Sendable {
    public static let schemaVersion = 1

    /// Bound into the AAD. Rises each time a new recovery key replaces the old one.
    public let recoveryVersion: Int
    /// Base64 of `ciphertext || tag`: 80 bytes.
    public let wrappedKey: String
    /// Base64 of the 12-byte IV.
    public let wrapIv: String
    /// ISO 8601 time. May be empty: the web checks only that it is a string.
    public let createdAt: String

    /// What a client finds in `vault.recoveryWrap`.
    public enum Read: Equatable, Sendable {
        case absent
        case valid(RecoveryWrapMetadata)
        /// A newer format. Never replaced, never written over.
        case unsupported
        /// Cannot open anything. Never written over.
        case malformed
    }

    /// Classifies `vault.recoveryWrap` as `readRecoveryWrap` does. Never throws.
    public static func read(_ raw: JSONValue?) -> Read {
        guard let raw, raw != .null else { return .absent }
        guard let candidate = raw.objectValue else { return .malformed }
        guard candidate["version"]?.positiveInteger == schemaVersion else { return .unsupported }
        guard
            let recoveryVersion = candidate["recoveryVersion"]?.positiveInteger,
            let wrappedKey = candidate["wrappedKey"]?.stringValue,
            VaultMetadata.base64ByteCount(wrappedKey) == VaultMetadata.wrappedKeyByteCount,
            let wrapIv = candidate["wrapIv"]?.stringValue,
            VaultMetadata.base64ByteCount(wrapIv) == VaultMetadata.ivByteCount,
            let createdAt = candidate["createdAt"]?.stringValue
        else {
            return .malformed
        }
        return .valid(RecoveryWrapMetadata(recoveryVersion: recoveryVersion, wrappedKey: wrappedKey, wrapIv: wrapIv, createdAt: createdAt))
    }

    /// The whole `recoveryWrap` object, as the web writes a new one.
    var jsonObject: JSONValue {
        .object([
            "version": .integer(RecoveryWrapMetadata.schemaVersion),
            "recoveryVersion": .integer(recoveryVersion),
            "wrappedKey": .string(wrappedKey),
            "wrapIv": .string(wrapIv),
            "createdAt": .string(createdAt),
        ])
    }
}

/// `user_metadata.vault`: `K` wrapped under a KEK from the passphrase.
public struct VaultMetadata: Equatable, Sendable {
    public static let schemaVersion = 1

    static let kekSaltByteCount = 16
    static let ivByteCount = 12
    /// 64 bytes of `K` and the 16-byte tag.
    static let wrappedKeyByteCount = MasterKey.byteCount + 16

    /// Bound into the AAD. Starts at 1 and rises with every passphrase change.
    public let wrapVersion: Int
    public let kekSalt: String
    public let wrappedKey: String
    public let wrapIv: String
    public let keyCheck: String
    public let keyCheckIv: String
    /// A generation counter, not the key-check format. The format is always v2.
    public let keyCheckVersion: Int
    public let migratedAt: String
    /// Present only when a valid recovery wrap is stored.
    public let recoveryWrap: RecoveryWrapMetadata?

    /// What a client finds in `user_metadata.vault`.
    public enum Read: Equatable, Sendable {
        /// Never migrated. Legacy unlock.
        case absent
        case valid(VaultMetadata)
        /// A vault version this build does not know. Use the legacy fields; never write
        /// over it.
        case unsupported
        /// A version-1 vault that is not complete. Use the legacy fields; never write
        /// over it.
        case malformed
    }

    /// Classifies `user_metadata.vault` as `readVaultMetadata` does. Never throws.
    public static func read(_ raw: JSONValue?) -> Read {
        guard let raw, raw != .null else { return .absent }
        guard let candidate = raw.objectValue else { return .malformed }
        guard candidate["version"]?.positiveInteger == schemaVersion else { return .unsupported }
        guard
            let wrapVersion = candidate["wrapVersion"]?.positiveInteger,
            let kekSalt = candidate["kekSalt"]?.stringValue,
            base64ByteCount(kekSalt) == kekSaltByteCount,
            let wrappedKey = candidate["wrappedKey"]?.stringValue,
            base64ByteCount(wrappedKey) == wrappedKeyByteCount,
            let wrapIv = candidate["wrapIv"]?.stringValue,
            base64ByteCount(wrapIv) == ivByteCount,
            let keyCheck = candidate["keyCheck"]?.stringValue,
            base64ByteCount(keyCheck) > 0,
            let keyCheckIv = candidate["keyCheckIv"]?.stringValue,
            base64ByteCount(keyCheckIv) == ivByteCount,
            let keyCheckVersion = candidate["keyCheckVersion"]?.positiveInteger,
            let migratedAt = candidate["migratedAt"]?.stringValue,
            !migratedAt.isEmpty
        else {
            return .malformed
        }

        var recoveryWrap: RecoveryWrapMetadata?
        if case .valid(let wrap) = RecoveryWrapMetadata.read(candidate["recoveryWrap"]) {
            recoveryWrap = wrap
        }
        return .valid(VaultMetadata(
            wrapVersion: wrapVersion,
            kekSalt: kekSalt,
            wrappedKey: wrappedKey,
            wrapIv: wrapIv,
            keyCheck: keyCheck,
            keyCheckIv: keyCheckIv,
            keyCheckVersion: keyCheckVersion,
            migratedAt: migratedAt,
            recoveryWrap: recoveryWrap
        ))
    }

    /// Decoded byte length of a base64 string, or -1 if it is empty or not base64
    /// (`base64ByteLength` on the web).
    static func base64ByteCount(_ value: String) -> Int {
        guard !value.isEmpty, let decoded = Base64.decode(value) else { return -1 }
        return decoded.count
    }

    /// The vault's own fields, **without `recoveryWrap`**. A write merges these into the
    /// raw stored object, or adds a recovery wrap beside them, as the web does. On their
    /// own they are not a vault to store over an existing one.
    var jsonFields: [String: JSONValue] {
        [
            "version": .integer(VaultMetadata.schemaVersion),
            "wrapVersion": .integer(wrapVersion),
            "kekSalt": .string(kekSalt),
            "wrappedKey": .string(wrappedKey),
            "wrapIv": .string(wrapIv),
            "keyCheck": .string(keyCheck),
            "keyCheckIv": .string(keyCheckIv),
            "keyCheckVersion": .integer(keyCheckVersion),
            "migratedAt": .string(migratedAt),
        ]
    }
}

/// The legacy key-check fields of `user_metadata`.
struct LegacyKeyCheckFields: Equatable, Sendable {
    let keyCheck: String
    let keyCheckIv: String
    let format: KeyCheckFormat

    /// The three fields, as the web writes them. The version is a number.
    var jsonFields: [String: JSONValue] {
        [
            "encryption_key_check": .string(keyCheck),
            "encryption_key_check_iv": .string(keyCheckIv),
            "encryption_key_check_version": .integer(format.rawValue),
        ]
    }
}

extension KeyCheckFormat {
    /// `parseKeyCheckVersion` over untyped JSON. Absent or null means v1. The number or
    /// the exact string `1` or `2` means that format. Anything else is nil: the caller
    /// must refuse to unlock.
    public static func ofLegacyKeyCheck(stored: JSONValue?) -> KeyCheckFormat? {
        switch stored {
        case nil, .null?:
            return .v1
        case .integer(let value)?:
            return KeyCheckFormat(rawValue: value)
        case .double(let value)?:
            if value == 1 { return .v1 }
            if value == 2 { return .v2 }
            return nil
        case .string(let value)?:
            if sameStoredString(value, "1") { return .v1 }
            if sameStoredString(value, "2") { return .v2 }
            return nil
        case .bool?, .array?, .object?:
            return nil
        }
    }
}

/// The key check a restore path must verify a held key against (`selectKeyCheck`).
///
/// Every path that brings a key back without the passphrase (a remembered device, Face
/// ID) calls `verifies` before it unlocks, so a key from before a passphrase change on
/// another account state is caught.
public struct StoredKeyCheck: Equatable, Sendable {
    public enum Source: Equatable, Sendable {
        case vault
        case legacy
    }

    public let source: Source
    let keyCheck: String?
    let keyCheckIv: String?
    /// Nil when this build does not know the format: refuse.
    let format: KeyCheckFormat?

    /// A migrated account verifies against the vault's key check, always format v2.
    /// Anything else, a broken vault included, uses the legacy one.
    public static func select(from metadata: [String: JSONValue]) -> StoredKeyCheck {
        if case .valid(let vault) = VaultMetadata.read(metadata["vault"]) {
            return StoredKeyCheck(
                source: .vault,
                keyCheck: vault.keyCheck,
                keyCheckIv: vault.keyCheckIv,
                format: .ofVaultKeyCheck(keyCheckVersion: vault.keyCheckVersion)
            )
        }
        return StoredKeyCheck(
            source: .legacy,
            keyCheck: metadata["encryption_key_check"]?.stringValue,
            keyCheckIv: metadata["encryption_key_check_iv"]?.stringValue,
            format: .ofLegacyKeyCheck(stored: metadata["encryption_key_check_version"])
        )
    }

    /// Whether `keys` are this account's keys. False when the key check is missing, in
    /// an unknown format, or does not open.
    public func verifies(_ keys: MasterKey, userId: LowercaseUUID) -> Bool {
        guard let keyCheck, let keyCheckIv, let format, !keyCheck.isEmpty, !keyCheckIv.isEmpty else { return false }
        return KeyCheck.verify(key: keys.encryptionKey, keyCheck: keyCheck, keyCheckIv: keyCheckIv, userId: userId, format: format)
    }
}
