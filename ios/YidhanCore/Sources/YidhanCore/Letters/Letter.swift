import CryptoKit
import Foundation

// "Share as Letter": the pure crypto and format of a share link (the share part of
// `src/lib/encryption.ts`, `createNoteShare` in `src/services/notes.ts`, `buildShareUrl`
// in `src/components/ShareModal.tsx` and `src/utils/shareRoute.ts`).
//
// A fresh 32-byte key per share, never a vault key. It lives only in the link's fragment
// (`#k=…`), which a browser never sends to the server. The token is the server's lookup
// key and is bound into the AAD, so a payload cannot be moved to another token.
//
// The `note_shares` row, expiry and the `fetch_shared_note` RPC are session 172-3's.
// `EncryptedLetter` is what goes into and comes out of that row.

/// A share token: 16 random bytes as 22 characters of unpadded base64url.
///
/// The web never decodes a token; it matches `[A-Za-z0-9_-]{22}` and uses the text as
/// typed, in the AAD and in the lookup. This does the same.
public struct LetterToken: Hashable, Sendable {
    public static let byteCount = 16
    public static let characterCount = 22

    /// The token as it appears in the link and in `note_shares.share_token`.
    public let value: String

    /// Nil unless `text` is exactly 22 characters of the base64url alphabet.
    public init?(_ text: String) {
        guard text.utf8.count == LetterToken.characterCount, text.utf8.allSatisfy(Base64URL.isAlphabet) else { return nil }
        value = text
    }

    init(randomBytes random: VaultRandom) {
        var bytes = random.bytes(LetterToken.byteCount)
        defer { bytes.wipeInPlace() }
        precondition(bytes.count == LetterToken.byteCount)
        value = Base64URL.encode(bytes)
    }
}

/// A letter's key: 32 random bytes, used as the AES-256-GCM key as they are.
///
/// Held in key memory this library zeroes. `wipe()` once the link is built or the letter
/// is read; `deinit` wipes too. The link text it makes is a `String` and cannot be
/// zeroed, which is the nature of a capability link.
public final class LetterKey: Sendable {
    public static let byteCount = 32
    /// ceil(256 / 6): unpadded base64url of 32 bytes.
    public static let fragmentCharacterCount = 43

    let storage: SecureBytes

    init(storage: SecureBytes) {
        precondition(storage.count == LetterKey.byteCount)
        self.storage = storage
    }

    convenience init(randomBytes random: VaultRandom) {
        var bytes = random.bytes(LetterKey.byteCount)
        defer { bytes.wipeInPlace() }
        precondition(bytes.count == LetterKey.byteCount)
        self.init(storage: SecureBytes(copying: bytes))
    }

    /// A new key from the system's random source.
    public static func generate() -> LetterKey {
        LetterKey(randomBytes: .system)
    }

    /// Reads the 43 characters after `#k=`. Nil for any other length, padding, or a
    /// character outside the base64url alphabet, as `SHARE_KEY_FRAGMENT_PATTERN` and
    /// `decodeShareKey` refuse them.
    public init?(fragmentText text: String) {
        guard text.utf8.count == LetterKey.fragmentCharacterCount, text.utf8.allSatisfy(Base64URL.isAlphabet) else { return nil }
        guard var bytes = Base64URL.decode(text) else { return nil }
        defer { bytes.wipeInPlace() }
        guard bytes.count == LetterKey.byteCount else { return nil }
        storage = SecureBytes(copying: bytes)
    }

    /// The key as the link carries it: 43 characters of unpadded base64url. Throws
    /// `KeyMemoryError.wiped` after a wipe.
    public func fragmentText() throws -> String {
        try storage.withBytes { Base64URL.encode($0) }
    }

    public func wipe() {
        storage.wipe()
    }

    public var isWiped: Bool { storage.isWiped }

    var symmetricKey: SymmetricKey {
        get throws { try storage.withBytes { SymmetricKey(data: $0) } }
    }
}

/// One tag as a letter carries it.
public struct LetterTag: Equatable, Sendable {
    public let name: String
    public let color: String

    public init(name: String, color: String) {
        self.name = name
        self.color = color
    }
}

/// The plaintext inside a letter (`SharePayload`): a snapshot of the note when it was
/// shared.
public struct LetterPayload: Equatable, Sendable {
    /// The only payload version there is.
    public static let currentVersion = 1

