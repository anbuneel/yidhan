import CryptoKit
import Foundation
import Testing
@testable import YidhanCore

/// Every vector the web code wrote (`scripts/crypto-vectors.mjs`), decrypted and
/// re-derived here. Where the web fixed the IV, the same IV must give the same bytes.
@Suite("Web vectors")
struct WebVectorTests {
    let web = Fixtures.web

    @Test func vectorFileHasEveryPart() {
        let counts = [
            "wire format": web.wireFormat.base64Decode.count + web.wireFormat.base64Encode.count,
            "keys": web.keys.legacy.count + web.keys.kek.count + web.keys.vaultWrap.count,
            "key checks": web.keyChecks.sealed.count + web.keyChecks.legacyVersions.count + web.keyChecks.vaults.count,
            "notes": web.notes.encrypted.count + web.notes.loneSurrogate.count + web.notes.titles.count + web.notes.contentLengths.count,
        ]
        print("web-vectors.json checked: wire format \(counts["wire format"]!), keys \(counts["keys"]!), key checks \(counts["key checks"]!), notes \(counts["notes"]!)")
        // A floor, so a file that lost its vectors fails instead of passing on nothing.
        #expect(web.wireFormat.base64Decode.count >= 40)
        #expect(web.wireFormat.base64Encode.count >= 12)
        #expect(web.keys.legacy.count >= 7)
        #expect(web.keys.kek.count >= 3)
        #expect(web.keys.vaultWrap.count >= 3)
        #expect(web.keyChecks.sealed.count >= 3)
        #expect(web.keyChecks.legacyVersions.count >= 21)
        #expect(web.keyChecks.vaults.count >= 1)
        #expect(web.notes.encrypted.count >= 14)
        #expect(web.notes.titles.count >= 32)
        #expect(web.notes.contentLengths.count >= 5)
    }

    @Test func parametersMatchTheWeb() {
        let argon2 = web.parameters.argon2
        #expect(argon2.memorySizeUnit == "KiB")
        #expect(Argon2Parameters.account == Argon2Parameters(iterations: argon2.iterations, memoryKiB: argon2.memorySize))
        #expect(argon2.parallelism == 1)
        #expect(argon2.hashLength == MasterKey.byteCount)
        #expect(argon2.kekHashLength == AESGCM.keyByteCount)
        #expect(web.parameters.encryptionVersion == NoteCipher.encryptionVersion)
        #expect(web.parameters.keyCheckFormat == KeyCheckFormat.current.rawValue)
        #expect(web.notes.maxTitleUtf16Length == NoteValidation.maxTitleUTF16Count)
        #expect(web.notes.maxContentUtf16Length == NoteValidation.maxContentUTF16Count)
    }

    // MARK: Wire format

    @Test func base64DecodesAsTheWebDoes() {
        for vector in web.wireFormat.base64Decode {
            #expect(Base64.decode(vector.input)?.hex == vector.bytesHex, "\(vector.input.debugDescription)")
        }
    }

    @Test func base64EncodesAsTheWebDoes() {
        for vector in web.wireFormat.base64Encode {
            let bytes = unhex(vector.bytesHex)
            #expect(sameBytes(Base64.encode(bytes), vector.encoded))
            #expect(Base64.decode(vector.encoded) == bytes)
        }
    }

    // MARK: Keys

    @Test func legacyDerivationMatches() throws {
        for vector in web.keys.legacy {
            // The file kept the passphrase's bytes: no tool normalised it on the way here.
            #expect(Data(vector.passphrase.utf8).hex == vector.passphraseUtf8Hex, "\(vector.name)")
            let salt = try #require(Base64.decode(vector.salt))
            let master = try KeyDerivation.legacyMasterKey(passphrase: vector.passphrase, salt: salt)
            // First 32 bytes are the AES key, last 32 the HMAC key.
            #expect(try master.encryptionKey.bytes.hex == vector.encryptionKeyHex, "\(vector.name)")
            #expect(try master.hashKey.bytes.hex == vector.hashKeyHex, "\(vector.name)")
            #expect(master.bytes.hex == vector.encryptionKeyHex + vector.hashKeyHex, "\(vector.name)")
        }
    }

