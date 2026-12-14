import CryptoKit
import Foundation

/// A note as it is stored: ciphertext, IV, content hash and format version
/// (`EncryptedNote` in `src/lib/encryption.ts`).
public struct EncryptedNote: Equatable, Sendable {
    /// Base64 of `ciphertext || tag`. The `encrypted_payload` column.
    public let ciphertext: String
    /// Base64 of the 12-byte IV. The `encryption_iv` column.
    public let iv: String
    /// Base64 of the HMAC-SHA-256 content hash. The `content_hash` column.
    public let contentHash: String
    /// The `encryption_version` column.
    public let version: Int
}

/// The encryption fields of a stored note row, as read from the server or the local
/// store. Nil and the empty string both mean "not there", as on the web.
public struct StoredNoteFields: Equatable, Sendable {
    /// The plaintext `title` column. Empty on every valid row.
    public var title: String?
    /// The plaintext `content` column. Empty on every valid row.
    public var content: String?
    public var encryptedPayload: String?
    public var encryptionIv: String?
    public var encryptionVersion: Int?
    public var contentHash: String?

    public init(
        title: String? = nil,
        content: String? = nil,
        encryptedPayload: String? = nil,
        encryptionIv: String? = nil,
        encryptionVersion: Int? = nil,
        contentHash: String? = nil
    ) {
        self.title = title
        self.content = content
        self.encryptedPayload = encryptedPayload
        self.encryptionIv = encryptionIv
        self.encryptionVersion = encryptionVersion
        self.contentHash = contentHash
    }
}

/// What reading a stored note gives: its text, or the locked state.
///
/// A locked note has `decryptionFailed` set and an empty title and content. It is shown
/// as a locked card, never opened in the editor, and never saved over: an empty save
/// would destroy ciphertext another device can still read.
public struct ReadNote: Equatable, Sendable {
    public let title: String
    public let content: String
    public let decryptionFailed: Bool

    static func opened(title: String, content: String) -> ReadNote {
        ReadNote(title: title, content: content, decryptionFailed: false)
    }

    /// The only locked value there is: no text at all.
    public static let locked = ReadNote(title: "", content: "", decryptionFailed: true)
}

/// A stored row that is not encrypted, or that still carries text in its plaintext
/// columns. This breaks the launch invariant. It is a data incident, not a locked note:
/// the read must fail for the whole library, and the text must never be shown.
public struct PlaintextNoteError: Error, Equatable, Sendable {
    public let noteId: LowercaseUUID
}

/// Note encryption, decryption and the content hash (`encryptNote`, `decryptNote` and
/// `computeContentHash` in `src/lib/encryption.ts`), and the row read that sits on top
/// of them (`decryptNoteIfNeeded` in `src/services/encryptedNotes.ts`).
public enum NoteCipher {
    /// The only note format there is. A row with any other version reads as locked.
    public static let encryptionVersion = 1

    public enum Failure: Error, Equatable {
        /// The ciphertext did not open, or did not hold a title and content.
        case didNotDecrypt
    }

    /// Encrypts a note with a fresh random IV. The AAD is `<noteId>:<userId>`, so the
    /// ciphertext opens only for that note of that user.
    public static func encrypt(
        _ note: ValidatedNote,
        noteId: LowercaseUUID,
        userId: LowercaseUUID,
        keys: MasterKey
    ) throws -> EncryptedNote {
        try encrypt(note, noteId: noteId, userId: userId, keys: keys, iv: AESGCM.randomIV())
    }

    /// Not public: a caller must never choose the IV. Tests and the vector writer do.
    static func encrypt(
        _ note: ValidatedNote,
        noteId: LowercaseUUID,
        userId: LowercaseUUID,
        keys: MasterKey,
        iv: Data
    ) throws -> EncryptedNote {
        // Both halves are read first, so a wiped key throws before anything is sealed.
        let encryptionKey = try keys.encryptionKey
        let hashKey = try keys.hashKey
        let plaintext = NoteJSON.encode(title: note.title, content: note.content)
        let sealed = try AESGCM.seal(
            plaintext,
            key: encryptionKey,
            iv: iv,
            aad: aad(noteId: noteId.value, userId: userId.value)
        )
        return EncryptedNote(
            ciphertext: Base64.encode(sealed),
            iv: Base64.encode(iv),
            contentHash: contentHash(title: note.title, content: note.content, hashKey: hashKey),
            version: encryptionVersion
        )
    }

    /// Decrypts one note. Throws `didNotDecrypt` for every failure.
    public static func decrypt(
        ciphertext: String,
        iv: String,
        noteId: LowercaseUUID,
        userId: LowercaseUUID,
        key: SymmetricKey
    ) throws(Failure) -> (title: String, content: String) {
        try decrypt(ciphertext: ciphertext, iv: iv, aad: aad(noteId: noteId.value, userId: userId.value), key: key)
    }

