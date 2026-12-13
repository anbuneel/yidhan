import CryptoKit
import Foundation
@testable import YidhanCore

// Shared by the crypto tests. Nothing here holds a real secret: every key, salt, IV,
// passphrase and id is made up in the vector files or in the tests.

extension Data {
    init?(hex: String) {
        let digits = Array(hex.utf8)
        guard digits.count % 2 == 0 else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(digits.count / 2)
        for index in stride(from: 0, to: digits.count, by: 2) {
            guard let byte = UInt8(String(decoding: digits[index..<index + 2], as: UTF8.self), radix: 16) else { return nil }
            bytes.append(byte)
        }
        self.init(bytes)
    }

    var hex: String {
        map { byte in
            let digits = Array("0123456789abcdef".utf8)
            return String(decoding: [digits[Int(byte >> 4)], digits[Int(byte & 0x0F)]], as: UTF8.self)
        }.joined()
    }
}

extension SymmetricKey {
    var bytes: Data { withUnsafeBytes { Data($0) } }
}

/// Byte equality. Swift's `==` on `String` treats a composed and a decomposed spelling
/// as equal, which is exactly the difference these tests must see.
func sameBytes(_ lhs: String, _ rhs: String) -> Bool {
    lhs.utf8.elementsEqual(rhs.utf8)
}

func unhex(_ hex: String) -> Data {
    guard let data = Data(hex: hex) else { fatalError("not hex") }
    return data
}

func uuid(_ string: String) -> LowercaseUUID {
    guard let id = LowercaseUUID(string) else { fatalError("not a UUID") }
    return id
}

/// Changes one bit of a base64 value and returns it as base64.
func flippingBit(_ base64: String, byte index: Int) -> String {
    guard var data = Base64.decode(base64) else { fatalError("not base64") }
    let position = index < 0 ? data.count + index : index
    data[position] ^= 0x01
    return Base64.encode(data)
}

enum Fixtures {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Fixtures")

    static let webVectorsURL = directory.appendingPathComponent("web-vectors.json")
    static let swiftVectorsURL = directory.appendingPathComponent("swift-vectors.json")

    static let web: WebVectors = {
        do {
            return try JSONDecoder().decode(WebVectors.self, from: Data(contentsOf: webVectorsURL))
        } catch {
            fatalError("web-vectors.json did not load: \(error)")
        }
    }()

    /// The same file as untyped JSON, for values whose type is the point of the vector.
    /// Read once and never changed, which the compiler cannot see through `Any`.
    nonisolated(unsafe) static let webRaw: [String: Any] = {
        guard
            let data = try? Data(contentsOf: webVectorsURL),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            fatalError("web-vectors.json did not load")
        }
        return object
    }()

    /// `keyChecks.legacyVersions[*].stored`, as `JSONSerialization` gives each value, or
    /// nil where the field is absent.
    static func storedLegacyVersion(named name: String) -> Any? {
        guard
            let keyChecks = webRaw["keyChecks"] as? [String: Any],
            let versions = keyChecks["legacyVersions"] as? [[String: Any]],
            let entry = versions.first(where: { ($0["name"] as? String) == name })
        else {
            fatalError("no legacy version vector named \(name)")
        }
        return entry["stored"]
    }
}

/// `web-vectors.json`, as `scripts/crypto-vectors.mjs` writes it.
struct WebVectors: Decodable {
    struct Parameters: Decodable {
        struct Argon2: Decodable {
            let parallelism: Int
            let iterations: Int
            let memorySize: Int
            let memorySizeUnit: String
            let hashLength: Int
            let kekHashLength: Int
        }
        let argon2: Argon2
        let encryptionVersion: Int
        let keyCheckFormat: Int
    }

    struct WireFormat: Decodable {
        struct Decode: Decodable {
            let input: String
            let bytesHex: String?
        }
        struct Encode: Decodable {
            let bytesHex: String
            let encoded: String
        }
        let base64Decode: [Decode]
        let base64Encode: [Encode]
    }

