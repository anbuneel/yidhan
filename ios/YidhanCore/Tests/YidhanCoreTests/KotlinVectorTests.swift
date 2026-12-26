import CryptoKit
import Foundation
import Testing
@testable import YidhanCore

/// Every vector the Android crypto core wrote (`KotlinVectorTest.kt` in `android/core`),
/// opened and re-derived here, so what the Android app writes is what the iPhone app can
/// read. The Kotlin tests read `swift-vectors.json` for the other direction, and
/// `src/lib/__tests__/kotlinVectors.test.ts` reads this file on the web.
///
/// Not read here: `keys.unpairedSurrogate`. A Swift `String` cannot hold half an emoji.
@Suite("Kotlin vectors")
struct KotlinVectorTests {
    let kotlin = Fixtures.kotlin

    @Test func vectorFileHasEveryPart() {
        // A floor, so a file that lost its vectors fails instead of passing on nothing.
        #expect(kotlin.wireFormat.base64.count >= 14)
        #expect(kotlin.keys.legacy.count >= 4)
        #expect(kotlin.keys.kek.count >= 2)
        #expect(kotlin.keys.vaultWrap.count >= 3)
        #expect(kotlin.keyChecks.sealed.count >= 2)
        #expect(kotlin.keyChecks.legacyVersions.count >= 21)
        #expect(kotlin.notes.encrypted.count >= 14)
        #expect(kotlin.notes.titles.count >= 32)
        #expect(kotlin.vault.accounts.count >= 6)
        #expect(kotlin.vault.recoveryKeyText.format.count >= 7)
        #expect(kotlin.vault.recoveryKeyText.parse.count >= 48)
        #expect(kotlin.vault.passphrasePolicy.cases.count >= 74)
        #expect(kotlin.vault.metadataClasses.vault.count >= 83)
        #expect(kotlin.vault.metadataClasses.recoveryWrap.count >= 33)
        #expect(kotlin.letters.letters.count >= 4)
        #expect(kotlin.backups.files.count >= 2)
    }

    // MARK: Where it should not fire

    @Test func accountsDoNotOpenWithTheOldPassphraseOrAReplacedRecoveryKey() throws {
        let account = try #require(kotlin.vault.accounts.first { $0.name == "rewrapped" })
        let old = try #require(account.oldPassphrase)
        #expect(try PassphraseUnlock.unlock(passphrase: old, account: account.account).isWrongPassphrase)

        let vault = try #require(VaultMetadata.read(account.metadata["vault"]).vault)
        let replacedText = try #require(account.replacedRecoveryKeyText)
        let replaced = try #require(RecoveryKey(text: replacedText))
        #expect(VaultBuilder.openVault(recoveryKey: replaced, vault: vault, userId: uuid(account.userId)) == nil)
    }

