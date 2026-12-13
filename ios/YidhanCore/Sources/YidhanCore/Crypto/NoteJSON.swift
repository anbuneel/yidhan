import Foundation

/// The JSON a note's title and content travel in: `{"title":…,"content":…}`.
///
/// The web writes it with `JSON.stringify({ title, content })`, and the content hash is
/// an HMAC over those exact bytes. `JSONEncoder` does not produce them: it escapes `/`
/// and does not promise key order. So the two-key object is written by hand here, with
/// ECMAScript's string escaping and nothing else.
enum NoteJSON {
    /// The bytes of `JSON.stringify({ title, content })`.
    static func encode(title: String, content: String) -> Data {
        var out = Data()
        out.reserveCapacity(title.utf8.count + content.utf8.count + 32)
        out.append(contentsOf: Array(#"{"title":"#.utf8))
        appendQuoted(title, to: &out)
        out.append(contentsOf: Array(#","content":"#.utf8))
        appendQuoted(content, to: &out)
        out.append(UInt8(ascii: "}"))
        return out
    }

    /// ECMAScript's `QuoteJSONString`: `\"`, `\\`, `\b`, `\f`, `\n`, `\r`, `\t`, any other
    /// character below U+0020 as lowercase `\u00xx`, and every other character as itself.
    /// `/`, U+007F, U+2028 and U+2029 are not escaped. A Swift `String` cannot hold a lone
    /// surrogate, so that rule of `JSON.stringify` has nothing to apply to.
    private static func appendQuoted(_ string: String, to out: inout Data) {
        out.append(UInt8(ascii: "\""))
        for byte in string.utf8 {
            switch byte {
            case UInt8(ascii: "\""): out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\"")])
            case UInt8(ascii: "\\"): out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "\\")])
            case 0x08: out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "b")])
            case 0x09: out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "t")])
            case 0x0A: out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "n")])
            case 0x0C: out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "f")])
            case 0x0D: out.append(contentsOf: [UInt8(ascii: "\\"), UInt8(ascii: "r")])
            case 0x00..<0x20:
                let hex = Array("0123456789abcdef".utf8)
                out.append(contentsOf: [
                    UInt8(ascii: "\\"), UInt8(ascii: "u"), UInt8(ascii: "0"), UInt8(ascii: "0"),
                    hex[Int(byte >> 4)], hex[Int(byte & 0x0F)],
                ])
            default:
                // Every byte of a multi-byte UTF-8 sequence is 0x80 or above, so it
                // lands here and is copied through unchanged.
                out.append(byte)
            }
        }
        out.append(UInt8(ascii: "\""))
    }

    /// Reads a decrypted blob. Returns nil unless it is a JSON object whose `title` and
    /// `content` are both strings.
    ///
    /// A blob that holds a lone surrogate escape (`\udxxx`) fails here, because Foundation
    /// cannot make a `String` from it. The web can read such a note; this build shows it
    /// as locked and never saves over it.
    static func decode(_ data: Data) -> (title: String, content: String)? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let title = object["title"] as? String,
            let content = object["content"] as? String
        else {
            return nil
        }
        return (title, content)
    }
}
