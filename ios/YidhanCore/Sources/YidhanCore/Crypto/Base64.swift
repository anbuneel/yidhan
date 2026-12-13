import Foundation

/// Standard base64, as the web's `toBase64` and `fromBase64` (`src/lib/base64.ts`) read
/// and write it.
///
/// The web decodes with `atob`, which follows the WHATWG "forgiving base64" rules: ASCII
/// whitespace is dropped, padding may be missing, and spare bits in the last character
/// are ignored. `Data(base64Encoded:)` refuses unpadded input, so a value the web reads
/// would not read here. This decoder follows the same rules as `atob`. The vectors
/// check it against the web for accepted and refused input.
enum Base64 {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
    }

    /// Decodes as `atob` does. Returns nil where `atob` throws.
    static func decode(_ string: String) -> Data? {
        // Work on bytes: a non-ASCII character is never in the alphabet, so each of its
        // UTF-8 bytes fails the alphabet check below.
        var input = string.utf8.filter { byte in
            // ASCII whitespace: tab, line feed, form feed, carriage return, space.
            byte != 0x09 && byte != 0x0A && byte != 0x0C && byte != 0x0D && byte != 0x20
        }
        if input.count % 4 == 0 {
            if input.last == UInt8(ascii: "=") { input.removeLast() }
            if input.last == UInt8(ascii: "=") { input.removeLast() }
        }
        if input.count % 4 == 1 { return nil }

        var output = Data(capacity: input.count * 3 / 4)
        var buffer: UInt32 = 0
        var bits = 0
        for byte in input {
            guard let value = sextet(byte) else { return nil }
            buffer = (buffer << 6) | UInt32(value)
            bits += 6
            if bits >= 8 {
                bits -= 8
                output.append(UInt8((buffer >> UInt32(bits)) & 0xFF))
            }
        }
        // Up to 4 spare bits remain when the input was not a multiple of 4. `atob`
        // discards them without checking that they are zero.
        return output
    }

    private static func sextet(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"): return byte - UInt8(ascii: "A")
        case UInt8(ascii: "a")...UInt8(ascii: "z"): return byte - UInt8(ascii: "a") + 26
        case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0") + 52
        case UInt8(ascii: "+"): return 62
        case UInt8(ascii: "/"): return 63
        default: return nil
        }
    }
}
