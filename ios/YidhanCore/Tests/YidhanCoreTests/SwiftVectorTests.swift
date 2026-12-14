import CryptoKit
import Foundation
import Testing
@testable import YidhanCore

/// Writes `swift-vectors.json`: what the Swift crypto core produces, for the web to read.
/// The vault part is built in `Vault/VaultSwiftVectors.swift`.
/// `src/lib/__tests__/swiftVectors.test.ts` decrypts and re-derives every entry with the
/// web code.
///
/// The file is committed. `swiftVectorsFileIsCurrent` fails when it no longer matches
/// what this code produces. To rewrite it:
///
///     YIDHAN_WRITE_SWIFT_VECTORS=1 swift test --filter swiftVectorsFileIsCurrent
///
/// The inputs (note text, titles, stored key-check versions) are the web vector file's,
/// so both directions cover the same cases. Keys, salts and IVs are fixed fake bytes.
enum SwiftVectors {
    static let userId = uuid("0a0b0c0d-1111-4222-8333-444455556666")
    static let otherUserId = uuid("0a0b0c0d-1111-4222-8333-44445555ffff")
    static let noteId = uuid("f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0001")

    /// `count` fixed bytes for a label. Not random: SHA-256 of the label, stretched.
    static func fakeBytes(_ label: String, _ count: Int) -> Data {
        var out = Data()
        var block = 0
        while out.count < count {
            out.append(contentsOf: SHA256.hash(data: Data("yidhan-fake-swift-vector:\(label):\(block)".utf8)))
            block += 1
        }
        return out.prefix(count)
    }

    static func build() async throws -> [String: Any] {
        let web = Fixtures.web

        // Wire format
        let base64Lengths = [0, 1, 2, 3, 4, 5, 12, 16, 31, 32, 33, 64, 80]
        var base64: [[String: Any]] = base64Lengths.map { count in
            let bytes = fakeBytes("base64:\(count)", count)
            return ["bytesHex": bytes.hex, "encoded": Base64.encode(bytes)]
        }
        let allBytes = Data((0...255).map { UInt8($0) })
        base64.append(["bytesHex": allBytes.hex, "encoded": Base64.encode(allBytes)])

        // Keys
        let passphrases: [(name: String, passphrase: String)] = [
            ("ascii", "fake swift passphrase 01"),
            ("composed", "caf\u{E9} fake swift passphrase"),
            ("decomposed", "cafe\u{301} fake swift passphrase"),
            ("non-latin-and-emoji", "\u{BAF}\u{BBF}\u{BA4}\u{BA9}\u{BCD} \u{1F511} fake"),
        ]
        let sharedSalt = fakeBytes("legacy-salt", 16)
        let legacy: [[String: Any]] = try passphrases.map { entry in
            let master = try KeyDerivation.legacyMasterKey(passphrase: entry.passphrase, salt: sharedSalt)
            return [
                "name": entry.name,
                "passphrase": entry.passphrase,
                "passphraseUtf8Hex": Data(entry.passphrase.utf8).hex,
                "salt": Base64.encode(sharedSalt),
                "encryptionKeyHex": try master.encryptionKey.bytes.hex,
                "hashKeyHex": try master.hashKey.bytes.hex,
            ]
        }
        let kekSalt = fakeBytes("kek-salt", 16)
        let kek: [[String: Any]] = try passphrases.prefix(2).map { entry in
            let key = try KeyDerivation.keyEncryptionKey(passphrase: entry.passphrase, kekSalt: kekSalt)
            return [
                "name": entry.name,
                "passphrase": entry.passphrase,
                "passphraseUtf8Hex": Data(entry.passphrase.utf8).hex,
                "kekSalt": Base64.encode(kekSalt),
                "kekHex": key.bytes.hex,
            ]
        }
        let wraps: [(name: String, userId: LowercaseUUID, wrapVersion: Int)] = [
            ("first-wrap", userId, 1), ("later-wrap", userId, 12), ("other-user", otherUserId, 1),
        ]
        let vaultWrap: [[String: Any]] = try wraps.map { entry in
            let kekBytes = fakeBytes("wrap-kek:\(entry.name)", 32)
            let master = try MasterKey(bytes: fakeBytes("wrap-master:\(entry.name)", 64))
            let wrapped = try VaultWrap.wrap(
                master,
                kek: SymmetricKey(data: kekBytes),
                userId: entry.userId,
                wrapVersion: entry.wrapVersion,
                iv: fakeBytes("wrap-iv:\(entry.name)", 12)
            )
            return [
                "name": entry.name,
                "userId": entry.userId.value,
                "wrapVersion": entry.wrapVersion,
                "kekHex": kekBytes.hex,
                "masterKeyHex": master.bytes.hex,
                "wrappedKey": wrapped.wrappedKey,
                "wrapIv": wrapped.wrapIv,
            ]
        }

        // Key checks
        let sealed: [[String: Any]] = try [("v2", userId), ("v2-other-user", otherUserId)].map { name, user in
            let keyBytes = fakeBytes("key-check-key:\(name)", 32)
            let check = try KeyCheck.create(key: SymmetricKey(data: keyBytes), userId: user, iv: fakeBytes("key-check-iv:\(name)", 12))
            return [
                "name": name,
                "format": check.format.rawValue,
                "userId": user.value,
                "encryptionKeyHex": keyBytes.hex,
                "keyCheck": check.keyCheck,
                "keyCheckIv": check.keyCheckIv,
            ]
        }
        let legacyVersions: [[String: Any]] = web.keyChecks.legacyVersions.map { vector in
            let stored = vector.present ? Fixtures.storedLegacyVersion(named: vector.name) : nil
            var entry: [String: Any] = ["name": vector.name, "present": vector.present]
            if vector.present { entry["stored"] = stored ?? NSNull() }
            entry["format"] = KeyCheckFormat.ofLegacyKeyCheck(storedVersion: stored).map { $0.rawValue as Any } ?? NSNull()
            return entry
        }

        // Notes
        let master = try MasterKey(bytes: fakeBytes("note-master", 64))
        let encrypted: [[String: Any]] = try web.notes.encrypted.map { note in
            // The Swift encrypt takes only a validated note, so a title is trimmed first.
            let validated = try ValidatedNote(title: note.title, content: note.content)
            let result = try NoteCipher.encrypt(validated, noteId: noteId, userId: userId, keys: master, iv: fakeBytes("note-iv:\(note.name)", 12))
            return [
                "name": note.name,
                "noteId": noteId.value,
                "userId": userId.value,
                "title": validated.title,
                "content": validated.content,
                "plaintextJsonHex": NoteJSON.encode(title: validated.title, content: validated.content).hex,
                "ciphertext": result.ciphertext,
                "iv": result.iv,
                "contentHash": result.contentHash,
                "version": result.version,
            ]
        }
        let titles: [[String: Any]] = web.notes.titles.map { vector in
            let output = try? NoteValidation.validatedTitle(vector.input)
            return ["name": vector.name, "input": vector.input, "output": output.map { $0 as Any } ?? NSNull()]
        }

        return [
            "about": [
                "Golden vectors written by the Swift crypto core. Do not edit.",
                "Rewrite with: YIDHAN_WRITE_SWIFT_VECTORS=1 swift test --filter swiftVectorsFileIsCurrent",
                "Every passphrase, key, salt, IV and id in this file is fake.",
            ],
            "wireFormat": ["base64": base64],
            "keys": ["legacy": legacy, "kek": kek, "vaultWrap": vaultWrap],
            "keyChecks": ["sealed": sealed, "legacyVersions": legacyVersions],
            "notes": ["masterKeyHex": master.bytes.hex, "encrypted": encrypted, "titles": titles],
            "vault": try await vault(),
            "letters": try letters(),
            "backups": try backups(),
        ]
    }