    @Test func letterDoesNotOpenUnderAnotherTokenOrKey() throws {
        let first = kotlin.letters.letters[0]
        let second = kotlin.letters.letters[1]
        let token = try #require(LetterToken(first.token))
        let key = try #require(LetterKey(fragmentText: first.keyFragment))
        let otherToken = try #require(LetterToken(second.token))
        let otherKey = try #require(LetterKey(fragmentText: second.keyFragment))
        #expect(throws: LetterCipher.Failure.didNotDecrypt) {
            try LetterCipher.decrypt(first.encrypted, token: otherToken, key: key)
        }
        #expect(throws: LetterCipher.Failure.didNotDecrypt) {
            try LetterCipher.decrypt(first.encrypted, token: token, key: otherKey)
        }
    }

    @Test func backupDoesNotOpenWithAnotherPassphrase() {
        let file = kotlin.backups.files[0]
        #expect(backupFailure(Data(file.fileText.utf8), passphrase: file.passphrase + " ") == .wrongPassphrase)
    }

    // MARK: Wire format, keys and key checks

    @Test func base64Matches() {
        for vector in kotlin.wireFormat.base64 {
            #expect(sameBytes(Base64.encode(unhex(vector.bytesHex)), vector.encoded))
            #expect(Base64.decode(vector.encoded)?.hex == vector.bytesHex)
        }
    }

    @Test func derivationsMatch() throws {
        for vector in kotlin.keys.legacy {
            #expect(Data(vector.passphrase.utf8).hex == vector.passphraseUtf8Hex, "\(vector.name)")
            let salt = try #require(Base64.decode(vector.salt))
            let master = try KeyDerivation.legacyMasterKey(passphrase: vector.passphrase, salt: salt)
            #expect(master.bytes.hex == vector.encryptionKeyHex + vector.hashKeyHex, "\(vector.name)")
        }
        for vector in kotlin.keys.kek {
            #expect(Data(vector.passphrase.utf8).hex == vector.passphraseUtf8Hex, "\(vector.name)")
            let salt = try #require(Base64.decode(vector.kekSalt))
            let kek = try KeyDerivation.keyEncryptionKey(passphrase: vector.passphrase, kekSalt: salt)
            #expect(kek.bytes.hex == vector.kekHex, "\(vector.name)")
        }
    }

    @Test func vaultWrapsOpenAndWrapAgainToTheSameBytes() throws {
        for vector in kotlin.keys.vaultWrap {
            let kek = SymmetricKey(data: unhex(vector.kekHex))
            let userId = uuid(vector.userId)
            let master = try VaultWrap.unwrap(wrappedKey: vector.wrappedKey, wrapIv: vector.wrapIv, wrapVersion: vector.wrapVersion, kek: kek, userId: userId)
            #expect(master.bytes.hex == vector.masterKeyHex, "\(vector.name)")
            let iv = try #require(Base64.decode(vector.wrapIv))
            let again = try VaultWrap.wrap(master, kek: kek, userId: userId, wrapVersion: vector.wrapVersion, iv: iv)
            #expect(sameBytes(again.wrappedKey, vector.wrappedKey), "\(vector.name)")
        }
    }

    @Test func keyChecksVerifyAndVersionsParse() throws {
        for vector in kotlin.keyChecks.sealed {
            let key = SymmetricKey(data: unhex(vector.encryptionKeyHex))
            let format = try #require(KeyCheckFormat(rawValue: vector.format))
            #expect(format == .current)
            #expect(KeyCheck.verify(key: key, keyCheck: vector.keyCheck, keyCheckIv: vector.keyCheckIv, userId: uuid(vector.userId), format: format), "\(vector.name)")
        }
        for vector in kotlin.keyChecks.legacyVersions {
            let stored = vector.present ? (vector.stored ?? .null) : nil
            #expect(KeyCheckFormat.ofLegacyKeyCheck(stored: stored)?.rawValue == vector.format, "\(vector.name)")
        }
    }

    // MARK: Notes

    @Test func notesOpenAndEncryptAgainToTheSameBytes() throws {
        let master = try MasterKey(bytes: unhex(kotlin.notes.masterKeyHex))
        for note in kotlin.notes.encrypted {
            let noteId = uuid(note.noteId)
            let userId = uuid(note.userId)
            let read = try NoteCipher.read(note.fields, noteId: noteId, userId: userId, key: try master.encryptionKey)
            #expect(!read.decryptionFailed, "\(note.name)")
            #expect(sameBytes(read.title, note.title) && sameBytes(read.content, note.content), "\(note.name)")
            #expect(NoteJSON.encode(title: note.title, content: note.content).hex == note.plaintextJsonHex, "\(note.name)")

            let iv = try #require(Base64.decode(note.iv))
            let validated = try ValidatedNote(title: note.title, content: note.content)
            let again = try NoteCipher.encrypt(validated, noteId: noteId, userId: userId, keys: master, iv: iv)
            #expect(sameBytes(again.ciphertext, note.ciphertext), "\(note.name)")
            #expect(sameBytes(again.contentHash, note.contentHash), "\(note.name)")
        }
    }

    @Test func titleRuleMatches() throws {
        for vector in kotlin.notes.titles {
            let title = try? NoteValidation.validatedTitle(vector.input)
            #expect(title.map { Data($0.utf8) } == vector.output.map { Data($0.utf8) }, "\(vector.name)")
        }
    }

    // MARK: Vault

    @Test func accountsUnlockAsKotlinUnlockedThem() throws {
        for account in kotlin.vault.accounts {
            let outcome = try PassphraseUnlock.unlock(passphrase: account.passphrase, account: account.account)
            let unlocked = try #require(outcome.unlocked, "\(account.name)")
            #expect(unlocked.keys.bytes.hex == account.masterKeyHex, "\(account.name)")
            #expect(unlocked.path == (account.expect.path == "VAULT" ? .vault : .legacy), "\(account.name)")
            #expect((unlocked.followUp.migration != nil) == account.expect.hasMigration, "\(account.name)")
            #expect(unlocked.followUp.offerRecoveryKey == account.expect.offerRecoveryKey, "\(account.name)")
            #expect(unlocked.followUp.legacyKeyCheckUpgrade == nil, "\(account.name)")
        }
    }

    @Test func accountsOpenWithTheRecoveryKeyKotlinShowed() throws {
        let withKey = kotlin.vault.accounts.filter { $0.recoveryKeyText != nil }
        #expect(withKey.count == 4)
        for account in withKey {
            let text = try #require(account.recoveryKeyText)
            let key = try #require(RecoveryKey(text: text), "\(account.name)")
            let vault = try #require(VaultMetadata.read(account.metadata["vault"]).vault, "\(account.name)")
            let master = try #require(VaultBuilder.openVault(recoveryKey: key, vault: vault, userId: uuid(account.userId)), "\(account.name)")
            #expect(master.bytes.hex == account.masterKeyHex, "\(account.name)")
        }
    }

    @Test func recoveryKeyTextMatches() throws {
        for vector in kotlin.vault.recoveryKeyText.format {
            let key = try #require(RecoveryKey(bytes: unhex(vector.bytesHex)))
            #expect(sameBytes(key.text, vector.text), "\(vector.name)")
        }
        for vector in kotlin.vault.recoveryKeyText.parse {
            #expect(RecoveryKey(text: vector.input)?.bytes.hex == vector.bytesHex, "\(vector.name)")
        }
    }

    @Test func passphrasePolicyMatches() {
        #expect(kotlin.vault.passphrasePolicy.minimumLength == PassphrasePolicy.minimumUTF16Count)
        for vector in kotlin.vault.passphrasePolicy.cases {
            let strength = PassphrasePolicy.strength(of: vector.passphrase)
            #expect(strength?.label.rawValue == vector.strength?.label, "\(vector.name)")
            #expect(strength?.score == vector.strength?.score, "\(vector.name)")
            #expect(PassphrasePolicy.validate(vector.passphrase)?.message == vector.error, "\(vector.name)")
        }
    }

    @Test func storedMetadataClassifiesTheSame() {
        for vector in kotlin.vault.metadataClasses.vault {
            #expect(VaultMetadata.read(vector.stored).statusName == vector.status, "\(vector.name)")
        }
        for vector in kotlin.vault.metadataClasses.recoveryWrap {
            #expect(RecoveryWrapMetadata.read(vector.stored).statusName == vector.status, "\(vector.name)")
        }
    }

    // MARK: Letters and backups

    @Test func lettersOpenFromTheirLinks() throws {
        for letter in kotlin.letters.letters {
            for link in [letter.linkWithSlug, letter.linkWithoutSlug] {
                let url = try #require(URL(string: link))
                let parsed = try #require(LetterLink.parse(url: url), "\(link)")
                #expect(parsed.token.value == letter.token, "\(letter.name)")
                #expect(try parsed.key.fragmentText() == letter.keyFragment, "\(letter.name)")
                let opened = try LetterCipher.decrypt(letter.encrypted, token: parsed.token, key: parsed.key)
                #expect(sameBytes(opened.title, letter.title), "\(letter.name)")
                #expect(sameBytes(opened.content, letter.content), "\(letter.name)")
                #expect(opened.tags == letter.tags.map { LetterTag(name: $0.name, color: $0.color) }, "\(letter.name)")
                #expect(opened.sharedAt == letter.sharedAt, "\(letter.name)")
            }
            let key = try #require(LetterKey(fragmentText: letter.keyFragment))
            let token = try #require(LetterToken(letter.token))
            #expect(try LetterLink.url(origin: kotlin.letters.origin, token: token, key: key, slugTitle: letter.title) == letter.linkWithSlug, "\(letter.name)")
        }
    }

    @Test func backupsOpenToTheSamePayload() throws {
        for file in kotlin.backups.files {
            #expect(Data(file.passphrase.utf8).hex == file.passphraseUtf8Hex, "\(file.name)")
            let payload = try EncryptedBackup.open(fileData: Data(file.fileText.utf8), passphrase: file.passphrase)
            #expect(payload.hex == file.payloadUtf8Hex, "\(file.name)")
        }
    }
}

