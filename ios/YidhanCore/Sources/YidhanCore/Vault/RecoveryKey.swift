import CryptoKit
import Foundation

/// A recovery key: 32 random bytes that are an AES-256-GCM key as they are, with no
/// Argon2id in front (`src/lib/recoveryKey.ts`, `src/lib/recoveryKeyFormat.ts`).
///
/// It is shown once as text and never stored, sent or logged. Only the wrap it makes,
/// `vault.recoveryWrap`, is written.
///
/// The bytes are in key memory this library zeroes (`SecureBytes`), shared by every copy
/// of this value: `wipe()` on one copy wipes them all, and the last copy to go wipes
/// them on `deinit`. The text it shows is a `String` and cannot be zeroed.
public struct RecoveryKey: Sendable {
    public static let byteCount = 32
    /// ceil(256 / 5). The last character carries one bit of key and four zero bits.
    static let characterCount = 52
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".utf8)

    let storage: SecureBytes

    init?(bytes: Data) {
        guard bytes.count == RecoveryKey.byteCount else { return nil }
        storage = SecureBytes(copying: bytes)
    }

    /// A new key from the system's random source.
    public static func generate() -> RecoveryKey {
        RecoveryKey(randomBytes: VaultRandom.system)
    }

    init(randomBytes random: VaultRandom) {
        var bytes = random.bytes(RecoveryKey.byteCount)
        defer { bytes.wipeInPlace() }
        precondition(bytes.count == RecoveryKey.byteCount)
        storage = SecureBytes(copying: bytes)
    }

    /// Zeroes the key, for every copy of this value. Its text reads as empty after.
    public func wipe() {
        storage.wipe()
    }

    public var isWiped: Bool { storage.isWiped }

    /// Tests and the vector writer only, as `MasterKey.bytes`.
    var bytes: Data { Data(storage.rawContentsForTesting()) }

    /// CryptoKit's copy, for one call. Throws `KeyMemoryError.wiped` after a wipe.
    var symmetricKey: SymmetricKey {
        get throws { try storage.withBytes { SymmetricKey(data: $0) } }
    }

    /// RFC 4648 base32 without padding, in groups of four joined by hyphens:
    /// `ABCD-EFGH-…`, 13 groups. Empty after a wipe.
    public var text: String {
        (try? storage.withBytes { RecoveryKey.format($0) }) ?? ""
    }

    private static func format(_ bytes: UnsafeRawBufferPointer) -> String {
        var out = [UInt8]()
        defer { out.wipeInPlace() }
        out.reserveCapacity(RecoveryKey.characterCount + 12)
        var buffer: UInt32 = 0
        var bits = 0
        var written = 0
        func append(_ value: UInt32) {
            if written > 0, written % 4 == 0 { out.append(UInt8(ascii: "-")) }
            out.append(RecoveryKey.alphabet[Int(value & 31)])
            written += 1
        }
        for byte in bytes {
            buffer = ((buffer << 8) | UInt32(byte)) & 0xFFF
            bits += 8
            while bits >= 5 {
                append(buffer >> UInt32(bits - 5))
                bits -= 5
            }
        }
        if bits > 0 {
            append(buffer << UInt32(5 - bits))
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// Reads a typed or pasted key as `parseRecoveryKey` does. Case, whitespace and
    /// hyphens do not matter, and `0`, `1`, `8` are read as `O`, `I`, `B`. Nil for
    /// anything that is not exactly one 32-byte key.
    ///
    /// The format has no checksum. The only redundancy is the last character's four
    /// spare bits, which must be zero. A typo that stays inside the alphabet parses as a
    /// different key, and that key does not open the vault.
    public init?(text: String) {
        // JavaScript's `toUpperCase` and Swift's `uppercased()` are both the Unicode
        // default mapping, independent of locale: a Turkish locale does not turn `i`
        // into a dotted capital.
        var cleaned = [UInt8]()
        defer { cleaned.wipeInPlace() }
        for scalar in text.uppercased().unicodeScalars {
            if RecoveryKey.isIgnored(scalar) { continue }
            switch scalar {
            case "0": cleaned.append(UInt8(ascii: "O"))
            case "1": cleaned.append(UInt8(ascii: "I"))
            case "8": cleaned.append(UInt8(ascii: "B"))
            default:
                // Anything outside ASCII is never in the alphabet.
                guard scalar.isASCII else { return nil }
                cleaned.append(UInt8(scalar.value))
            }
        }
        guard cleaned.count == RecoveryKey.characterCount else { return nil }

        var out = [UInt8]()
        out.reserveCapacity(RecoveryKey.byteCount)
        defer { out.wipeInPlace() }
        var buffer: UInt32 = 0
        var bits = 0
        for character in cleaned {
            guard let value = RecoveryKey.alphabet.firstIndex(of: character) else { return nil }
            buffer = ((buffer << 5) | UInt32(value)) & 0xFFF
            bits += 5
            if bits >= 8 {
                out.append(UInt8((buffer >> UInt32(bits - 8)) & 0xFF))
                bits -= 8
            }
        }
        // 52 characters hold 260 bits: 256 of key and four that must be zero.
        guard out.count == RecoveryKey.byteCount, buffer & ((1 << UInt32(bits)) - 1) == 0 else { return nil }
        storage = SecureBytes(copying: out)
    }

    /// Whether two typed keys are the same key. False when either does not parse.
    public static func textsMatch(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = RecoveryKey(text: lhs), let right = RecoveryKey(text: rhs) else { return false }
        return left.storage.constantTimeEquals(right.storage)
    }

    /// The web strips `/[\s-]+/g`: ECMAScript whitespace and the ASCII hyphen. An en
    /// dash is not a hyphen and is refused.
    private static func isIgnored(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x002D,                                 // hyphen-minus
             0x0009, 0x000A, 0x000B, 0x000C, 0x000D, // tab, LF, VT, FF, CR
             0x0020, 0x00A0, 0x1680,                 // space, no-break space, ogham space
             0x2000...0x200A,                        // en quad to hair space
             0x2028, 0x2029,                         // line and paragraph separators
             0x202F, 0x205F, 0x3000,                 // narrow no-break, math, ideographic
             0xFEFF:                                 // byte order mark
            true
        default:
            false
        }
    }
}

/// `wrap(RK, K)`: the 64-byte `K` under AES-256-GCM with the recovery key as the key and
/// AAD `vault-recovery:<userId>:<recoveryVersion>`.
///
/// The AAD prefix is not the passphrase wrap's, so neither wrap can stand in for the
/// other.
enum RecoveryWrap {
    static func wrap(
        _ master: MasterKey,
        recoveryKey: RecoveryKey,
        userId: LowercaseUUID,
        recoveryVersion: Int,
        now: Date,
        random: VaultRandom
    ) throws -> RecoveryWrapMetadata {
        guard recoveryVersion >= 1 else { throw VaultWrap.Failure.invalidWrapVersion }
        let key = try recoveryKey.symmetricKey
        let iv = random.bytes(AESGCM.ivByteCount)
        let aad = aad(userId: userId, recoveryVersion: recoveryVersion)
        let sealed = try master.withBytes { try AESGCM.seal($0, key: key, iv: iv, aad: aad) }
        return RecoveryWrapMetadata(
            recoveryVersion: recoveryVersion,
            wrappedKey: Base64.encode(sealed),
            wrapIv: Base64.encode(iv),
            createdAt: VaultTime.isoString(now)
        )
    }

