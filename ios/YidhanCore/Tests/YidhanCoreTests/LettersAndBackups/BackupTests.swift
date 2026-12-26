import Foundation
import Testing
@testable import YidhanCore

/// The `.yidhan` backup envelope: where it must not open first, then the web's vectors.
@Suite("Encrypted backups")
struct BackupTests {
    let vectors = Fixtures.web.backups

    // MARK: Where it should not fire

    @Test func changedSaltTextIsRefusedEvenWhenItDecodesToTheSameBytes() throws {
        // The AAD holds the salt as written, so a respelling of the same 16 bytes no
        // longer authenticates.
        for name in ["salt-without-padding", "salt-with-whitespace", "salt-other-bytes"] {
            let entry = vectors.changed(name)
            let envelope = try EncryptedBackup.readEnvelope(fileData: Data(entry.fileText.utf8))
            #expect(envelope.salt.count == 16, "\(name)")
            #expect(backupFailure(Data(entry.fileText.utf8), passphrase: entry.passphrase) == .wrongPassphrase, "\(name)")
        }
        let base = try EncryptedBackup.readEnvelope(fileData: vectors.file("ascii").fileData)
        let respelled = try EncryptedBackup.readEnvelope(fileData: Data(vectors.changed("salt-without-padding").fileText.utf8))
        #expect(respelled.salt == base.salt)
        #expect(!sameBytes(respelled.saltText, base.saltText))
    }

    @Test func changedFormatVersionIsRefused() {
        #expect(backupFailure(Data(vectors.changed("format-version-2").fileText.utf8), passphrase: "x") == .newerVersion)
        for name in ["format-version-0", "format-version-fraction", "format-version-string", "format-version-true", "format-version-missing"] {
            #expect(backupFailure(Data(vectors.changed(name).fileText.utf8), passphrase: "x") == .damaged(.unreadable), "\(name)")
        }
    }

    @Test func versionOneUnderAnotherVersionsAADDoesNotOpen() throws {
        // A future reader told this file is version 2 would compute another AAD. Shown
        // directly, since the reader refuses version 2 before deriving.
        let file = vectors.file("ascii")
        let envelope = try EncryptedBackup.readEnvelope(fileData: file.fileData)
        let key = try EncryptedBackup.deriveKey(passphrase: PassphraseBytes(file.passphrase), salt: envelope.salt, parameters: envelope.kdf)
        let right = EncryptedBackup.aad(formatVersion: 1, saltText: envelope.saltText)
        #expect((try? AESGCM.open(envelope.ciphertext, key: key, iv: envelope.iv, aad: right)) != nil)
        let wrong = EncryptedBackup.aad(formatVersion: 2, saltText: envelope.saltText)
        #expect((try? AESGCM.open(envelope.ciphertext, key: key, iv: envelope.iv, aad: wrong)) == nil)
    }

    @Test func kdfParametersOutsideTheBoundsAreRefusedBeforeDeriving() {
        let cases: [(String, EncryptedBackup.Failure)] = [
            ("memory-below", .damaged(.outOfRange("memorySize"))),
            ("memory-above", .damaged(.outOfRange("memorySize"))),
            ("memory-fraction", .damaged(.outOfRange("memorySize"))),
            ("memory-as-string", .damaged(.notANumber("memorySize"))),
            ("iterations-0", .damaged(.outOfRange("iterations"))),
            ("iterations-5", .damaged(.outOfRange("iterations"))),
            ("iterations-true", .damaged(.notANumber("iterations"))),
            ("parallelism-0", .damaged(.outOfRange("parallelism"))),
            ("parallelism-5", .damaged(.outOfRange("parallelism"))),
        ]
        for (name, failure) in cases {
            let data = Data(vectors.changed(name).fileText.utf8)
            // readEnvelope runs no crypto, so the refusal comes before any Argon2id.
            #expect(throws: failure, "\(name)") { try EncryptedBackup.readEnvelope(fileData: data) }
        }
    }