    /// Pretty JSON with sorted keys and every character outside printable ASCII escaped,
    /// so no tool re-encodes or normalises the file.
    static func serialize(_ object: Any) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        var out = ""
        for unit in String(decoding: data, as: UTF8.self).utf16 {
            if unit >= 0x7F {
                out += "\\u" + String(unit, radix: 16).leftPadded(to: 4)
            } else {
                out.unicodeScalars.append(Unicode.Scalar(UInt8(unit)))
            }
        }
        return Data((out + "\n").utf8)
    }
}

private extension String {
    func leftPadded(to count: Int) -> String {
        String(repeating: "0", count: Swift.max(0, count - self.count)) + self
    }
}

@Suite("Swift vectors")
struct SwiftVectorTests {
    @Test func swiftVectorsFileIsCurrent() async throws {
        let fresh = try SwiftVectors.serialize(await SwiftVectors.build())

        if ProcessInfo.processInfo.environment["YIDHAN_WRITE_SWIFT_VECTORS"] == "1" {
            try fresh.write(to: Fixtures.swiftVectorsURL)
            print("Wrote \(Fixtures.swiftVectorsURL.path)")
            return
        }

        // Compared after the same round trip, so a Foundation that prints JSON with
        // different spacing does not make the file look stale.
        let committed = try JSONSerialization.jsonObject(with: Data(contentsOf: Fixtures.swiftVectorsURL))
        let freshObject = try JSONSerialization.jsonObject(with: fresh)
        let same = try SwiftVectors.serialize(committed) == SwiftVectors.serialize(freshObject)
        #expect(same, "swift-vectors.json is stale. Run: YIDHAN_WRITE_SWIFT_VECTORS=1 swift test --filter swiftVectorsFileIsCurrent")
    }

    @Test func buildingTwiceGivesTheSameFile() async throws {
        let first = try SwiftVectors.serialize(await SwiftVectors.build())
        let second = try SwiftVectors.serialize(await SwiftVectors.build())
        #expect(first == second)
    }

    @Test func swiftVectorsOpenInSwift() throws {
        // A self-check before the web reads the file: what was written opens here too.
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: Fixtures.swiftVectorsURL)) as? [String: Any])
        let notes = try #require(object["notes"] as? [String: Any])
        let master = try MasterKey(bytes: unhex(try #require(notes["masterKeyHex"] as? String)))
        let encrypted = try #require(notes["encrypted"] as? [[String: Any]])
        #expect(encrypted.count == Fixtures.web.notes.encrypted.count)
        for note in encrypted {
            let opened = try NoteCipher.decrypt(
                ciphertext: try #require(note["ciphertext"] as? String),
                iv: try #require(note["iv"] as? String),
                noteId: uuid(try #require(note["noteId"] as? String)),
                userId: uuid(try #require(note["userId"] as? String)),
                key: try master.encryptionKey
            )
            #expect(sameBytes(opened.title, try #require(note["title"] as? String)))
            #expect(sameBytes(opened.content, try #require(note["content"] as? String)))
        }
    }
}
