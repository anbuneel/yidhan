import CryptoKit
import Foundation

/// `K`: the 64 bytes every note in an account is encrypted and hashed with.
///
/// The first 32 bytes are the AES-256-GCM key, the last 32 the HMAC-SHA-256 key. On an
/// account that has not migrated, `K` is what Argon2id derives from the passphrase. On a
/// migrated account it is what the vault wrap opens to.
///
/// A reference type over memory this library zeroes (`SecureBytes`). Call `wipe()` on
/// lock and sign-out; `deinit` wipes too. After a wipe the key decrypts nothing, verifies
/// no key check and encrypts nothing: every use throws `KeyMemoryError.wiped` or returns
/// the locked state.
///
/// Every holder that outlives one call keeps its own copy, so wiping one holder never
/// wipes another's key by surprise. The app's unlocked key is the one `wipe()` matters
/// for.
public final class MasterKey: Sendable {
    public static let byteCount = 64

    let storage: SecureBytes

    public enum Failure: Error, Equatable {
        case invalidLength
    }

    /// Copies `bytes`. The caller still owns the source and should wipe it.
    init(bytes: some Collection<UInt8>) throws(Failure) {
        guard bytes.count == MasterKey.byteCount else { throw .invalidLength }
        storage = SecureBytes(copying: bytes)
    }

    /// Takes ownership of `storage`.
    init(storage: SecureBytes) throws(Failure) {
        guard storage.count == MasterKey.byteCount else { throw .invalidLength }
        self.storage = storage
    }

    /// Zeroes the key. Every later use fails closed. Safe to call more than once.
    public func wipe() {
        storage.wipe()
    }

    /// True once `wipe()` has run.
    public var isWiped: Bool { storage.isWiped }

    /// The AES-256-GCM half, as CryptoKit's own copy. Notes and key checks are encrypted
    /// under this. Throws `KeyMemoryError.wiped` after a wipe. Make it inside the call
    /// that uses it and do not keep it.
    public var encryptionKey: SymmetricKey {
        get throws {
            try storage.withBytes { SymmetricKey(data: UnsafeRawBufferPointer(rebasing: $0[0..<32])) }
        }
    }

    /// The HMAC-SHA-256 half. Content hashes are made with this. Throws
    /// `KeyMemoryError.wiped` after a wipe.
    public var hashKey: SymmetricKey {
        get throws {
            try storage.withBytes { SymmetricKey(data: UnsafeRawBufferPointer(rebasing: $0[32..<64])) }
        }
    }

    /// A second key with the same bytes, wiped on its own. For holders that outlive the
    /// call that gave them the key.
    func copy() throws -> MasterKey {
        try MasterKey(storage: storage.copy())
    }

    /// Whether two keys hold the same bytes, in constant time. False when either is
    /// wiped.
    func sameKey(as other: MasterKey) -> Bool {
        storage.constantTimeEquals(other.storage)
    }

    /// Tests and the vector writer only. A `Data` copy of the key that nothing zeroes;
    /// all zeros after a wipe. Library code reads the key through `withBytes` and never
    /// calls this.
    var bytes: Data { Data(storage.rawContentsForTesting()) }

    /// The raw bytes inside `body`. Throws `KeyMemoryError.wiped` after a wipe.
    func withBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) throws -> R {
        try storage.withBytes(body)
    }
}

/// A passphrase as UTF-8 bytes in memory this library zeroes. The public API takes a
/// `String`, because that is what a text field gives. It is converted here once, at the
/// entry point, and every derivation in the call reads these bytes. The `String` itself
/// cannot be zeroed: Swift gives no way to reach its storage, and the text field that
/// made it keeps its own copies.
struct PassphraseBytes: Sendable {
    let storage: SecureBytes?

    /// The exact UTF-8 bytes: no trim and no Unicode normalisation, because hash-wasm
    /// does neither. An empty passphrase has no storage; Argon2id refuses it.
    init(_ passphrase: String) {
        var bytes = Array(passphrase.utf8)
        defer { bytes.wipeInPlace() }
        storage = bytes.isEmpty ? nil : SecureBytes(copying: bytes)
    }

    func wipe() {
        storage?.wipe()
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
        let bytes = PassphraseBytes(passphrase)
        defer { bytes.wipe() }
        return try legacyMasterKey(passphrase: bytes, salt: salt)
    }

    static func legacyMasterKey(passphrase: PassphraseBytes, salt: Data) throws -> MasterKey {
        let output = try Argon2id.derive(passphrase: passphrase, salt: salt, outputByteCount: MasterKey.byteCount)
        return try MasterKey(storage: output)
    }

    /// The key-encryption key: Argon2id over the passphrase and the vault's `kekSalt`,
    /// 32 bytes out. It wraps `K` and encrypts nothing else.
    public static func keyEncryptionKey(passphrase: String, kekSalt: Data) throws -> SymmetricKey {
        let bytes = PassphraseBytes(passphrase)
        defer { bytes.wipe() }
        return try keyEncryptionKey(passphrase: bytes, kekSalt: kekSalt)
    }

    /// The Argon2id output is wiped once CryptoKit holds its copy.
    static func keyEncryptionKey(passphrase: PassphraseBytes, kekSalt: Data) throws -> SymmetricKey {
        let output = try Argon2id.derive(passphrase: passphrase, salt: kekSalt, outputByteCount: AESGCM.keyByteCount)
        defer { output.wipe() }
        return try output.withBytes { SymmetricKey(data: $0) }
    }
}