    public let title: String
    public let content: String
    public let tags: [LetterTag]
    /// ISO 8601, as `Date.prototype.toISOString` writes it.
    public let sharedAt: String

    public init(title: String, content: String, tags: [LetterTag], sharedAt: Date) {
        self.init(title: title, content: content, tags: tags, sharedAtText: VaultTime.isoString(sharedAt))
    }

    init(title: String, content: String, tags: [LetterTag], sharedAtText: String) {
        self.title = title
        self.content = content
        self.tags = tags
        sharedAt = sharedAtText
    }

    /// The bytes of `JSON.stringify(payload)` for the web's object literal, in its key
    /// order: `version`, `title`, `content`, `tags` (each `name`, `color`), `sharedAt`.
    /// `JSONEncoder` would escape `/` and not promise the order.
    func jsonBytes() -> Data {
        var out = Data()
        out.reserveCapacity(title.utf8.count + content.utf8.count + 96)
        out.append(contentsOf: Array(#"{"version":1,"title":"#.utf8))
        NoteJSON.appendQuoted(title, to: &out)
        out.append(contentsOf: Array(#","content":"#.utf8))
        NoteJSON.appendQuoted(content, to: &out)
        out.append(contentsOf: Array(#","tags":["#.utf8))
        for (index, tag) in tags.enumerated() {
            if index > 0 { out.append(UInt8(ascii: ",")) }
            out.append(contentsOf: Array(#"{"name":"#.utf8))
            NoteJSON.appendQuoted(tag.name, to: &out)
            out.append(contentsOf: Array(#","color":"#.utf8))
            NoteJSON.appendQuoted(tag.color, to: &out)
            out.append(UInt8(ascii: "}"))
        }
        out.append(contentsOf: Array(#"],"sharedAt":"#.utf8))
        NoteJSON.appendQuoted(sharedAt, to: &out)
        out.append(UInt8(ascii: "}"))
        return out
    }

    /// Reads a decrypted payload as `decryptSharePayload` does, and stricter: the web
    /// checks `version === 1`, string `title` and `content`, and an array `tags`; this
    /// also requires each tag to be `{name: string, color: string}` and `sharedAt` to be
    /// a string. Nil otherwise.
    static func decode(_ data: Data) -> LetterPayload? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let version = object["version"] as? NSNumber,
            CFGetTypeID(version) != CFBooleanGetTypeID(),
            version.doubleValue == Double(currentVersion),
            let title = object["title"] as? String,
            let content = object["content"] as? String,
            let rawTags = object["tags"] as? [Any],
            let sharedAt = object["sharedAt"] as? String
        else {
            return nil
        }
        var tags: [LetterTag] = []
        for rawTag in rawTags {
            guard
                let tag = rawTag as? [String: Any],
                let name = tag["name"] as? String,
                let color = tag["color"] as? String
            else {
                return nil
            }
            tags.append(LetterTag(name: name, color: color))
        }
        return LetterPayload(title: title, content: content, tags: tags, sharedAtText: sharedAt)
    }
}

/// A sealed letter: what `note_shares` stores in `encrypted_payload`, `iv` and
/// `encryption_version`, and what `fetch_shared_note` returns.
public struct EncryptedLetter: Equatable, Sendable {
    /// Standard base64 of `ciphertext || tag`.
    public let ciphertext: String
    /// Standard base64 of the 12-byte IV. The column is `iv`, not `encryption_iv`.
    public let iv: String
    public let version: Int

    public init(ciphertext: String, iv: String, version: Int) {
        self.ciphertext = ciphertext
        self.iv = iv
        self.version = version
    }
}

/// A new letter: the token and ciphertext for the row, the key for the link only.
public struct NewLetter: Sendable {
    public let token: LetterToken
    public let key: LetterKey
    public let encrypted: EncryptedLetter
}

public enum LetterCipher {
    /// `encryption_version` of every letter written.
    public static let encryptionVersion = 1

    public enum Failure: Error, Equatable, Sendable {
        /// `encryption_version` is not 1. Nothing was decrypted.
        case unsupportedVersion
        /// The tag did not verify: a wrong key, a wrong token, or changed bytes. Or the
        /// stored text is not base64.
        case didNotDecrypt
        /// It decrypted, and is not a payload this build reads.
        case malformedPayload
        /// The key was wiped.
        case keyWiped
    }

    /// A fresh key and token, and the payload sealed under them (`createNoteShare`
    /// without the database row). Random bytes are drawn in the web's order: key,
    /// token, IV.
    public static func create(_ payload: LetterPayload) throws -> NewLetter {
        try create(payload, random: .system)
    }

    static func create(_ payload: LetterPayload, random: VaultRandom) throws -> NewLetter {
        let key = LetterKey(randomBytes: random)
        let token = LetterToken(randomBytes: random)
        let encrypted = try encrypt(payload, token: token, key: key, iv: random.bytes(AESGCM.ivByteCount))
        return NewLetter(token: token, key: key, encrypted: encrypted)
    }

    /// Seals `payload` under `key` with AAD `share:<token>:v1` and a fresh IV
    /// (`encryptSharePayload`).
    public static func encrypt(_ payload: LetterPayload, token: LetterToken, key: LetterKey) throws -> EncryptedLetter {
        try encrypt(payload, token: token, key: key, iv: AESGCM.randomIV())
    }

    /// Not public: a caller must never choose the IV. Tests and the vector writer do.
    static func encrypt(_ payload: LetterPayload, token: LetterToken, key: LetterKey, iv: Data) throws -> EncryptedLetter {
        let symmetricKey = try key.symmetricKey
        let sealed = try AESGCM.seal(payload.jsonBytes(), key: symmetricKey, iv: iv, aad: aad(token: token))
        return EncryptedLetter(ciphertext: Base64.encode(sealed), iv: Base64.encode(iv), version: encryptionVersion)
    }

    /// Opens a letter (`decryptSharePayload`). The version is checked before any
    /// decryption, the payload's shape after.
    public static func decrypt(_ encrypted: EncryptedLetter, token: LetterToken, key: LetterKey) throws(Failure) -> LetterPayload {
        guard encrypted.version == encryptionVersion else { throw .unsupportedVersion }
        guard let symmetricKey = try? key.symmetricKey else { throw .keyWiped }
        return try decrypt(encrypted, aad: aad(token: token), key: symmetricKey)
    }

    /// Takes the AAD as bytes, so a test can show what a wrong one does.
    static func decrypt(_ encrypted: EncryptedLetter, aad: Data, key: SymmetricKey) throws(Failure) -> LetterPayload {
        guard
            let sealed = Base64.decode(encrypted.ciphertext),
            let iv = Base64.decode(encrypted.iv),
            var plaintext = try? AESGCM.open(sealed, key: key, iv: iv, aad: aad)
        else {
            throw .didNotDecrypt
        }
        defer { plaintext.wipeInPlace() }
        guard let payload = LetterPayload.decode(plaintext) else { throw .malformedPayload }
        return payload
    }

    static func aad(token: LetterToken) -> Data {
        Data("share:\(token.value):v1".utf8)
    }
}

/// The link: `<origin>/s/<token>[/<slug>]#k=<43 characters>`.
public enum LetterLink {
    /// What a link opens: the token to fetch and the key to decrypt with.
    public struct Parsed: Sendable {
        public let token: LetterToken
        public let key: LetterKey
    }

    /// Builds the link as `buildShareUrl` does. `slugTitle` nil leaves the slug out. A
    /// title whose slug is empty still gets the slash, `/s/<token>/#k=…`, as on the web;
    /// the parser accepts both.
    public static func url(origin: String, token: LetterToken, key: LetterKey, slugTitle: String?) throws -> String {
        let slug = slugTitle.map { "/" + LetterLink.slug(fromTitle: $0) } ?? ""
        return "\(origin)/s/\(token.value)\(slug)#k=\(try key.fragmentText())"
    }

    /// Reads a link's path and fragment as `parseShareRoute` does, without its
    /// session-storage fallback: nil unless the path is `/s/<22 base64url characters>`,
    /// optionally followed by `/` and anything, and the fragment is exactly
    /// `k=<43 base64url characters>`. Nothing is decrypted here.
    ///
    /// `path` is the percent-encoded path, as `location.pathname` gives it. `fragment`
    /// is what follows `#`, without the `#`.
    public static func parse(path: String, fragment: String?) -> Parsed? {
        let pathBytes = Array(path.utf8)
        let prefix = Array("/s/".utf8)
        guard pathBytes.count >= prefix.count + LetterToken.characterCount, pathBytes.starts(with: prefix) else { return nil }
        let tokenEnd = prefix.count + LetterToken.characterCount
        // `(?:\/|$)`: the token ends the path or a slash follows it.
        guard tokenEnd == pathBytes.count || pathBytes[tokenEnd] == UInt8(ascii: "/") else { return nil }
        guard let token = LetterToken(String(decoding: pathBytes[prefix.count..<tokenEnd], as: UTF8.self)) else { return nil }

        // `k=` is matched and dropped as bytes. Dropping two Characters would also drop
        // a combining mark that follows `=`, which the web's pattern refuses.
        guard let fragment, fragment.utf8.starts(with: "k=".utf8) else { return nil }
        let keyText = String(decoding: fragment.utf8.dropFirst(2), as: UTF8.self)
        guard let key = LetterKey(fragmentText: keyText) else { return nil }
        return Parsed(token: token, key: key)
    }

    /// Reads a whole link. The host is not checked, as on the web; a caller that opens
    /// links from outside the app checks it first.
    public static func parse(url: URL) -> Parsed? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        return parse(path: components.percentEncodedPath, fragment: components.percentEncodedFragment)
    }

    /// The cosmetic slug (`generateSlug` in `ShareModal.tsx`): lowercase, keep
    /// `[a-z0-9]`, whitespace and `-`, trim, whitespace runs to `-`, the first 60
    /// characters, trailing hyphens off. Lowercasing can turn a non-ASCII character
    /// into ASCII (`İ` to `i` and a combining dot, the Kelvin sign to `k`), so it runs
    /// first, as on the web.
    public static func slug(fromTitle title: String) -> String {
        let kept: [Unicode.Scalar] = title.lowercased().unicodeScalars.filter { scalar in
            switch scalar {
            case "a"..."z", "0"..."9", "-": true
            default: isECMAScriptWhitespace(scalar)
            }
        }
        // `.trim()`, then `/\s+/g` to `-`. Every scalar left is ASCII or whitespace.
        var trimmed = kept[...]
        while let first = trimmed.first, isECMAScriptWhitespace(first) { trimmed.removeFirst() }
        while let last = trimmed.last, isECMAScriptWhitespace(last) { trimmed.removeLast() }
        var out = ""
        var inWhitespace = false
        for scalar in trimmed {
            if isECMAScriptWhitespace(scalar) {
                if !inWhitespace { out.append("-") }
                inWhitespace = true
            } else {
                out.unicodeScalars.append(scalar)
                inWhitespace = false
            }
        }
        // `.slice(0, 60)` counts UTF-16 code units; every character here is ASCII.
        var sliced = String(out.prefix(60))
        while sliced.hasSuffix("-") { sliced.removeLast() }
        return sliced
    }

    /// ECMAScript's `\s` and what `trim()` removes: the same set.
    static func isECMAScriptWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0009, 0x000A, 0x000B, 0x000C, 0x000D, 0x0020, 0x00A0, 0x1680,
             0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
            true
        default:
            false
        }
    }
}

/// Unpadded base64url (`toBase64Url` and `fromBase64Url` in `src/lib/base64.ts`).
enum Base64URL {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    /// Written by hand over the bytes, so no `Data` copy of a key is made on the way.
    static func encode(_ bytes: some Collection<UInt8>) -> String {
        var out = [UInt8]()
        out.reserveCapacity((bytes.count * 4 + 2) / 3)
        var buffer: UInt32 = 0
        var bits = 0
        for byte in bytes {
            buffer = ((buffer << 8) | UInt32(byte)) & 0xFFFF
            bits += 8
            while bits >= 6 {
                bits -= 6
                out.append(alphabet[Int((buffer >> UInt32(bits)) & 0x3F)])
            }
        }
        if bits > 0 {
            out.append(alphabet[Int((buffer << UInt32(6 - bits)) & 0x3F)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// As `fromBase64Url`: swap the alphabet back, pad, and read with `atob`'s rules.
    /// Nil for a length of 4n + 1, as the web throws.
    static func decode(_ text: String) -> Data? {
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        switch standard.utf8.count % 4 {
        case 1: return nil
        case 2: standard += "=="
        case 3: standard += "="
        default: break
        }
        return Base64.decode(standard)
    }

    static func isAlphabet(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
             UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
            true
        default:
            false
        }
    }
}