    struct Keys: Decodable {
        struct Legacy: Decodable {
            let name: String
            let passphrase: String
            let passphraseUtf8Hex: String
            let salt: String
            let encryptionKeyHex: String
            let hashKeyHex: String
        }
        struct KEK: Decodable {
            let name: String
            let passphrase: String
            let passphraseUtf8Hex: String
            let kekSalt: String
            let kekHex: String
        }
        struct Wrap: Decodable {
            let name: String
            let userId: String
            let wrapVersion: Int
            let kekHex: String
            let masterKeyHex: String
            let wrappedKey: String
            let wrapIv: String
        }
        let legacy: [Legacy]
        let kek: [KEK]
        let vaultWrap: [Wrap]
    }

    struct KeyChecks: Decodable {
        struct Sealed: Decodable {
            let name: String
            let format: Int
            let userId: String
            let encryptionKeyHex: String
            let keyCheck: String
            let keyCheckIv: String
        }
        struct LegacyVersion: Decodable {
            let name: String
            let present: Bool
            let format: Int?
        }
        struct VaultCase: Decodable {
            struct Vault: Decodable {
                let version: Int
                let wrapVersion: Int
                let kekSalt: String
                let wrappedKey: String
                let wrapIv: String
                let keyCheck: String
                let keyCheckIv: String
                let keyCheckVersion: Int
                let migratedAt: String
            }
            let name: String
            let userId: String
            let passphrase: String
            let passphraseUtf8Hex: String
            let legacySalt: String
            let masterKeyHex: String
            let vault: Vault
        }
        let sealed: [Sealed]
        let legacyVersions: [LegacyVersion]
        let vaults: [VaultCase]
    }

    struct Notes: Decodable {
        struct Encrypted: Decodable {
            let name: String
            let noteId: String
            let userId: String
            let title: String
            let content: String
            let plaintextJsonHex: String
            let ciphertext: String
            let iv: String
            let contentHash: String
            let version: Int
        }
        struct LoneSurrogate: Decodable {
            let name: String
            let noteId: String
            let userId: String
            let plaintextJsonHex: String
            let ciphertext: String
            let iv: String
            let contentHash: String
            let version: Int
        }
        struct Title: Decodable {
            let name: String
            let input: String
            let inputUtf16Length: Int
            let output: String?
        }
        struct ContentLength: Decodable {
            let name: String
            let unit: String
            let count: Int
            let utf16Length: Int
            let accepted: Bool
        }
        let masterKeyHex: String
        let maxTitleUtf16Length: Int
        let maxContentUtf16Length: Int
        let encrypted: [Encrypted]
        let loneSurrogate: [LoneSurrogate]
        let titles: [Title]
        let contentLengths: [ContentLength]
    }

    let parameters: Parameters
    let wireFormat: WireFormat
    let keys: Keys
    let keyChecks: KeyChecks
    let notes: Notes
    // Session 165-2. The types are in Vault/VaultTestKit.swift.
    let recoveryKeyText: RecoveryKeyTextVectors
    let passphrasePolicy: PassphrasePolicyVectors
    let vault: VaultVectors
}

extension WebVectors.Notes {
    var masterKey: MasterKey {
        guard let key = try? MasterKey(bytes: unhex(masterKeyHex)) else { fatalError("bad master key vector") }
        return key
    }

    func note(named name: String) -> Encrypted {
        guard let note = encrypted.first(where: { $0.name == name }) else { fatalError("no note vector named \(name)") }
        return note
    }
}

extension WebVectors.Notes.Encrypted {
    var fields: StoredNoteFields {
        StoredNoteFields(
            title: "",
            content: "",
            encryptedPayload: ciphertext,
            encryptionIv: iv,
            encryptionVersion: version,
            contentHash: contentHash
        )
    }
}