    @Test func kekDerivationMatches() throws {
        for vector in web.keys.kek {
            #expect(Data(vector.passphrase.utf8).hex == vector.passphraseUtf8Hex, "\(vector.name)")
            let kek = try KeyDerivation.keyEncryptionKey(passphrase: vector.passphrase, kekSalt: try #require(Base64.decode(vector.kekSalt)))
            #expect(kek.bitCount == 256)
            #expect(kek.bytes.hex == vector.kekHex, "\(vector.name)")
        }
    }

    @Test func vaultWrapOpensAndRewrapsToTheSameBytes() throws {
        for vector in web.keys.vaultWrap {
            let kek = SymmetricKey(data: unhex(vector.kekHex))
            let userId = uuid(vector.userId)
            let master = try VaultWrap.unwrap(wrappedKey: vector.wrappedKey, wrapIv: vector.wrapIv, wrapVersion: vector.wrapVersion, kek: kek, userId: userId)
            #expect(master.bytes.hex == vector.masterKeyHex, "\(vector.name)")

            let iv = try #require(Base64.decode(vector.wrapIv))
            let again = try VaultWrap.wrap(master, kek: kek, userId: userId, wrapVersion: vector.wrapVersion, iv: iv)
            #expect(sameBytes(again.wrappedKey, vector.wrappedKey), "\(vector.name)")
            #expect(sameBytes(again.wrapIv, vector.wrapIv), "\(vector.name)")
            // ciphertext || tag, with no nonce in front: 64 + 16 bytes.
            #expect(Base64.decode(again.wrappedKey)?.count == 80)
        }
    }

    // MARK: Key checks

    @Test func keyChecksVerifyAndRecreateToTheSameBytes() throws {
        for vector in web.keyChecks.sealed {
            let key = SymmetricKey(data: unhex(vector.encryptionKeyHex))
            let userId = uuid(vector.userId)
            let format = try #require(KeyCheckFormat(rawValue: vector.format))
            #expect(KeyCheck.verify(key: key, keyCheck: vector.keyCheck, keyCheckIv: vector.keyCheckIv, userId: userId, format: format), "\(vector.name)")

            // New key checks are always the current format, so only those can be re-made.
            if format == .current {
                let again = try KeyCheck.create(key: key, userId: userId, iv: try #require(Base64.decode(vector.keyCheckIv)))
                #expect(sameBytes(again.keyCheck, vector.keyCheck), "\(vector.name)")
                #expect(sameBytes(again.keyCheckIv, vector.keyCheckIv), "\(vector.name)")
                #expect(again.format == .v2)
            }
        }
    }

    @Test func legacyKeyCheckVersionParsesAsTheWebDoes() {
        for vector in web.keyChecks.legacyVersions {
            let stored = vector.present ? Fixtures.storedLegacyVersion(named: vector.name) : nil
            #expect(KeyCheckFormat.ofLegacyKeyCheck(storedVersion: stored)?.rawValue == vector.format, "\(vector.name)")
        }
        // Not in the file: JSON cannot tell 1.0 from 1, and neither can the web.
        #expect(KeyCheckFormat.ofLegacyKeyCheck(storedVersion: 1.0) == .v1)
        #expect(KeyCheckFormat.ofLegacyKeyCheck(storedVersion: NSNumber(value: 2)) == .v2)
        #expect(KeyCheckFormat.ofLegacyKeyCheck(storedVersion: NSNull()) == .v1)
        #expect(KeyCheckFormat.ofLegacyKeyCheck(storedVersion: nil) == .v1)
    }

    @Test func webBuiltVaultOpensFromItsPassphrase() throws {
        for account in web.keyChecks.vaults {
            #expect(Data(account.passphrase.utf8).hex == account.passphraseUtf8Hex)
            let userId = uuid(account.userId)

            // Passphrase and kekSalt give the KEK; the KEK opens the wrap to K.
            let kek = try KeyDerivation.keyEncryptionKey(passphrase: account.passphrase, kekSalt: try #require(Base64.decode(account.vault.kekSalt)))
            let master = try VaultWrap.unwrap(wrappedKey: account.vault.wrappedKey, wrapIv: account.vault.wrapIv, wrapVersion: account.vault.wrapVersion, kek: kek, userId: userId)
            #expect(master.bytes.hex == account.masterKeyHex)

            // A migrated vault adopts the legacy K, so the legacy derivation gives the same 64 bytes.
            let legacy = try KeyDerivation.legacyMasterKey(passphrase: account.passphrase, salt: try #require(Base64.decode(account.legacySalt)))
            #expect(legacy.bytes == master.bytes)

            // The vault key check verifies under K, in format v2.
            let format = KeyCheckFormat.ofVaultKeyCheck(keyCheckVersion: account.vault.keyCheckVersion)
            #expect(KeyCheck.verify(key: try master.encryptionKey, keyCheck: account.vault.keyCheck, keyCheckIv: account.vault.keyCheckIv, userId: userId, format: format))
        }
    }

    // MARK: Notes

    @Test func notesDecryptToTheWebsText() throws {
        let key = try web.notes.masterKey.encryptionKey
        for note in web.notes.encrypted {
            let opened = try NoteCipher.decrypt(ciphertext: note.ciphertext, iv: note.iv, noteId: uuid(note.noteId), userId: uuid(note.userId), key: key)
            #expect(sameBytes(opened.title, note.title), "\(note.name)")
            #expect(sameBytes(opened.content, note.content), "\(note.name)")

            let read = try NoteCipher.read(note.fields, noteId: uuid(note.noteId), userId: uuid(note.userId), key: key)
            #expect(!read.decryptionFailed, "\(note.name)")
            #expect(sameBytes(read.title, note.title) && sameBytes(read.content, note.content), "\(note.name)")
        }
    }

    @Test func noteJSONMatchesJSONStringify() {
        for note in web.notes.encrypted {
            #expect(NoteJSON.encode(title: note.title, content: note.content).hex == note.plaintextJsonHex, "\(note.name)")
        }
    }

    @Test func contentHashMatches() throws {
        let hashKey = try web.notes.masterKey.hashKey
        for note in web.notes.encrypted {
            let hash = NoteCipher.contentHash(title: note.title, content: note.content, hashKey: hashKey)
            #expect(sameBytes(hash, note.contentHash), "\(note.name)")
            #expect(Base64.decode(hash)?.count == 32)
        }
    }

    @Test func notesReencryptToTheSameBytes() throws {
        let master = web.notes.masterKey
        for note in web.notes.encrypted {
            // The web's encryptNote does not validate; its callers do. Titles the title
            // rule would change or refuse cannot go through the Swift encrypt as they are.
            guard let validated = try? ValidatedNote(title: note.title, content: note.content), sameBytes(validated.title, note.title) else {
                #expect(note.name == "untrimmed-title", "\(note.name) should be encryptable")
                continue
            }
            let again = try NoteCipher.encrypt(validated, noteId: uuid(note.noteId), userId: uuid(note.userId), keys: master, iv: try #require(Base64.decode(note.iv)))
            #expect(sameBytes(again.ciphertext, note.ciphertext), "\(note.name)")
            #expect(sameBytes(again.iv, note.iv), "\(note.name)")
            #expect(sameBytes(again.contentHash, note.contentHash), "\(note.name)")
            #expect(again.version == note.version)
        }
    }

    @Test func titleRuleMatchesTheWeb() throws {
        for vector in web.notes.titles {
            #expect(vector.input.utf16.count == vector.inputUtf16Length, "\(vector.name)")
            let result = try? NoteValidation.validatedTitle(vector.input)
            if let expected = vector.output {
                let title = try #require(result, "\(vector.name) should be accepted")
                #expect(sameBytes(title, expected), "\(vector.name)")
                #expect(title.utf16.count <= 200)
            } else {
                #expect(result == nil, "\(vector.name) should be refused")
                #expect(throws: NoteValidation.Failure.titleTooLong) { try NoteValidation.validatedTitle(vector.input) }
            }
        }
    }

    @Test func contentCapMatchesTheWeb() {
        for vector in web.notes.contentLengths {
            let content = String(repeating: vector.unit, count: vector.count)
            #expect(content.utf16.count == vector.utf16Length, "\(vector.name)")
            let accepted = (try? NoteValidation.validateContentLength(content)) != nil
            #expect(accepted == vector.accepted, "\(vector.name)")
        }
    }
}
