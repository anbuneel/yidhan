import CryptoKit
import Foundation

/// AES-256-GCM in the contract's wire format: `ciphertext || 16-byte tag` in one field,
/// the 12-byte IV in another.
///
/// CryptoKit's `SealedBox.combined` puts the nonce in front, and `.ciphertext` leaves the
/// tag off. Neither is what the web stores, so nothing outside this file touches a
/// `SealedBox`.
enum AESGCM {
    static let keyByteCount = 32
    static let ivByteCount = 12
    static let tagByteCount = 16

    enum Failure: Error, Equatable {
        /// The key is not 256 bits.
        case invalidKeyLength
        /// The IV is not 12 bytes.
        case invalidIVLength
        /// The ciphertext is shorter than a tag.
        case ciphertextTooShort
        /// The tag did not verify: wrong key, wrong AAD, or changed bytes.
        case authenticationFailed
    }

    /// A fresh random 12-byte IV.
    static func randomIV() -> Data {
        Data(AES.GCM.Nonce())
    }

    /// Encrypts and returns `ciphertext || tag`.
    static func seal(_ plaintext: some DataProtocol, key: SymmetricKey, iv: Data, aad: Data) throws(Failure) -> Data {
        guard key.bitCount == keyByteCount * 8 else { throw .invalidKeyLength }
        guard iv.count == ivByteCount, let nonce = try? AES.GCM.Nonce(data: iv) else {
            throw .invalidIVLength
        }
        guard let box = try? AES.GCM.seal(plaintext, using: key, nonce: nonce, authenticating: aad) else {
            throw .authenticationFailed
        }
        return box.ciphertext + box.tag
    }

    /// Opens `ciphertext || tag`. The last 16 bytes are the tag.
    static func open(_ sealed: Data, key: SymmetricKey, iv: Data, aad: Data) throws(Failure) -> Data {
        guard key.bitCount == keyByteCount * 8 else { throw .invalidKeyLength }
        guard iv.count == ivByteCount, let nonce = try? AES.GCM.Nonce(data: iv) else {
            throw .invalidIVLength
        }
        guard sealed.count >= tagByteCount else { throw .ciphertextTooShort }
        let ciphertext = sealed.prefix(sealed.count - tagByteCount)
        let tag = sealed.suffix(tagByteCount)
        guard
            let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: ciphertext, tag: tag),
            let plaintext = try? AES.GCM.open(box, using: key, authenticating: aad)
        else {
            throw .authenticationFailed
        }
        return plaintext
    }

    /// Opens `ciphertext || tag` into key memory this library zeroes. CryptoKit returns
    /// the plaintext as `Data`; it is copied in and then zeroed in place.
    static func openSecure(_ sealed: Data, key: SymmetricKey, iv: Data, aad: Data) throws(Failure) -> SecureBytes {
        var plaintext = try open(sealed, key: key, iv: iv, aad: aad)
        defer { plaintext.wipeInPlace() }
        guard !plaintext.isEmpty else { throw .authenticationFailed }
        return SecureBytes(copying: plaintext)
    }
}
