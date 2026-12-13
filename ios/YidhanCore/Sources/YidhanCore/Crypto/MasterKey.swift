import CryptoKit
import Foundation

/// `K`: the 64 bytes every note in an account is encrypted and hashed with.
///
/// The first 32 bytes are the AES-256-GCM key, the last 32 the HMAC-SHA-256 key. On an
/// account that has not migrated, `K` is what Argon2id derives from the passphrase. On a
/// migrated account it is what the vault wrap opens to.
///
/// The bytes sit in an ordinary `Data` for now. Session 165-3 moves them to memory that
/// is zeroed on lock.
public struct MasterKey: Sendable {
    public static let byteCount = 64

    let bytes: Data

    public enum Failure: Error, Equatable {
        case invalidLength
    }

    init(bytes: Data) throws(Failure) {
        guard bytes.count == MasterKey.byteCount else { throw .invalidLength }
        // A fresh copy, so `bytes` is never a slice with a non-zero start index.
        self.bytes = Data(bytes)
    }

    /// The AES-256-GCM half. Notes and key checks are encrypted under this.
    public var encryptionKey: SymmetricKey {
        SymmetricKey(data: bytes.prefix(32))
    }

    /// The HMAC-SHA-256 half. Content hashes are made with this.
    public var hashKey: SymmetricKey {
        SymmetricKey(data: bytes.suffix(32))
    }
}

/// Derivations from a passphrase (`deriveKeys` in `src/lib/encryption.ts`, `deriveKek`
/// in `src/lib/vaultKey.ts`). Each call runs Argon2id over 64 MiB and takes a noticeable
/// part of a second; call it off the main thread.
public enum KeyDerivation {
    public static let saltByteCount = Argon2id.saltByteCount

    /// The legacy derivation: Argon2id over the passphrase and `encryption_salt`, 64
    /// bytes out, which are `K`.
    public static func legacyMasterKey(passphrase: String, salt: Data) throws -> MasterKey {
        let output = try Argon2id.derive(passphrase: passphrase, salt: salt, outputByteCount: MasterKey.byteCount)
        return try MasterKey(bytes: output)
    }

    /// The key-encryption key: Argon2id over the passphrase and the vault's `kekSalt`,
    /// 32 bytes out. It wraps `K` and encrypts nothing else.
    public static func keyEncryptionKey(passphrase: String, kekSalt: Data) throws -> SymmetricKey {
        let output = try Argon2id.derive(passphrase: passphrase, salt: kekSalt, outputByteCount: AESGCM.keyByteCount)
        return SymmetricKey(data: output)
    }
}
