import Foundation
@testable import YidhanCore

/// The letters and backups parts of `swift-vectors.json`, built by the Swift code with
/// fixed fake bytes. `src/lib/__tests__/swiftVectors.test.ts` opens each one with the
/// web code: every letter decrypts and its link parses, every backup opens.
///
/// The inputs are the web vector file's, so both directions cover the same text.
extension SwiftVectors {
    static let letterOrigin = "https://fake-swift-letters.example"
    static let letterSharedAt = "2026-12-13T11:45:30.125Z"
    static let backupCreatedAt = "2026-12-13T12:00:00.000Z"

    static func letters() throws -> [String: Any] {
        let web = Fixtures.web.letters
        let letters: [[String: Any]] = try web.letters.map { input in
            let payload = LetterPayload(
                title: input.title,
                content: input.content,
                tags: input.tags.map { LetterTag(name: $0.name, color: $0.color) },
                sharedAt: isoDate(letterSharedAt)
            )
            let created = try LetterCipher.create(payload, random: .labelled("swift-letter:\(input.name)"))
            return [
                "name": input.name,
                "title": input.title,
                "content": input.content,
                "tags": input.tags.map { ["name": $0.name, "color": $0.color] },
                "sharedAt": payload.sharedAt,
                "token": created.token.value,
                "keyHex": created.key.storage.rawContentsForTesting().hex,
                "keyFragment": try created.key.fragmentText(),
                "encryptedPayload": created.encrypted.ciphertext,
                "iv": created.encrypted.iv,
                "encryptionVersion": created.encrypted.version,
                "linkWithSlug": try LetterLink.url(origin: letterOrigin, token: created.token, key: created.key, slugTitle: input.title),
                "linkWithoutSlug": try LetterLink.url(origin: letterOrigin, token: created.token, key: created.key, slugTitle: nil),
            ]
        }
        return ["origin": letterOrigin, "letters": letters]
    }

    static func backups() throws -> [String: Any] {
        let web = Fixtures.web.backups
        let payload = unhex(web.file("ascii").payloadUtf8Hex)
        let passphrases: [(name: String, passphrase: String)] = [
            ("ascii", "fake swift backup passphrase 01"),
            ("non-latin-and-emoji", "\u{BAE}\u{BCA}\u{BB4}\u{BBF} \u{1F511} fake swift backup"),
        ]
        // The third file holds the phone's own account export (`AccountBackupWriter`),
        // not the web's payload, so the web is checked against what the phone writes.
        let small = SwiftBackupFixtures.cases[0]
        let phonePayload = try AccountBackupWriter.payloads(
            small.notes, exportedAt: isoDate(backupCreatedAt), limits: .web, isCancelled: { false }
        ).parts[0].data
        let entries: [(name: String, passphrase: String, payload: Data)] =
            passphrases.map { ($0.name, $0.passphrase, Data(payload)) }
            + [("phone-account-export", "fake swift account backup passphrase 03", phonePayload)]
        let files: [[String: Any]] = try entries.map { entry in
            let file = try EncryptedBackup.create(
                payload: entry.payload,
                passphrase: entry.passphrase,
                now: isoDate(backupCreatedAt),
                random: .labelled("swift-backup:\(entry.name)")
            )
            return [
                "name": entry.name,
                "passphrase": entry.passphrase,
                "passphraseUtf8Hex": Data(entry.passphrase.utf8).hex,
                "payloadUtf8Hex": entry.payload.hex,
                "fileText": String(decoding: file, as: UTF8.self),
            ]
        }
        return ["files": files]
    }
}

private extension Array where Element == UInt8 {
    var hex: String { Data(self).hex }
}