/// `kotlin-vectors.json`, as `KotlinVectorTest.kt` writes it. The parts it shares with the
/// web's file use the web file's types.
struct KotlinVectors: Decodable {
    struct WireFormat: Decodable {
        let base64: [WebVectors.WireFormat.Encode]
    }

    struct KeyChecks: Decodable {
        struct LegacyVersion: Decodable {
            let name: String
            let present: Bool
            let stored: JSONValue?
            let format: Int?
        }
        let sealed: [WebVectors.KeyChecks.Sealed]
        let legacyVersions: [LegacyVersion]
    }

    struct Notes: Decodable {
        struct Title: Decodable {
            let name: String
            let input: String
            let output: String?
        }
        let masterKeyHex: String
        let encrypted: [WebVectors.Notes.Encrypted]
        let titles: [Title]
    }

    struct Vault: Decodable {
        struct Account: Decodable {
            struct Expect: Decodable {
                let path: String
                let hasMigration: Bool
                let offerRecoveryKey: Bool
            }
            let name: String
            let userId: String
            let passphrase: String
            let oldPassphrase: String?
            let masterKeyHex: String
            let recoveryKeyText: String?
            let replacedRecoveryKeyText: String?
            let metadata: [String: JSONValue]
            let expect: Expect

            var account: AccountMetadata { AccountMetadata(userId: uuid(userId), metadata: metadata) }
        }
        struct RecoveryKeyText: Decodable {
            let format: [RecoveryKeyTextVectors.Format]
            let parse: [RecoveryKeyTextVectors.Parse]
        }
        let accounts: [Account]
        let recoveryKeyText: RecoveryKeyText
        let passphrasePolicy: PassphrasePolicyVectors
        let metadataClasses: VaultVectors.Classes
    }

    struct Letters: Decodable {
        struct Letter: Decodable {
            let name: String
            let title: String
            let content: String
            let tags: [LetterVectors.Tag]
            let sharedAt: String
            let token: String
            let keyFragment: String
            let encryptedPayload: String
            let iv: String
            let encryptionVersion: Int
            let linkWithSlug: String
            let linkWithoutSlug: String

            var encrypted: EncryptedLetter {
                EncryptedLetter(ciphertext: encryptedPayload, iv: iv, version: encryptionVersion)
            }
        }
        let origin: String
        let letters: [Letter]
    }

    struct Backups: Decodable {
        struct File: Decodable {
            let name: String
            let passphrase: String
            let passphraseUtf8Hex: String
            let payloadUtf8Hex: String
            let fileText: String
        }
        let files: [File]
    }

    let wireFormat: WireFormat
    let keys: WebVectors.Keys
    let keyChecks: KeyChecks
    let notes: Notes
    let vault: Vault
    let letters: Letters
    let backups: Backups
}