    @Test func parallelismOtherThanOneIsRefusedWithAClearError() throws {
        // The contract: one lane. libsodium derives with 1 only.
        let edited = Data(vectors.changed("parallelism-2").fileText.utf8)
        #expect(throws: EncryptedBackup.Failure.unsupportedParallelism(2)) { try EncryptedBackup.readEnvelope(fileData: edited) }
        #expect(backupFailure(edited, passphrase: vectors.changed("parallelism-2").passphrase) == .unsupportedParallelism(2))

        // A sound file sealed with p = 2, and its right passphrase: refused here and on the
        // web for the same reason, not misread as a wrong passphrase.
        #expect(!vectors.parallelismTwo.web.opened)
        #expect(vectors.parallelismTwo.web.error == "BackupFormatError")
        #expect(vectors.parallelismTwo.web.message == EncryptedBackup.Failure.unsupportedParallelism(2).message + " Nothing was restored.")
        let sound = Data(vectors.parallelismTwo.fileText.utf8)
        #expect(backupFailure(sound, passphrase: vectors.parallelismTwo.passphrase) == .unsupportedParallelism(2))
        #expect(EncryptedBackup.Failure.unsupportedParallelism(2).message != EncryptedBackup.Failure.wrongPassphrase.message)

        // The derivation refuses it too, so no path can derive a p = 1 key for it.
        let parameters = EncryptedBackup.KDFParameters(iterations: 3, memoryKiB: 65_536, parallelism: 2)
        #expect(throws: EncryptedBackup.Failure.unsupportedParallelism(2)) {
            try EncryptedBackup.deriveKey(passphrase: PassphraseBytes("fake"), salt: Data(count: 16), parameters: parameters)
        }
    }

    @Test func truncatedFilesAreRefused() {
        #expect(backupFailure(Data(vectors.changed("file-cut").fileText.utf8), passphrase: "x") == .damaged(.unreadable))
        #expect(backupFailure(Data(vectors.changed("ciphertext-tag-only").fileText.utf8), passphrase: "x") == .damaged(.contentsMissing))
        let cut = vectors.changed("ciphertext-cut")
        #expect(backupFailure(Data(cut.fileText.utf8), passphrase: cut.passphrase) == .wrongPassphrase)
        // Cut anywhere, the file never opens.
        let file = vectors.file("ascii").fileData
        for length in [0, 1, 50, file.count / 3, file.count - 2, file.count - 1] {
            #expect(backupFailure(file.prefix(length), passphrase: vectors.file("ascii").passphrase) != nil, "\(length)")
        }
    }

    @Test func wrongPassphraseIsOneClearErrorWithNoPartialOutput() throws {
        let file = vectors.file("ascii")
        var result: Data?
        do {
            result = try EncryptedBackup.open(fileData: file.fileData, passphrase: "not the backup passphrase 01")
            Issue.record("a wrong passphrase opened the backup")
        } catch {
            #expect(error == .wrongPassphrase)
            #expect(error.message == "That passphrase did not open this backup.")
        }
        #expect(result == nil)
        // The decomposed spelling of the composed passphrase is another passphrase.
        let composed = vectors.file("composed")
        #expect(vectors.decomposedPassphrase.web.error == "BackupPassphraseError")
        #expect(backupFailure(composed.fileData, passphrase: vectors.decomposedPassphrase.passphrase) == .wrongPassphrase)
        #expect(backupFailure(file.fileData, passphrase: "") == .passphraseRequired)
        #expect(throws: EncryptedBackup.Failure.passphraseRequired) {
            try EncryptedBackup.create(payload: Data("{}".utf8), passphrase: "")
        }
    }

    /// Argon2id that fails to run (libsodium could not allocate its memory) is not a
    /// wrong passphrase. The web lets that error through too; it never says the
    /// passphrase was wrong.
    @Test func derivationThatFailsToRunIsNotAWrongPassphrase() {
        let file = vectors.file("ascii")
        var result: Data?
        do {
            result = try EncryptedBackup.open(fileData: file.fileData, passphrase: "any fake passphrase 01") { _, _, _ in
                throw Argon2Error.derivationFailed
            }
            Issue.record("a failed derivation opened the backup")
        } catch {
            #expect(error == .couldNotDeriveKey)
            #expect(error != .wrongPassphrase)
        }
        #expect(result == nil)
    }

    @Test func fileOverTheLimitIsRefusedBeforeParsing() {
        let limit = vectors.sizeLimit.maxLength
        #expect(limit == EncryptedBackup.maxFileByteCount)
        // Spaces only: if it were parsed it would fail as damaged, not as too large.
        let over = Data(repeating: 0x20, count: limit + 1)
        #expect(throws: EncryptedBackup.Failure.tooLarge) { try EncryptedBackup.readEnvelope(fileData: over) }
        #expect(EncryptedBackup.Failure.tooLarge.message == vectors.sizeLimit.over.message)
        let at = Data(repeating: 0x20, count: limit)
        #expect(throws: EncryptedBackup.Failure.damaged(.unreadable)) { try EncryptedBackup.readEnvelope(fileData: at) }
        #expect(EncryptedBackup.Failure.damaged(.unreadable).message == vectors.sizeLimit.at.message)
    }

    @Test func fileThatIsNotUTF8IsNotRead() {
        // Foundation's JSON reader would take UTF-16; the web refuses all but UTF-8 too.
        let text = vectors.file("ascii").fileText
        var utf16 = Data([0xFF, 0xFE])
        utf16.append(text.data(using: .utf16LittleEndian) ?? Data())
        #expect(backupFailure(utf16, passphrase: vectors.file("ascii").passphrase) == .damaged(.unreadable))

        // One bad byte, in a field that nothing else checks.
        var bytes = Data(text.replacingOccurrences(of: "\"createdAt\": \"", with: "\"createdAt\": \"#").utf8)
        let hash = bytes.firstIndex(of: UInt8(ascii: "#"))
        #expect(hash != nil)
        if let hash { bytes[hash] = 0xFF }
        #expect(backupFailure(bytes, passphrase: vectors.file("ascii").passphrase) == .damaged(.unreadable))

        // The same in the export inside the file.
        let export = Data(#"{"version":2,"notes":[{"title":""#.utf8) + Data([0xFF]) + Data(#"","content":""}]}"#.utf8)
        #expect(throws: BackupRestorePlan.Refusal.invalid("Invalid JSON format")) {
            try BackupRestorePlan.read(payload: export, now: Date())
        }
    }

    // MARK: Web vectors

    @Test func everyWebBackupOpensToTheSamePayload() throws {
        for file in vectors.files {
            #expect(Data(file.passphrase.utf8).hex == file.passphraseUtf8Hex, "\(file.name)")
            let payload = try EncryptedBackup.open(fileData: file.fileData, passphrase: file.passphrase)
            #expect(payload.hex == file.payloadUtf8Hex, "\(file.name)")
            // The payload is the version 2 account export.
            let object = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
            #expect(object["version"] as? Int == 2)
        }
    }

    @Test func createWritesTheSameFileByteForByte() throws {
        for file in vectors.files {
            let queue = FixedRandomQueue(hex: file.randomHex)
            let written = try EncryptedBackup.create(
                payload: unhex(file.payloadUtf8Hex),
                passphrase: file.passphrase,
                now: isoDate(file.createdAt),
                random: queue.random
            )
            #expect(queue.remaining == 0)
            #expect(String(decoding: written, as: UTF8.self) == file.fileText, "\(file.name)")
        }
    }

    @Test func everyChangedFileGetsTheWebsAnswer() throws {
        #expect(vectors.changed.count >= 30)
        for entry in vectors.changed {
            let failure = backupFailure(Data(entry.fileText.utf8), passphrase: entry.passphrase)
            #expect(!entry.web.opened, "\(entry.name)")
            let got = try #require(failure, "\(entry.name) opened")
            // The web says of two lanes that nothing was restored, too.
            let more = entry.name == "parallelism-2" ? " Nothing was restored." : ""
            #expect(got.message + more == entry.web.message, "\(entry.name)")
            #expect((got == .wrongPassphrase) == (entry.web.error == "BackupPassphraseError"), "\(entry.name)")
        }
    }
}