    /// Nil on a wrong key, wrong user, wrong version or changed bytes.
    static func unwrap(_ wrap: RecoveryWrapMetadata, recoveryKey: RecoveryKey, userId: LowercaseUUID) -> MasterKey? {
        guard
            wrap.recoveryVersion >= 1,
            let sealed = Base64.decode(wrap.wrappedKey),
            let iv = Base64.decode(wrap.wrapIv),
            let key = try? recoveryKey.symmetricKey,
            let opened = try? AESGCM.openSecure(sealed, key: key, iv: iv, aad: aad(userId: userId, recoveryVersion: wrap.recoveryVersion))
        else {
            return nil
        }
        guard let master = try? MasterKey(storage: opened) else {
            opened.wipe()
            return nil
        }
        return master
    }

    static func aad(userId: LowercaseUUID, recoveryVersion: Int) -> Data {
        Data("vault-recovery:\(userId.value):\(recoveryVersion)".utf8)
    }
}

/// Where the vault procedures get random bytes. Production code uses `system`. Tests
/// and the vector writer pass fixed bytes through the internal twins, so a vault built
/// here can be compared byte for byte with one the web built from the same bytes.
struct VaultRandom: Sendable {
    let bytes: @Sendable (Int) -> Data

    /// Fills the returned `Data` in place, with no array in between, so the only copy
    /// of a new key is the one the caller copies out of and then wipes.
    static let system = VaultRandom { count in
        var generator = SystemRandomNumberGenerator()
        var bytes = Data(count: count)
        bytes.withUnsafeMutableBytes { buffer in
            for index in buffer.indices {
                buffer[index] = UInt8.random(in: .min ... .max, using: &generator)
            }
        }
        return bytes
    }
}

enum VaultTime {
    /// `Date.prototype.toISOString`: UTC, three digits of milliseconds, `Z`. JavaScript
    /// dates hold whole milliseconds. The milliseconds are written by hand from an
    /// integer, so a binary fraction such as .123 cannot print as .122.
    static func isoString(_ date: Date) -> String {
        let totalMilliseconds = Int((date.timeIntervalSince1970 * 1000).rounded())
        let seconds = Int((Double(totalMilliseconds) / 1000).rounded(.down))
        let milliseconds = totalMilliseconds - seconds * 1000
        let whole = Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(Date.ISO8601FormatStyle())
        let digits = String(milliseconds)
        let padded = String(repeating: "0", count: 3 - digits.count) + digits
        return whole.dropLast() + "." + padded + "Z"
    }
}

func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
    guard lhs.count == rhs.count else { return false }
    var difference: UInt8 = 0
    for (left, right) in zip(lhs, rhs) {
        difference |= left ^ right
    }
    return difference == 0
}
