import CryptoKit
import Foundation
import Testing
@testable import YidhanCore

/// Where the crypto core must refuse. Each test is a way a plausible build could read
/// data it should not, or lose data it could read.
@Suite("Crypto core: where it should not fire")
struct ShouldNotFireTests {
    let web = Fixtures.web

    // MARK: AAD

    @Test func noteDoesNotDecryptUnderAnotherNoteId() throws {
        let note = web.notes.note(named: "plain")
        let key = try web.notes.masterKey.encryptionKey
        let otherNote = uuid("f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0002")

        _ = try NoteCipher.decrypt(ciphertext: note.ciphertext, iv: note.iv, noteId: uuid(note.noteId), userId: uuid(note.userId), key: key)
        #expect(throws: NoteCipher.Failure.didNotDecrypt) {
            try NoteCipher.decrypt(ciphertext: note.ciphertext, iv: note.iv, noteId: otherNote, userId: uuid(note.userId), key: key)
        }
        #expect(try NoteCipher.read(note.fields, noteId: otherNote, userId: uuid(note.userId), key: key) == .locked)
    }

    @Test func noteDoesNotDecryptUnderAnotherUserId() throws {
        let note = web.notes.note(named: "plain")
        let key = try web.notes.masterKey.encryptionKey
        let otherUser = uuid("0a0b0c0d-1111-4222-8333-44445555ffff")

        #expect(throws: NoteCipher.Failure.didNotDecrypt) {
            try NoteCipher.decrypt(ciphertext: note.ciphertext, iv: note.iv, noteId: uuid(note.noteId), userId: otherUser, key: key)
        }
        // The two ids the wrong way round.
        #expect(throws: NoteCipher.Failure.didNotDecrypt) {
            try NoteCipher.decrypt(ciphertext: note.ciphertext, iv: note.iv, noteId: uuid(note.userId), userId: uuid(note.noteId), key: key)
        }
        #expect(try NoteCipher.read(note.fields, noteId: uuid(note.noteId), userId: otherUser, key: key) == .locked)
    }

    @Test func uppercaseUUIDInAnAADFailsTheVectors() throws {
        let note = web.notes.note(named: "plain")
        let key = try web.notes.masterKey.encryptionKey

        // What `UUID.uuidString` gives: uppercase. Used as it is, the web's note does not open.
        let noteUUID = try #require(UUID(uuidString: note.noteId))
        let userUUID = try #require(UUID(uuidString: note.userId))
        #expect(noteUUID.uuidString != note.noteId)
        #expect(throws: NoteCipher.Failure.didNotDecrypt) {
            try NoteCipher.decrypt(
                ciphertext: note.ciphertext,
                iv: note.iv,
                aad: NoteCipher.aad(noteId: noteUUID.uuidString, userId: userUUID.uuidString),
                key: key
            )
        }
        // One id uppercase is enough.
        #expect(throws: NoteCipher.Failure.didNotDecrypt) {
            try NoteCipher.decrypt(
                ciphertext: note.ciphertext,
                iv: note.iv,
                aad: NoteCipher.aad(noteId: note.noteId, userId: userUUID.uuidString),
                key: key
            )
        }

        // The public functions take `LowercaseUUID`, which lowercases whatever it is given.
        let mixedCase = "F0e1D2c3-AAAA-4bbb-8CCC-ddddEEEE0001"
        #expect(sameBytes(LowercaseUUID(noteUUID).value, note.noteId))
        #expect(sameBytes(try #require(LowercaseUUID(mixedCase)).value, note.noteId))
        #expect(sameBytes(try #require(LowercaseUUID(note.noteId.uppercased())).value, note.noteId))
        let opened = try NoteCipher.decrypt(
            ciphertext: note.ciphertext,
            iv: note.iv,
            noteId: try #require(LowercaseUUID(mixedCase)),
            userId: LowercaseUUID(userUUID),
            key: key
        )
        #expect(sameBytes(opened.title, note.title))

        // The same holds for the key check and the vault wrap.
        let check = try #require(web.keyChecks.sealed.first { $0.format == 2 })
        let checkKey = SymmetricKey(data: unhex(check.encryptionKeyHex))
        let uppercaseAAD = Data("yidhan-key-check:\(check.userId.uppercased()):v2".utf8)
        #expect((try? AESGCM.open(try #require(Base64.decode(check.keyCheck)), key: checkKey, iv: try #require(Base64.decode(check.keyCheckIv)), aad: uppercaseAAD)) == nil)
        #expect(KeyCheck.verify(key: checkKey, keyCheck: check.keyCheck, keyCheckIv: check.keyCheckIv, userId: uuid(check.userId.uppercased()), format: .v2))

        let wrap = try #require(web.keys.vaultWrap.first)
        let kek = SymmetricKey(data: unhex(wrap.kekHex))
        let uppercaseWrapAAD = Data("vault:\(wrap.userId.uppercased()):\(wrap.wrapVersion)".utf8)
        #expect((try? AESGCM.open(try #require(Base64.decode(wrap.wrappedKey)), key: kek, iv: try #require(Base64.decode(wrap.wrapIv)), aad: uppercaseWrapAAD)) == nil)
    }

    @Test func lowercaseUUIDRefusesWhatIsNotAUUID() {
        for text in ["", "not-a-uuid", "f0e1d2c3aaaa4bbb8cccddddeeee0001", "{f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0001}",
                     " f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0001", "f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0001\n", "f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee000g"] {
            #expect(LowercaseUUID(text) == nil, "\(text)")
        }
    }

    // MARK: Plaintext and locked notes

    @Test func plaintextPayloadIsRejectedNeverShown() throws {
        let key = try web.notes.masterKey.encryptionKey
        let note = web.notes.note(named: "plain")
        let noteId = uuid(note.noteId)
        let userId = uuid(note.userId)

        // A row with no encryption fields at all.
        let bare = StoredNoteFields(title: "A plaintext title", content: "<p>plaintext</p>")
        #expect(throws: PlaintextNoteError(noteId: noteId)) { try NoteCipher.read(bare, noteId: noteId, userId: userId, key: key) }

        // The same with empty strings where the web's columns are empty, not null.
        let empty = StoredNoteFields(title: "", content: "", encryptedPayload: "", encryptionIv: "", encryptionVersion: nil, contentHash: "")
        #expect(throws: PlaintextNoteError(noteId: noteId)) { try NoteCipher.read(empty, noteId: noteId, userId: userId, key: key) }
        #expect(throws: PlaintextNoteError(noteId: noteId)) { try NoteCipher.read(StoredNoteFields(), noteId: noteId, userId: userId, key: key) }

        // A row that decrypts, but still carries text in a plaintext column.
        var withTitle = note.fields
        withTitle.title = "leaked"
        #expect(throws: PlaintextNoteError(noteId: noteId)) { try NoteCipher.read(withTitle, noteId: noteId, userId: userId, key: key) }
        var withContent = note.fields
        withContent.content = "<p>leaked</p>"
        #expect(throws: PlaintextNoteError(noteId: noteId)) { try NoteCipher.read(withContent, noteId: noteId, userId: userId, key: key) }

        // A payload that is the note JSON in the clear, not ciphertext: locked, no text out.
        var clearPayload = note.fields
        clearPayload.encryptedPayload = Base64.encode(NoteJSON.encode(title: "clear title", content: "<p>clear</p>"))
        #expect((try? NoteCipher.read(clearPayload, noteId: noteId, userId: userId, key: key)) == .locked)
        clearPayload.encryptedPayload = #"{"title":"clear title","content":"<p>clear</p>"}"#
        #expect((try? NoteCipher.read(clearPayload, noteId: noteId, userId: userId, key: key)) == .locked)
    }

    @Test func plaintextWithIncompleteEncryptionFieldsIsRejectedNotLocked() throws {
        let key = try web.notes.masterKey.encryptionKey
        let note = web.notes.note(named: "plain")
        let noteId = uuid(note.noteId)
        let userId = uuid(note.userId)

        // Text in a plaintext column and one or more encryption fields missing. Missing
        // fields alone would lock the note; the text makes it a plaintext row.
        let removals: [(String, (inout StoredNoteFields) -> Void)] = [
            ("no payload", { $0.encryptedPayload = nil }),
            ("empty payload", { $0.encryptedPayload = "" }),
            ("no iv", { $0.encryptionIv = nil }),
            ("no version", { $0.encryptionVersion = nil }),
            ("no hash", { $0.contentHash = nil }),
            ("empty hash", { $0.contentHash = "" }),
            ("only a version", { $0.encryptedPayload = nil; $0.encryptionIv = nil; $0.contentHash = nil }),
            ("only a payload", { $0.encryptionIv = nil; $0.encryptionVersion = nil; $0.contentHash = nil }),
        ]
        let leaks: [(String, (inout StoredNoteFields) -> Void)] = [
            ("title", { $0.title = "leaked" }),
            ("content", { $0.content = "<p>leaked</p>" }),
            ("both", { $0.title = "leaked"; $0.content = "<p>leaked</p>" }),
        ]
        for (removed, remove) in removals {
            for (leaked, leak) in leaks {
                var fields = note.fields
                remove(&fields)
                leak(&fields)
                #expect(throws: PlaintextNoteError(noteId: noteId), "\(removed), plaintext \(leaked)") {
                    try NoteCipher.read(fields, noteId: noteId, userId: userId, key: key)
                }
            }
        }

        // The same for a format version this build does not know, and for a wrong key.
        var newerFormat = note.fields
        newerFormat.encryptionVersion = 2
        newerFormat.title = "leaked"
        #expect(throws: PlaintextNoteError(noteId: noteId)) { try NoteCipher.read(newerFormat, noteId: noteId, userId: userId, key: key) }
        var wrongKey = note.fields
        wrongKey.content = "<p>leaked</p>"
        #expect(throws: PlaintextNoteError(noteId: noteId)) {
            try NoteCipher.read(wrongKey, noteId: noteId, userId: userId, key: SymmetricKey(data: Data(repeating: 7, count: 32)))
        }
    }

    @Test func halfEncryptedRowWithEmptyPlaintextColumnsStillLocks() throws {
        let key = try web.notes.masterKey.encryptionKey
        let note = web.notes.note(named: "plain")
        let removals: [(String, (inout StoredNoteFields) -> Void)] = [
            ("no payload", { $0.encryptedPayload = nil }),
            ("empty payload", { $0.encryptedPayload = "" }),
            ("no iv", { $0.encryptionIv = nil }),
            ("empty iv", { $0.encryptionIv = "" }),
            ("no version", { $0.encryptionVersion = nil }),
            ("no hash", { $0.contentHash = nil }),
            ("empty hash", { $0.contentHash = "" }),
            ("only a version", { $0.encryptedPayload = nil; $0.encryptionIv = nil; $0.contentHash = nil }),
            ("only a payload", { $0.encryptionIv = nil; $0.encryptionVersion = nil; $0.contentHash = nil }),
            ("only a hash", { $0.encryptedPayload = nil; $0.encryptionIv = nil; $0.encryptionVersion = nil }),
        ]
        // Plaintext columns empty as the web stores them, and absent.
        for emptyColumn in ["", nil] as [String?] {
            for (removed, remove) in removals {
                var fields = note.fields
                fields.title = emptyColumn
                fields.content = emptyColumn
                remove(&fields)
                #expect(try NoteCipher.read(fields, noteId: uuid(note.noteId), userId: uuid(note.userId), key: key) == .locked, "\(removed)")
            }
        }
    }

    @Test func ciphertextThatWillNotOpenReadsAsLocked() throws {
        let note = web.notes.note(named: "plain")
        let key = try web.notes.masterKey.encryptionKey
        let noteId = uuid(note.noteId)
        let userId = uuid(note.userId)

        func read(_ change: (inout StoredNoteFields) -> Void, key readKey: SymmetricKey = key) throws -> ReadNote {
            var fields = note.fields
            change(&fields)
            return try NoteCipher.read(fields, noteId: noteId, userId: userId, key: readKey)
        }

        // The untouched row opens, so each case below fails for its own reason.
        let opened = try read { _ in }
        #expect(!opened.decryptionFailed)
        #expect(sameBytes(opened.title, note.title) && sameBytes(opened.content, note.content))

        // The locked state is one value: flagged, with no text.
        #expect(ReadNote.locked.decryptionFailed)
        #expect(ReadNote.locked.title.isEmpty && ReadNote.locked.content.isEmpty)

        // Wrong key.
        #expect(try read({ _ in }, key: SymmetricKey(data: Data(repeating: 7, count: 32))) == .locked)
        // The HMAC half of the same master key is not the note key.
        #expect(try read({ _ in }, key: try web.notes.masterKey.hashKey) == .locked)
        // A key of the wrong length.
        #expect(try read({ _ in }, key: SymmetricKey(data: key.bytes.prefix(16))) == .locked)

        // One bit changed in the ciphertext, in the tag, and in the IV.
        #expect(try read { $0.encryptedPayload = flippingBit(note.ciphertext, byte: 0) } == .locked)
        #expect(try read { $0.encryptedPayload = flippingBit(note.ciphertext, byte: -1) } == .locked)
        #expect(try read { $0.encryptionIv = flippingBit(note.iv, byte: 0) } == .locked)

        // Truncated: one byte short, tag only, shorter than a tag, and empty after decoding.
        let sealed = try #require(Base64.decode(note.ciphertext))
        #expect(try read { $0.encryptedPayload = Base64.encode(sealed.dropLast()) } == .locked)
        #expect(try read { $0.encryptedPayload = Base64.encode(sealed.suffix(16)) } == .locked)
        #expect(try read { $0.encryptedPayload = Base64.encode(sealed.prefix(15)) } == .locked)
        #expect(try read { $0.encryptedPayload = "=" } == .locked)

        // An IV that is not 12 bytes.
        let iv = try #require(Base64.decode(note.iv))
        #expect(try read { $0.encryptionIv = Base64.encode(iv.dropLast()) } == .locked)
        #expect(try read { $0.encryptionIv = Base64.encode(iv + Data([0])) } == .locked)
        #expect(try read { $0.encryptionIv = Base64.encode(Data(count: 16)) } == .locked)

        // Text that is not base64.
        #expect(try read { $0.encryptedPayload = "not base64!" } == .locked)
        #expect(try read { $0.encryptionIv = "****" } == .locked)

        // Half-encrypted rows: one field missing. Corruption, so locked, not plaintext.
        #expect(try read { $0.encryptedPayload = nil } == .locked)
        #expect(try read { $0.encryptedPayload = "" } == .locked)
        #expect(try read { $0.encryptionIv = nil } == .locked)
        #expect(try read { $0.encryptionVersion = nil } == .locked)
        #expect(try read { $0.contentHash = nil } == .locked)
        #expect(try read { $0.contentHash = "" } == .locked)
    }

    @Test func unknownNoteFormatVersionReadsAsLocked() throws {
        let note = web.notes.note(named: "plain")
        let key = try web.notes.masterKey.encryptionKey
        for version in [0, 2, 3, -1, 100] {
            var fields = note.fields
            fields.encryptionVersion = version
            // The ciphertext would open under format 1. It is not tried.
            #expect(try NoteCipher.read(fields, noteId: uuid(note.noteId), userId: uuid(note.userId), key: key) == .locked, "version \(version)")
        }
    }

    @Test func decryptedBlobThatIsNotANoteReadsAsLocked() throws {
        let master = web.notes.masterKey
        let noteId = uuid("f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0001")
        let userId = uuid("0a0b0c0d-1111-4222-8333-444455556666")
        let iv = Data(repeating: 3, count: 12)

        // Valid ciphertext under the right key and AAD, holding something else.
        let blobs = [
            "", "null", "[]", "42", #""a string""#, "{}", #"{"title":"only a title"}"#, #"{"content":"only content"}"#,
            #"{"title":1,"content":"x"}"#, #"{"title":"x","content":null}"#, #"{"title":"x","content":["y"]}"#,
            #"{"title":"x","content":"y""#, "not json", #"{"title":"\ud83d","content":"lone high surrogate"}"#,
            #"{"title":"x","content":"\udc00 lone low surrogate"}"#,
        ]
        for blob in blobs {
            let sealed = try AESGCM.seal(Data(blob.utf8), key: try master.encryptionKey, iv: iv, aad: NoteCipher.aad(noteId: noteId.value, userId: userId.value))
            let fields = StoredNoteFields(title: "", content: "", encryptedPayload: Base64.encode(sealed), encryptionIv: Base64.encode(iv), encryptionVersion: 1, contentHash: "aGFzaA==")
            #expect(try NoteCipher.read(fields, noteId: noteId, userId: userId, key: try master.encryptionKey) == .locked, "\(blob)")
        }

        // Bytes that are not UTF-8.
        let sealed = try AESGCM.seal(Data([0x7B, 0xFF, 0xFE, 0x7D]), key: try master.encryptionKey, iv: iv, aad: NoteCipher.aad(noteId: noteId.value, userId: userId.value))
        let fields = StoredNoteFields(title: "", content: "", encryptedPayload: Base64.encode(sealed), encryptionIv: Base64.encode(iv), encryptionVersion: 1, contentHash: "aGFzaA==")
        #expect(try NoteCipher.read(fields, noteId: noteId, userId: userId, key: try master.encryptionKey) == .locked)
    }

    @Test func webNoteWithALoneSurrogateReadsAsLocked() throws {
        // The web wrote and can read these two notes. Foundation cannot make a String
        // from a lone surrogate, so this build shows them as locked.
        #expect(web.notes.loneSurrogate.count == 2)
        for note in web.notes.loneSurrogate {
            let fields = StoredNoteFields(title: "", content: "", encryptedPayload: note.ciphertext, encryptionIv: note.iv, encryptionVersion: note.version, contentHash: note.contentHash)
            #expect(try NoteCipher.read(fields, noteId: uuid(note.noteId), userId: uuid(note.userId), key: try web.notes.masterKey.encryptionKey) == .locked, "\(note.name)")
            // The ciphertext itself is sound: it opens to the bytes the web encrypted.
            let opened = try AESGCM.open(try #require(Base64.decode(note.ciphertext)), key: try web.notes.masterKey.encryptionKey, iv: try #require(Base64.decode(note.iv)), aad: NoteCipher.aad(noteId: note.noteId, userId: note.userId))
            #expect(opened == unhex(note.plaintextJsonHex))
        }
    }

    // MARK: Passphrases and key checks

    @Test func wrongPassphraseFailsTheKeyCheckAndYieldsNoKey() throws {
        let account = try #require(web.keyChecks.vaults.first)
        let userId = uuid(account.userId)
        let legacySalt = try #require(Base64.decode(account.legacySalt))
        let kekSalt = try #require(Base64.decode(account.vault.kekSalt))
        let rightMaster = unhex(account.masterKeyHex)

        for wrong in [account.passphrase + " ", " " + account.passphrase, account.passphrase.uppercased(), String(account.passphrase.dropLast()), "another fake passphrase"] {
            // Legacy path: the derivation gives 64 bytes for any passphrase. They are not K,
            // and the key check says so.
            let derived = try KeyDerivation.legacyMasterKey(passphrase: wrong, salt: legacySalt)
            #expect(derived.bytes != rightMaster)
            #expect(!KeyCheck.verify(key: try derived.encryptionKey, keyCheck: account.vault.keyCheck, keyCheckIv: account.vault.keyCheckIv, userId: userId, format: .v2), "\(wrong)")

            // Vault path: the wrap does not open, so there is no key to hold at all.
            let kek = try KeyDerivation.keyEncryptionKey(passphrase: wrong, kekSalt: kekSalt)
            #expect(throws: VaultWrap.Failure.didNotUnwrap, "\(wrong)") {
                try VaultWrap.unwrap(wrappedKey: account.vault.wrappedKey, wrapIv: account.vault.wrapIv, wrapVersion: account.vault.wrapVersion, kek: kek, userId: userId)
            }
        }

        // The right passphrase, so the failures above are the passphrase's doing.
        let kek = try KeyDerivation.keyEncryptionKey(passphrase: account.passphrase, kekSalt: kekSalt)
        let master = try VaultWrap.unwrap(wrappedKey: account.vault.wrappedKey, wrapIv: account.vault.wrapIv, wrapVersion: account.vault.wrapVersion, kek: kek, userId: userId)
        #expect(master.bytes == rightMaster)
    }

    @Test func emptyPassphraseIsRefused() {
        let salt = Data(repeating: 1, count: 16)
        #expect(throws: Argon2Error.emptyPassphrase) { try KeyDerivation.legacyMasterKey(passphrase: "", salt: salt) }
        #expect(throws: Argon2Error.emptyPassphrase) { try KeyDerivation.keyEncryptionKey(passphrase: "", kekSalt: salt) }
    }

    @Test func saltOfTheWrongLengthIsRefused() {
        for count in [0, 8, 15, 17, 32] {
            let salt = Data(repeating: 1, count: count)
            #expect(throws: Argon2Error.invalidSaltLength, "\(count)") { try KeyDerivation.legacyMasterKey(passphrase: "fake passphrase", salt: salt) }
            #expect(throws: Argon2Error.invalidSaltLength, "\(count)") { try KeyDerivation.keyEncryptionKey(passphrase: "fake passphrase", kekSalt: salt) }
        }
    }

    @Test func vaultWithKeyCheckVersion1StillVerifiesWithFormatV2() throws {
        let account = try #require(web.keyChecks.vaults.first)
        // The counter the web's migration writes. It is a generation, not a format.
        #expect(account.vault.keyCheckVersion == 1)
        let master = try MasterKey(bytes: unhex(account.masterKeyHex))
        let userId = uuid(account.userId)

        let format = KeyCheckFormat.ofVaultKeyCheck(keyCheckVersion: account.vault.keyCheckVersion)
        #expect(format == .v2)
        #expect(KeyCheck.verify(key: try master.encryptionKey, keyCheck: account.vault.keyCheck, keyCheckIv: account.vault.keyCheckIv, userId: userId, format: format))

        // Reading the counter as the format is the mistake: it fails for the right key.
        let misread = try #require(KeyCheckFormat(rawValue: account.vault.keyCheckVersion))
        #expect(misread == .v1)
        #expect(!KeyCheck.verify(key: try master.encryptionKey, keyCheck: account.vault.keyCheck, keyCheckIv: account.vault.keyCheckIv, userId: userId, format: misread))

        // Later generations are still format v2.
        for generation in [2, 3, 50] {
            #expect(KeyCheckFormat.ofVaultKeyCheck(keyCheckVersion: generation) == .v2)
        }
    }

    @Test func keyCheckIsUnderKNeverUnderTheKEK() throws {
        let account = try #require(web.keyChecks.vaults.first)
        let kek = try KeyDerivation.keyEncryptionKey(passphrase: account.passphrase, kekSalt: try #require(Base64.decode(account.vault.kekSalt)))
        #expect(!KeyCheck.verify(key: kek, keyCheck: account.vault.keyCheck, keyCheckIv: account.vault.keyCheckIv, userId: uuid(account.userId), format: .v2))
    }

    @Test func unknownEncryptionKeyCheckVersionRefuses() {
        // Every stored value the web's parseKeyCheckVersion answers null for.
        let unknown = web.keyChecks.legacyVersions.filter { $0.format == nil }
        #expect(unknown.count >= 10)
        for vector in unknown {
            let stored = Fixtures.storedLegacyVersion(named: vector.name)
            #expect(KeyCheckFormat.ofLegacyKeyCheck(storedVersion: stored) == nil, "\(vector.name)")
        }
        // `verify` takes a format, not an optional. With no format there is nothing to call.
        #expect(KeyCheckFormat.ofLegacyKeyCheck(storedVersion: 3) == nil)
        #expect(KeyCheckFormat.ofLegacyKeyCheck(storedVersion: "3") == nil)
        #expect(KeyCheckFormat(rawValue: 3) == nil)
        // Values JSON cannot write the way the web sees them, checked here by hand.
        #expect(KeyCheckFormat.ofLegacyKeyCheck(storedVersion: NSNumber(value: true)) == nil)
        #expect(KeyCheckFormat.ofLegacyKeyCheck(storedVersion: true) == nil)
        #expect(KeyCheckFormat.ofLegacyKeyCheck(storedVersion: Double.nan) == nil)
        #expect(KeyCheckFormat.ofLegacyKeyCheck(storedVersion: "\u{FF11}") == nil) // fullwidth 1
        #expect(KeyCheckFormat.ofLegacyKeyCheck(storedVersion: Date()) == nil)
    }

    @Test func keyCheckFormatsDoNotVerifyAsEachOther() throws {
        for check in web.keyChecks.sealed {
            let key = SymmetricKey(data: unhex(check.encryptionKeyHex))
            let format = try #require(KeyCheckFormat(rawValue: check.format))
            let other: KeyCheckFormat = format == .v1 ? .v2 : .v1
            #expect(KeyCheck.verify(key: key, keyCheck: check.keyCheck, keyCheckIv: check.keyCheckIv, userId: uuid(check.userId), format: format))
            #expect(!KeyCheck.verify(key: key, keyCheck: check.keyCheck, keyCheckIv: check.keyCheckIv, userId: uuid(check.userId), format: other), "\(check.name)")
        }
    }

    @Test func keyCheckDoesNotVerifyForAnotherUserKeyOrChangedBytes() throws {
        let check = try #require(web.keyChecks.sealed.first { $0.name == "v2" })
        let key = SymmetricKey(data: unhex(check.encryptionKeyHex))
        let userId = uuid(check.userId)
        func verify(keyCheck: String = check.keyCheck, iv: String = check.keyCheckIv, user: LowercaseUUID = userId, key verifyKey: SymmetricKey = key) -> Bool {
            KeyCheck.verify(key: verifyKey, keyCheck: keyCheck, keyCheckIv: iv, userId: user, format: .v2)
        }
        #expect(verify())
        #expect(!verify(user: uuid("0a0b0c0d-1111-4222-8333-44445555ffff")))
        #expect(!verify(key: SymmetricKey(data: Data(repeating: 9, count: 32))))
        #expect(!verify(key: SymmetricKey(data: key.bytes.prefix(16))))
        #expect(!verify(keyCheck: flippingBit(check.keyCheck, byte: 0)))
        #expect(!verify(keyCheck: flippingBit(check.keyCheck, byte: -1)))
        #expect(!verify(iv: flippingBit(check.keyCheckIv, byte: 0)))
        #expect(!verify(keyCheck: String(check.keyCheck.dropLast(4))))
        #expect(!verify(keyCheck: ""))
        #expect(!verify(iv: ""))
        #expect(!verify(keyCheck: "not base64!"))
        #expect(!verify(iv: "AAAAAAAAAAAAAAAAAAAAAA=="))

        // The right key and AAD around a different sentinel does not verify.
        let iv = Data(repeating: 5, count: 12)
        let other = try AESGCM.seal(Data("yidhan-key-check-v2".utf8), key: key, iv: iv, aad: KeyCheck.aad(userId: userId, format: .v2))
        #expect(!verify(keyCheck: Base64.encode(other), iv: Base64.encode(iv)))
        // The v1 format ignores the user: it has no AAD. That is why v2 exists.
        let v1 = try #require(web.keyChecks.sealed.first { $0.format == 1 })
        #expect(KeyCheck.verify(key: SymmetricKey(data: unhex(v1.encryptionKeyHex)), keyCheck: v1.keyCheck, keyCheckIv: v1.keyCheckIv, userId: uuid("0a0b0c0d-1111-4222-8333-44445555ffff"), format: .v1))
    }

    // MARK: Vault wrap

    @Test func vaultWrapDoesNotOpenForAnotherUserVersionKeyOrChangedBytes() throws {
        let wrap = try #require(web.keys.vaultWrap.first { $0.name == "later-wrap" })
        let kek = SymmetricKey(data: unhex(wrap.kekHex))
        let userId = uuid(wrap.userId)
        func unwrap(wrappedKey: String = wrap.wrappedKey, iv: String = wrap.wrapIv, version: Int = wrap.wrapVersion, kek unwrapKek: SymmetricKey = kek, user: LowercaseUUID = userId) -> MasterKey? {
            try? VaultWrap.unwrap(wrappedKey: wrappedKey, wrapIv: iv, wrapVersion: version, kek: unwrapKek, userId: user)
        }
        #expect(unwrap()?.bytes == unhex(wrap.masterKeyHex))
        #expect(unwrap(user: uuid("0a0b0c0d-1111-4222-8333-44445555ffff")) == nil)
        // A replaced wrap cannot be presented as the current one, or the reverse.
        #expect(unwrap(version: wrap.wrapVersion - 1) == nil)
        #expect(unwrap(version: wrap.wrapVersion + 1) == nil)
        #expect(unwrap(version: 0) == nil)
        #expect(unwrap(kek: SymmetricKey(data: Data(repeating: 2, count: 32))) == nil)
        #expect(unwrap(kek: SymmetricKey(data: kek.bytes.prefix(16))) == nil)
        #expect(unwrap(wrappedKey: flippingBit(wrap.wrappedKey, byte: 0)) == nil)
        #expect(unwrap(wrappedKey: flippingBit(wrap.wrappedKey, byte: -1)) == nil)
        #expect(unwrap(iv: flippingBit(wrap.wrapIv, byte: 11)) == nil)
        #expect(unwrap(wrappedKey: "not base64!") == nil)
        #expect(unwrap(iv: "") == nil)

        // A wrap that opens to something that is not 64 bytes is not a key.
        let iv = Data(repeating: 4, count: 12)
        for count in [0, 32, 63, 65] {
            let sealed = try AESGCM.seal(Data(repeating: 1, count: count), key: kek, iv: iv, aad: VaultWrap.aad(userId: userId, wrapVersion: wrap.wrapVersion))
            #expect(unwrap(wrappedKey: Base64.encode(sealed), iv: Base64.encode(iv)) == nil, "\(count)")
        }
    }

    @Test func masterKeyMustBe64Bytes() {
        for count in [0, 32, 63, 65, 128] {
            #expect(throws: MasterKey.Failure.invalidLength, "\(count)") { try MasterKey(bytes: Data(repeating: 1, count: count)) }
        }
    }

    // MARK: Randomness and normalisation

    @Test func publicEncryptionDrawsAFreshIVEveryTime() throws {
        let master = web.notes.masterKey
        let noteId = uuid("f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0001")
        let userId = uuid("0a0b0c0d-1111-4222-8333-444455556666")
        let note = try ValidatedNote(title: "same", content: "<p>same</p>")
        let kek = SymmetricKey(data: Data(repeating: 6, count: 32))

        var ivs = Set<String>()
        var ciphertexts = Set<String>()
        for _ in 0..<64 {
            let encrypted = try NoteCipher.encrypt(note, noteId: noteId, userId: userId, keys: master)
            let check = try KeyCheck.create(key: try master.encryptionKey, userId: userId)
            let wrap = try VaultWrap.wrap(master, kek: kek, userId: userId, wrapVersion: 1)
            for iv in [encrypted.iv, check.keyCheckIv, wrap.wrapIv] {
                #expect(Base64.decode(iv)?.count == 12)
                ivs.insert(iv)
            }
            ciphertexts.insert(encrypted.ciphertext)
        }
        #expect(ivs.count == 64 * 3)
        #expect(ciphertexts.count == 64)
    }

    @Test func composedAndDecomposedPassphrasesDeriveDifferentKeys() throws {
        let composed = try #require(web.keys.legacy.first { $0.name == "composed-shared-salt" })
        let decomposed = try #require(web.keys.legacy.first { $0.name == "decomposed-shared-salt" })
        // The same text to a reader and to Swift's `==`, but different bytes.
        #expect(composed.passphrase == decomposed.passphrase)
        #expect(!sameBytes(composed.passphrase, decomposed.passphrase))
        #expect(composed.salt == decomposed.salt)

        let salt = try #require(Base64.decode(composed.salt))
        let fromComposed = try KeyDerivation.legacyMasterKey(passphrase: composed.passphrase, salt: salt)
        let fromDecomposed = try KeyDerivation.legacyMasterKey(passphrase: decomposed.passphrase, salt: salt)
        #expect(fromComposed.bytes != fromDecomposed.bytes)
        #expect(fromComposed.bytes == unhex(composed.encryptionKeyHex + composed.hashKeyHex))
        #expect(fromDecomposed.bytes == unhex(decomposed.encryptionKeyHex + decomposed.hashKeyHex))
    }

    @Test func composedAndDecomposedTitlesStayDifferent() throws {
        let composed = web.notes.note(named: "composed")
        let decomposed = web.notes.note(named: "decomposed")
        #expect(composed.title == decomposed.title)
        #expect(!sameBytes(composed.title, decomposed.title))
        #expect(composed.contentHash != decomposed.contentHash)

        let key = web.notes.masterKey
        for note in [composed, decomposed] {
            let opened = try NoteCipher.decrypt(ciphertext: note.ciphertext, iv: note.iv, noteId: uuid(note.noteId), userId: uuid(note.userId), key: try key.encryptionKey)
            #expect(sameBytes(opened.title, note.title))
            #expect(sameBytes(opened.content, note.content))
            #expect(sameBytes(try NoteValidation.validatedTitle(note.title), note.title))
            #expect(NoteCipher.contentHash(title: opened.title, content: opened.content, hashKey: try key.hashKey) == note.contentHash)
        }
        // Hashing one spelling does not give the other's hash.
        #expect(NoteCipher.contentHash(title: composed.title, content: composed.content, hashKey: try key.hashKey) != decomposed.contentHash)
    }

    @Test func memoryInTheWrongUnitDerivesADifferentKey() throws {
        // libsodium takes bytes. Passing the web's 65536 as bytes is a 64 KiB derivation.
        let vector = try #require(web.keys.legacy.first)
        let salt = try #require(Base64.decode(vector.salt))
        let right = try Argon2id.derive(passphrase: vector.passphrase, salt: salt, outputByteCount: 64)
        let wrongUnit = try Argon2id.derive(passphrase: vector.passphrase, salt: salt, outputByteCount: 64, parameters: Argon2Parameters(iterations: 3, memoryKiB: 64))
        #expect(right == unhex(vector.encryptionKeyHex + vector.hashKeyHex))
        #expect(wrongUnit != right)
        // And one iteration fewer.
        let wrongCost = try Argon2id.derive(passphrase: vector.passphrase, salt: salt, outputByteCount: 64, parameters: Argon2Parameters(iterations: 2, memoryKiB: 65_536))
        #expect(wrongCost != right)
        #expect(throws: Argon2Error.invalidParameters) {
            try Argon2id.derive(passphrase: vector.passphrase, salt: salt, outputByteCount: 64, parameters: Argon2Parameters(iterations: 0, memoryKiB: 65_536))
        }
        #expect(throws: Argon2Error.invalidParameters) {
            try Argon2id.derive(passphrase: vector.passphrase, salt: salt, outputByteCount: 64, parameters: Argon2Parameters(iterations: 3, memoryKiB: Int.max))
        }
        #expect(throws: Argon2Error.invalidOutputLength) {
            try Argon2id.derive(passphrase: vector.passphrase, salt: salt, outputByteCount: 8)
        }
    }

    // MARK: The title rule

    @Test func overLongTitleOrContentCannotBeEncrypted() {
        #expect(throws: NoteValidation.Failure.titleTooLong) { try ValidatedNote(title: String(repeating: "a", count: 201), content: "") }
        // 101 emoji: 101 characters to Swift, 202 code units to the web.
        let emoji = String(repeating: "\u{1F600}", count: 101)
        #expect(emoji.count == 101 && emoji.utf16.count == 202)
        #expect(throws: NoteValidation.Failure.titleTooLong) { try ValidatedNote(title: emoji, content: "") }
        #expect(throws: NoteValidation.Failure.contentTooLong) { try ValidatedNote(title: "", content: String(repeating: "a", count: 500_001)) }
        #expect(throws: NoteValidation.Failure.contentTooLong) { try ValidatedNote(title: "", content: String(repeating: "\u{1F600}", count: 250_001)) }
    }

    @Test func foundationTrimWouldDisagreeWithTheWeb() throws {
        // Why the trim is written by hand: Foundation's set differs at both of these.
        let nextLine = try #require(web.notes.titles.first { $0.name == "next-line-kept" })
        let byteOrderMark = try #require(web.notes.titles.first { $0.name == "byte-order-mark" })
        #expect(!sameBytes(nextLine.input.trimmingCharacters(in: .whitespacesAndNewlines), try #require(nextLine.output)))
        #expect(!sameBytes(byteOrderMark.input.trimmingCharacters(in: .whitespacesAndNewlines), try #require(byteOrderMark.output)))
        #expect(sameBytes(try NoteValidation.validatedTitle(nextLine.input), try #require(nextLine.output)))
        #expect(sameBytes(try NoteValidation.validatedTitle(byteOrderMark.input), try #require(byteOrderMark.output)))
    }

    @Test func foundationJSONWouldNotMatchTheWebsBytes() throws {
        // Why the note JSON is written by hand: JSONEncoder escapes the slash.
        let note = web.notes.note(named: "slashes")
        let encoded = try JSONEncoder().encode(["title": note.title, "content": note.content])
        #expect(encoded != unhex(note.plaintextJsonHex))
        #expect(NoteJSON.encode(title: note.title, content: note.content) == unhex(note.plaintextJsonHex))
    }
}
