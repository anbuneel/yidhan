import CryptoKit
import Foundation

/// `wrap(KEK, K)`: the 64-byte `K` under AES-256-GCM, with AAD
/// `vault:<userId>:<wrapVersion>` (`wrapMasterKey` and `unwrapMasterKey` in
/// `src/lib/vaultKey.ts`).
///
/// These are the two primitives only. Reading the vault from account metadata, the
/// unlock procedure with its legacy fallback, the recovery wrap and re-wrapping belong
/// to session 165-2.
public enum VaultWrap {
    public struct Wrapped: Equatable, Sendable {
        /// Base64 of `ciphertext || tag`: 80 bytes.
        public let wrappedKey: String
        /// Base64 of the 12-byte IV.
        public let wrapIv: String
    }

    public enum Failure: Error, Equatable {
        /// `wrapVersion` starts at 1 and only rises.
        case invalidWrapVersion
        /// The wrap did not open: a wrong KEK, user or version, or changed bytes.
        case didNotUnwrap
    }

    /// Wraps `K` with a fresh random IV. Throws `KeyMemoryError.wiped` for a wiped key.
    public static func wrap(
        _ master: MasterKey,
        kek: SymmetricKey,
        userId: LowercaseUUID,
        wrapVersion: Int
    ) throws -> Wrapped {
        try wrap(master, kek: kek, userId: userId, wrapVersion: wrapVersion, iv: AESGCM.randomIV())
    }

    /// Not public: a caller must never choose the IV. Tests and the vector writer do.
    static func wrap(
        _ master: MasterKey,
        kek: SymmetricKey,
        userId: LowercaseUUID,
        wrapVersion: Int,
        iv: Data
    ) throws -> Wrapped {
        guard wrapVersion >= 1 else { throw Failure.invalidWrapVersion }
        let aad = aad(userId: userId, wrapVersion: wrapVersion)
        let sealed = try master.withBytes { try AESGCM.seal($0, key: kek, iv: iv, aad: aad) }
        return Wrapped(wrappedKey: Base64.encode(sealed), wrapIv: Base64.encode(iv))
    }

    /// Opens a wrap. Throws `didNotUnwrap` for every way it can fail, so a caller cannot
    /// tell a wrong passphrase from changed bytes, as on the web.
    public static func unwrap(
        wrappedKey: String,
        wrapIv: String,
        wrapVersion: Int,
        kek: SymmetricKey,
        userId: LowercaseUUID
    ) throws(Failure) -> MasterKey {
        guard
            wrapVersion >= 1,
            let sealed = Base64.decode(wrappedKey),
            let iv = Base64.decode(wrapIv),
            let opened = try? AESGCM.openSecure(sealed, key: kek, iv: iv, aad: aad(userId: userId, wrapVersion: wrapVersion))
        else {
            throw .didNotUnwrap
        }
        guard let master = try? MasterKey(storage: opened) else {
            opened.wipe()
            throw .didNotUnwrap
        }
        return master
    }

    static func aad(userId: LowercaseUUID, wrapVersion: Int) -> Data {
        Data("vault:\(userId.value):\(wrapVersion)".utf8)
    }
}
