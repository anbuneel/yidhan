import CryptoKit
import Foundation
import Testing
@testable import YidhanCore

/// Letters: where they must not open first, then the web's vectors.
@Suite("Letters")
struct LetterTests {
    let vectors = Fixtures.web.letters

    // MARK: Where it should not fire

    @Test func letterDoesNotOpenUnderAnotherToken() throws {
        let letter = vectors.letter("plain")
        let other = try #require(LetterToken(vectors.letter("escapes").token))
        #expect(throws: LetterCipher.Failure.didNotDecrypt) {
            try LetterCipher.decrypt(letter.encrypted, token: other, key: letter.key)
        }
        // One character of the token changed.
        var characters = Array(letter.token)
        characters[0] = characters[0] == "A" ? "B" : "A"
        let nearby = try #require(LetterToken(String(characters)))
        #expect(throws: LetterCipher.Failure.didNotDecrypt) {
            try LetterCipher.decrypt(letter.encrypted, token: nearby, key: letter.key)
        }
    }

    @Test func letterDoesNotOpenWithAV2AAD() throws {
        let letter = vectors.letter("plain")
        let key = try letter.key.symmetricKey
        let rightAAD = LetterCipher.aad(token: letter.letterToken)
        #expect(throws: Never.self) { try LetterCipher.decrypt(letter.encrypted, aad: rightAAD, key: key) }
        for wrong in ["share:\(letter.token):v2", "share:\(letter.token)", "\(letter.token)", "share:\(letter.token.lowercased()):v1"] {
            #expect(throws: LetterCipher.Failure.didNotDecrypt, "\(wrong)") {
                try LetterCipher.decrypt(letter.encrypted, aad: Data(wrong.utf8), key: key)
            }
        }
    }

    @Test func letterDoesNotOpenWithAKeyOneBitOff() throws {
        let letter = vectors.letter("plain")
        for byte in [0, 15, 31] {
            var bytes = unhex(letter.keyHex)
            bytes[byte] ^= 0x01
            let key = LetterKey(storage: SecureBytes(copying: bytes))
            #expect(throws: LetterCipher.Failure.didNotDecrypt, "byte \(byte)") {
                try LetterCipher.decrypt(letter.encrypted, token: letter.letterToken, key: key)
            }
        }
    }

    @Test func changedCiphertextOrIvDoesNotOpen() throws {
        let letter = vectors.letter("plain")
        let changedCiphertext = EncryptedLetter(ciphertext: flippingBit(letter.encryptedPayload, byte: 0), iv: letter.iv, version: 1)
        let changedTag = EncryptedLetter(ciphertext: flippingBit(letter.encryptedPayload, byte: -1), iv: letter.iv, version: 1)
        let changedIv = EncryptedLetter(ciphertext: letter.encryptedPayload, iv: flippingBit(letter.iv, byte: 0), version: 1)
        let notBase64 = EncryptedLetter(ciphertext: "not base64!", iv: letter.iv, version: 1)
        for encrypted in [changedCiphertext, changedTag, changedIv, notBase64] {
            #expect(throws: LetterCipher.Failure.didNotDecrypt) {
                try LetterCipher.decrypt(encrypted, token: letter.letterToken, key: letter.key)
            }
        }
    }

    @Test func anotherEncryptionVersionIsRefusedBeforeDecrypting() throws {
        let letter = vectors.letter("plain")
        for version in [0, 2, -1] {
            let encrypted = EncryptedLetter(ciphertext: letter.encryptedPayload, iv: letter.iv, version: version)
            #expect(throws: LetterCipher.Failure.unsupportedVersion) {
                try LetterCipher.decrypt(encrypted, token: letter.letterToken, key: letter.key)
            }
        }
    }

    @Test func wipedLetterKeyOpensNothingAndSealsNothing() throws {
        let letter = vectors.letter("plain")
        let key = letter.key
        key.wipe()
        #expect(key.storage.rawContentsForTesting().allSatisfy { $0 == 0 })
        #expect(throws: LetterCipher.Failure.keyWiped) { try LetterCipher.decrypt(letter.encrypted, token: letter.letterToken, key: key) }
        #expect(throws: KeyMemoryError.wiped) { try LetterCipher.encrypt(letter.payload, token: letter.letterToken, key: key) }
        #expect(throws: KeyMemoryError.wiped) { try key.fragmentText() }
        #expect(throws: KeyMemoryError.wiped) {
            try LetterLink.url(origin: vectors.origin, token: letter.letterToken, key: key, slugTitle: nil)
        }
    }

    @Test func malformedPayloadsAreRefusedAfterDecrypting() throws {
        let token = try #require(LetterToken("AAAAAAAAAAAAAAAAAAAAAA"))
        let key = LetterKey(storage: SecureBytes(copying: Data(repeating: 0x11, count: 32)))
        let iv = Data(repeating: 0x22, count: 12)
        let blobs = [
            #"{"version":2,"title":"t","content":"c","tags":[],"sharedAt":"s"}"#,
            #"{"version":"1","title":"t","content":"c","tags":[],"sharedAt":"s"}"#,
            #"{"version":true,"title":"t","content":"c","tags":[],"sharedAt":"s"}"#,
            #"{"title":"t","content":"c","tags":[],"sharedAt":"s"}"#,
            #"{"version":1,"title":1,"content":"c","tags":[],"sharedAt":"s"}"#,
            #"{"version":1,"title":"t","content":null,"tags":[],"sharedAt":"s"}"#,
            #"{"version":1,"title":"t","content":"c","tags":{},"sharedAt":"s"}"#,
            #"{"version":1,"title":"t","content":"c","tags":["fake"],"sharedAt":"s"}"#,
            #"{"version":1,"title":"t","content":"c","tags":[{"name":"n"}],"sharedAt":"s"}"#,
            #"{"version":1,"title":"t","content":"c","tags":[]}"#,
            #"{"version":1,"title":"\ud800","content":"c","tags":[],"sharedAt":"s"}"#,
            "[]",
            "not json",
        ]
        for blob in blobs {
            let sealed = try AESGCM.seal(Data(blob.utf8), key: try key.symmetricKey, iv: iv, aad: LetterCipher.aad(token: token))
            let encrypted = EncryptedLetter(ciphertext: Base64.encode(sealed), iv: Base64.encode(iv), version: 1)
            #expect(throws: LetterCipher.Failure.malformedPayload, "\(blob)") { try LetterCipher.decrypt(encrypted, token: token, key: key) }
        }
        // The same shape with the right types opens, so the cases above fail on the type.
        let good = #"{"version":1,"title":"t","content":"c","tags":[{"name":"n","color":"c"}],"sharedAt":"s"}"#
        let sealed = try AESGCM.seal(Data(good.utf8), key: try key.symmetricKey, iv: iv, aad: LetterCipher.aad(token: token))
        let opened = try LetterCipher.decrypt(EncryptedLetter(ciphertext: Base64.encode(sealed), iv: Base64.encode(iv), version: 1), token: token, key: key)
        #expect(opened.tags == [LetterTag(name: "n", color: "c")])
    }

    @Test func linksTheWebRefusesAreRefusedBeforeAnyDecryption() {
        // Every link the web reads without a key (it would fall back to session storage,
        // which the app has none of) or reads as no share at all, Swift refuses whole.
        for link in vectors.links where link.result == nil || link.result?.keyHex.isEmpty == true {
            #expect(LetterLink.parse(path: link.pathname, fragment: link.fragment) == nil, "\(link.name)")
        }
        let names = Set(vectors.links.filter { $0.result == nil || $0.result?.keyHex.isEmpty == true }.map(\.name))
        for required in ["key-42", "key-44", "key-padded", "key-padded-to-44", "key-after-combining-mark", "token-plus", "token-padding", "token-dot", "token-21", "token-23"] {
            #expect(names.contains(required), "\(required) must be a refused vector")
        }
    }

    @Test func tokenAndKeyTextOutsideTheAlphabetIsRefused() {
        let good = vectors.letter("plain")
        #expect(LetterToken(good.token) != nil)
        #expect(LetterToken(good.token + "=") == nil)
        #expect(LetterToken(String(good.token.dropLast()) + "/") == nil)
        #expect(LetterToken(String(good.token.dropLast()) + "\u{E9}") == nil)
        #expect(LetterToken("") == nil)
        #expect(LetterKey(fragmentText: good.keyFragment) != nil)
        #expect(LetterKey(fragmentText: String(good.keyFragment.dropLast()) + "=") == nil)
        #expect(LetterKey(fragmentText: String(good.keyFragment.dropLast()) + "+") == nil)
        #expect(LetterKey(fragmentText: " " + String(good.keyFragment.dropLast())) == nil)
        #expect(LetterKey(fragmentText: String(good.keyFragment.dropLast())) == nil)
        #expect(LetterKey(fragmentText: good.keyFragment + "A") == nil)
        // `k=` is matched as bytes and must be dropped as bytes: a combining mark after
        // `=` is one Character with it.
        #expect(LetterLink.parse(path: "/s/\(good.token)", fragment: "k=\u{0301}" + good.keyFragment) == nil)
        #expect(LetterLink.parse(path: "/s/\(good.token)", fragment: "k=" + good.keyFragment) != nil)
    }

    // MARK: Web vectors

    @Test func everyWebLetterOpens() throws {
        #expect(vectors.letters.count >= 4)
        for letter in vectors.letters {
            let opened = try LetterCipher.decrypt(letter.encrypted, token: letter.letterToken, key: letter.key)
            #expect(sameBytes(opened.title, letter.title), "\(letter.name)")
            #expect(sameBytes(opened.content, letter.content), "\(letter.name)")
            #expect(opened.tags == letter.payload.tags, "\(letter.name)")
            #expect(sameBytes(opened.sharedAt, letter.sharedAt), "\(letter.name)")
        }
    }

    @Test func payloadIsTheBytesJSONStringifyWrites() {
        for letter in vectors.letters {
            #expect(letter.payload.jsonBytes().hex == letter.payloadUtf8Hex, "\(letter.name)")
        }
    }

    @Test func createDrawsInTheWebsOrderAndSealsTheSameBytes() throws {
        for letter in vectors.letters {
            let queue = FixedRandomQueue(hex: letter.randomHex)
            let created = try LetterCipher.create(letter.payload, random: queue.random)
            #expect(queue.remaining == 0, "\(letter.name)")
            #expect(created.token.value == letter.token, "\(letter.name)")
            #expect(try created.key.fragmentText() == letter.keyFragment, "\(letter.name)")
            #expect(created.encrypted == letter.encrypted, "\(letter.name)")
        }
    }

    @Test func sharedAtIsWrittenAsToISOString() {
        let letter = vectors.letter("plain")
        let payload = LetterPayload(title: letter.title, content: letter.content, tags: [], sharedAt: isoDate(letter.sharedAt))
        #expect(payload.sharedAt == letter.sharedAt)
    }

    @Test func linksAreBuiltAsTheWebBuildsThem() throws {
        for letter in vectors.letters {
            #expect(try LetterLink.url(origin: vectors.origin, token: letter.letterToken, key: letter.key, slugTitle: letter.title) == letter.linkWithSlug, "\(letter.name)")
            #expect(try LetterLink.url(origin: vectors.origin, token: letter.letterToken, key: letter.key, slugTitle: nil) == letter.linkWithoutSlug, "\(letter.name)")
        }
    }

    @Test func linksParseAsTheWebParsesThem() throws {
        for link in vectors.links {
            let parsed = LetterLink.parse(path: link.pathname, fragment: link.fragment)
            guard let expected = link.result, !expected.keyHex.isEmpty else {
                #expect(parsed == nil, "\(link.name)")
                continue
            }
            let got = try #require(parsed, "\(link.name)")
            #expect(got.token.value == expected.token, "\(link.name)")
            #expect(got.key.storage.rawContentsForTesting() == Array(unhex(expected.keyHex)), "\(link.name)")
        }
    }

    @Test func wholeLinksParseThroughURL() throws {
        for letter in vectors.letters {
            for text in [letter.linkWithSlug, letter.linkWithoutSlug] {
                let url = try #require(URL(string: text))
                let parsed = try #require(LetterLink.parse(url: url), "\(text)")
                #expect(parsed.token.value == letter.token)
                #expect(try parsed.key.fragmentText() == letter.keyFragment)
            }
        }
    }

    @Test func slugsMatchTheWeb() {
        #expect(vectors.slugs.count >= 15)
        for vector in vectors.slugs {
            #expect(LetterLink.slug(fromTitle: vector.title) == vector.slug, "\(vector.title.debugDescription)")
        }
    }
}