    /// Takes the AAD as bytes, so a test can show what a wrong one does.
    static func decrypt(
        ciphertext: String,
        iv: String,
        aad: Data,
        key: SymmetricKey
    ) throws(Failure) -> (title: String, content: String) {
        guard
            let sealed = Base64.decode(ciphertext),
            let ivBytes = Base64.decode(iv),
            let plaintext = try? AESGCM.open(sealed, key: key, iv: ivBytes, aad: aad),
            let note = NoteJSON.decode(plaintext)
        else {
            throw .didNotDecrypt
        }
        return note
    }

    /// Reads a stored row.
    ///
    /// - A row with no encryption fields, or with text in its plaintext columns, throws
    ///   `PlaintextNoteError`. Nothing from it is returned. The plaintext columns are
    ///   checked first, so this holds even when some encryption fields are missing.
    /// - A row with empty plaintext columns that does not open returns
    ///   `ReadNote.locked`: some encryption fields missing, a format version this build
    ///   does not know, a wrong key, changed bytes, or a payload that is not the note
    ///   JSON.
    /// - Otherwise the decrypted title and content.
    public static func read(
        _ fields: StoredNoteFields,
        noteId: LowercaseUUID,
        userId: LowercaseUUID,
        key: SymmetricKey
    ) throws(PlaintextNoteError) -> ReadNote {
        let payload = fields.encryptedPayload ?? ""
        let iv = fields.encryptionIv ?? ""
        let hasPayload = !payload.isEmpty
        let hasIv = !iv.isEmpty
        let hasVersion = fields.encryptionVersion != nil
        let hasHash = !(fields.contentHash ?? "").isEmpty

        if !hasPayload && !hasIv && !hasVersion && !hasHash {
            throw PlaintextNoteError(noteId: noteId)
        }
        // Text in a plaintext column is a data incident whatever else the row holds, so
        // this comes before the half-encrypted case. The web checks in the other order
        // (`decryptNoteIfNeeded`) and would lock such a row; this is stricter.
        if !(fields.title ?? "").isEmpty || !(fields.content ?? "").isEmpty {
            throw PlaintextNoteError(noteId: noteId)
        }
        if !hasPayload || !hasIv || !hasVersion || !hasHash {
            // Half-encrypted, with empty plaintext columns. It is corruption, so it locks.
            return .locked
        }
        guard fields.encryptionVersion == encryptionVersion else {
            // A newer format. Do not guess at it with this format's rules.
            return .locked
        }
        guard let note = try? decrypt(ciphertext: payload, iv: iv, noteId: noteId, userId: userId, key: key) else {
            return .locked
        }
        return .opened(title: note.title, content: note.content)
    }

    /// Decrypts one note under `keys`. A wiped key throws `didNotDecrypt`.
    public static func decrypt(
        ciphertext: String,
        iv: String,
        noteId: LowercaseUUID,
        userId: LowercaseUUID,
        keys: MasterKey
    ) throws(Failure) -> (title: String, content: String) {
        guard let key = try? keys.encryptionKey else { throw .didNotDecrypt }
        let note = try decrypt(ciphertext: ciphertext, iv: iv, noteId: noteId, userId: userId, key: key)
        guard !keys.isWiped else { throw .didNotDecrypt }
        return note
    }

    /// Reads a stored row under `keys`, as `read(_:noteId:userId:key:)`. A wiped key
    /// returns `ReadNote.locked` for an encrypted row; it never decrypts. A plaintext
    /// row still throws `PlaintextNoteError`, wiped key or not.
    public static func read(
        _ fields: StoredNoteFields,
        noteId: LowercaseUUID,
        userId: LowercaseUUID,
        keys: MasterKey
    ) throws(PlaintextNoteError) -> ReadNote {
        // A random key stands in for a wiped one: the plaintext checks still run, and
        // nothing opens under a key no one has.
        let key = (try? keys.encryptionKey) ?? SymmetricKey(size: .bits256)
        let result = try read(fields, noteId: noteId, userId: userId, key: key)
        // Also covers a wipe on another task while this call ran.
        return keys.isWiped ? .locked : result
    }

    /// HMAC-SHA-256 over `JSON.stringify({ title, content })`, as standard base64. The
    /// sync engine compares it to tell whether two copies of a note hold the same text.
    public static func contentHash(title: String, content: String, hashKey: SymmetricKey) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: NoteJSON.encode(title: title, content: content), using: hashKey)
        return Base64.encode(Data(mac))
    }

    static func aad(noteId: String, userId: String) -> Data {
        Data("\(noteId):\(userId)".utf8)
    }
}
