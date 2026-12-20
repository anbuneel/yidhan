import Foundation

/// The address the Link sheet stores for what the writer typed, as the web's link popover
/// decides it (`parseLinkAddress` in `src/editor/linkAddress.ts`, 171-2): the input is
/// trimmed, parsed as a URL by the WHATWG URL standard, and kept only when its scheme is
/// `https`, `http`, `mailto` or `tel`. The stored address is the parsed one, so
/// `HTTPS://Example.com` is stored as `https://example.com/`.
///
/// This is the URL standard's basic parser for those four schemes, without a base URL.
/// The corpus holds the web's answers (`linkAddresses` in `web-note-html.json`) and the
/// tests replay them. Three inputs the web accepts are refused here, with the same
/// message, because getting them wrong would store an address the web never would: a host
/// with a non-ASCII letter (the web converts it with IDNA), an IPv6 host in brackets, and
/// a `mailto:` or `tel:` address whose path starts with `/`.
public enum LinkAddress {
    /// What the sheet says when it refuses an address: the popover's words.
    public static let refusal = "Enter a full web address, email link, or phone link."

    /// The address to store, or nil when the popover would refuse it.
    public static func parse(_ input: String) -> String? {
        // `input.trim()`, then the URL parser's own strip of C0 controls and spaces at
        // both ends, then every tab and line break removed.
        var scalars = Array(LinkHref.javaScriptTrimmed(input).unicodeScalars)
        while let first = scalars.first, first.value <= 0x20 { scalars.removeFirst() }
        while let last = scalars.last, last.value <= 0x20 { scalars.removeLast() }
        scalars.removeAll { $0 == "\t" || $0 == "\n" || $0 == "\r" }

        guard let colon = schemeEnd(scalars) else { return nil }
        let scheme = String(String.UnicodeScalarView(scalars[..<colon])).lowercased()
        let rest = Array(scalars[(colon + 1)...])
        switch scheme {
        case "http", "https": return special(scheme: scheme, rest)
        case "mailto", "tel": return opaque(scheme: scheme, rest)
        default: return nil
        }
    }

    /// The index of the `:` that ends a scheme: an ASCII letter, then letters, digits,
    /// `+`, `-` or `.`. Nil when the input has no scheme, which needs a base URL.
    private static func schemeEnd(_ s: [Unicode.Scalar]) -> Int? {
        guard let first = s.first, isASCIIAlpha(first) else { return nil }
        var index = 1
        while index < s.count {
            let scalar = s[index]
            if scalar == ":" { return index }
            guard isASCIIAlpha(scalar) || isASCIIDigit(scalar) || scalar == "+" || scalar == "-" || scalar == "." else { return nil }
            index += 1
        }
        return nil
    }

    // MARK: http and https

    private static func special(scheme: String, _ input: [Unicode.Scalar]) -> String? {
        var index = 0
        // Any run of slashes or backslashes before the authority is skipped.
        while index < input.count, input[index] == "/" || input[index] == "\\" { index += 1 }
        var end = index
        while end < input.count, !["/", "\\", "?", "#"].contains(input[end]) { end += 1 }
        let authority = Array(input[index..<end])
        let remainder = Array(input[end...])

        // Credentials: everything before the last `@`.
        var username = "", password = ""
        var hostAndPort = authority
        if let at = authority.lastIndex(of: "@") {
            let userinfo = Array(authority[..<at])
            hostAndPort = Array(authority[(at + 1)...])
            if let split = userinfo.firstIndex(of: ":") {
                username = encode(userinfo[..<split], userinfoSet)
                password = encode(userinfo[(split + 1)...], userinfoSet)
            } else {
                username = encode(userinfo[...], userinfoSet)
            }
            if hostAndPort.isEmpty { return nil }
        }
        if hostAndPort.contains("[") || hostAndPort.contains("]") { return nil }
        var hostPart = hostAndPort[...]
        var port: Int?
        if let colon = hostAndPort.firstIndex(of: ":") {
            hostPart = hostAndPort[..<colon]
            let digits = hostAndPort[(colon + 1)...]
            if !digits.isEmpty {
                guard digits.allSatisfy(isASCIIDigit) else { return nil }
                let trimmed = digits.drop { $0 == "0" }
                guard trimmed.count <= 5, let value = Int(String(String.UnicodeScalarView(trimmed.isEmpty ? ["0"] : Array(trimmed)))),
                      value <= 65535 else { return nil }
                port = value
            }
        }
        guard !hostPart.isEmpty, let host = self.host(Array(hostPart)) else { return nil }
        if port == (scheme == "http" ? 80 : 443) { port = nil }

        // Path, query and fragment.
        var pathEnd = 0
        while pathEnd < remainder.count, remainder[pathEnd] != "?", remainder[pathEnd] != "#" { pathEnd += 1 }
        let path = self.path(Array(remainder[..<pathEnd]))
        var out = "\(scheme)://"
        if !username.isEmpty || !password.isEmpty {
            out += username
            if !password.isEmpty { out += ":" + password }
            out += "@"
        }
        out += host
        if let port { out += ":\(port)" }
        out += path
        out += queryAndFragment(Array(remainder[pathEnd...]), querySet: specialQuerySet)
        return out
    }

    /// The host of an http or https URL: percent-decoded, checked, lower-cased, or read
    /// as an IPv4 address when its last label is a number.
    private static func host(_ raw: [Unicode.Scalar]) -> String? {
        let decoded = percentDecode(raw)
        guard let text = String(bytes: decoded, encoding: .utf8) else { return nil }
        var result = ""
        for scalar in text.unicodeScalars {
            // A non-ASCII host needs IDNA, which this does not do.
            guard scalar.isASCII else { return nil }
            if forbiddenDomain(scalar) { return nil }
            result.unicodeScalars.append(isASCIIUpper(scalar) ? Unicode.Scalar(scalar.value + 32)! : scalar)
        }
        if endsInANumber(result) { return ipv4(result) }
        return result
    }

    private static func endsInANumber(_ host: String) -> Bool {
        var labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if labels.last == "" {
            if labels.count == 1 { return false }
            labels.removeLast()
        }
        guard let last = labels.last, !last.isEmpty else { return false }
        if last.unicodeScalars.allSatisfy(isASCIIDigit) { return true }
        if last.hasPrefix("0x") || last.hasPrefix("0X") {
            return last.unicodeScalars.dropFirst(2).allSatisfy(\.properties.isASCIIHexDigit)
        }
        return false
    }

    private static func ipv4(_ host: String) -> String? {
        var parts = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "", parts.count > 1 { parts.removeLast() }
        guard parts.count <= 4 else { return nil }
        var numbers: [UInt64] = []
        for part in parts {
            guard let number = ipv4Number(part) else { return nil }
            numbers.append(number)
        }
        for number in numbers.dropLast() where number > 255 { return nil }
        guard let last = numbers.last, last < UInt64(1) << (8 * UInt64(5 - numbers.count)) else { return nil }
        var address = last
        for (index, number) in numbers.dropLast().enumerated() {
            address += number << (8 * UInt64(3 - index))
        }
        return (0..<4).map { String((address >> (8 * UInt64(3 - $0))) & 0xFF) }.joined(separator: ".")
    }

    private static func ipv4Number(_ part: String) -> UInt64? {
        guard !part.isEmpty else { return nil }
        var digits = Substring(part)
        var radix = 10
        if digits.hasPrefix("0x") || digits.hasPrefix("0X") {
            digits = digits.dropFirst(2)
            radix = 16
        } else if digits.count > 1, digits.hasPrefix("0") {
            digits = digits.dropFirst()
            radix = 8
        }
        if digits.isEmpty { return 0 }
        // Long inputs overflow; the standard only needs to know they are too big.
        guard digits.count <= 20, let value = UInt64(digits, radix: radix) else { return nil }
        return value
    }

    /// The path of an http or https URL: `/` and `\` separate segments, `.` and `..`
    /// (written with `%2e` too) are resolved, and each segment is percent-encoded.
    private static func path(_ raw: [Unicode.Scalar]) -> String {
        guard !raw.isEmpty else { return "/" }
        // The path starts after its first slash; the authority's end left it there.
        var segments: [String] = []
        var buffer: [Unicode.Scalar] = []
        let body = raw.first == "/" || raw.first == "\\" ? Array(raw.dropFirst()) : raw
        var index = 0
        while true {
            let atEnd = index == body.count
            let scalar: Unicode.Scalar? = atEnd ? nil : body[index]
            if atEnd || scalar == "/" || scalar == "\\" {
                let text = String(String.UnicodeScalarView(buffer)).lowercased()
                let isDoubleDot = ["..", ".%2e", "%2e.", "%2e%2e"].contains(text)
                let isSingleDot = text == "." || text == "%2e"
                if isDoubleDot {
                    if !segments.isEmpty { segments.removeLast() }
                    if atEnd { segments.append("") }
                } else if isSingleDot {
                    if atEnd { segments.append("") }
                } else {
                    segments.append(encode(buffer[...], pathSet))
                }
                buffer = []
                if atEnd { break }
            } else if let scalar {
                buffer.append(scalar)
            }
            index += 1
        }
        return "/" + segments.joined(separator: "/")
    }

    // MARK: mailto and tel

    private static func opaque(scheme: String, _ input: [Unicode.Scalar]) -> String? {
        if input.first == "/" { return nil }
        var end = 0
        while end < input.count, input[end] != "?", input[end] != "#" { end += 1 }
        var path = ""
        for (index, scalar) in input[..<end].enumerated() {
            // A space just before the query or fragment is encoded, so it survives.
            if scalar == " ", index == end - 1, end < input.count {
                path += "%20"
            } else {
                path += encode([scalar][...], c0ControlSet)
            }
        }
        return "\(scheme):" + path + queryAndFragment(Array(input[end...]), querySet: queryBaseSet)
    }

    // MARK: Shared

    private static func queryAndFragment(_ rest: [Unicode.Scalar], querySet: (Unicode.Scalar) -> Bool) -> String {
        guard let first = rest.first else { return "" }
        var out = ""
        var fragmentStart = rest.count
        if first == "?" {
            fragmentStart = rest.firstIndex(of: "#") ?? rest.count
            out += "?" + encode(rest[1..<fragmentStart], querySet)
        } else {
            fragmentStart = 0
        }
        if fragmentStart < rest.count {
            out += "#" + encode(rest[(fragmentStart + 1)...], fragmentSet)
        }
        return out
    }

    /// UTF-8 percent-encoding: a scalar in the set is written as `%XX` per byte, upper case.
    private static func encode(_ scalars: ArraySlice<Unicode.Scalar>, _ set: (Unicode.Scalar) -> Bool) -> String {
        var out = ""
        for scalar in scalars {
            if set(scalar) {
                for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    private static func percentDecode(_ scalars: [Unicode.Scalar]) -> [UInt8] {
        let bytes = Array(String(String.UnicodeScalarView(scalars)).utf8)
        var out: [UInt8] = []
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count,
               let high = hexValue(bytes[index + 1]), let low = hexValue(bytes[index + 2]) {
                out.append(high << 4 | low)
                index += 3
            } else {
                out.append(bytes[index])
                index += 1
            }
        }
        return out
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    // The URL standard's percent-encode sets.
    private static func c0ControlSet(_ s: Unicode.Scalar) -> Bool { s.value < 0x20 || s.value > 0x7E }
    private static func fragmentSet(_ s: Unicode.Scalar) -> Bool { c0ControlSet(s) || [" ", "\"", "<", ">", "`"].contains(s) }
    private static func queryBaseSet(_ s: Unicode.Scalar) -> Bool { c0ControlSet(s) || [" ", "\"", "#", "<", ">"].contains(s) }
    private static func specialQuerySet(_ s: Unicode.Scalar) -> Bool { queryBaseSet(s) || s == "'" }
    private static func pathSet(_ s: Unicode.Scalar) -> Bool { queryBaseSet(s) || ["?", "^", "`", "{", "}"].contains(s) }
    private static func userinfoSet(_ s: Unicode.Scalar) -> Bool {
        pathSet(s) || ["/", ":", ";", "=", "@", "[", "\\", "]", "|"].contains(s)
    }

    /// Forbidden domain code points: the forbidden host code points, C0 controls, `%` and DEL.
    private static func forbiddenDomain(_ s: Unicode.Scalar) -> Bool {
        s.value <= 0x20 || s.value == 0x7F
            || ["#", "%", "/", ":", "<", ">", "?", "@", "[", "\\", "]", "^", "|"].contains(s)
    }

    private static func isASCIIAlpha(_ s: Unicode.Scalar) -> Bool { ("a"..."z").contains(s) || isASCIIUpper(s) }
    private static func isASCIIUpper(_ s: Unicode.Scalar) -> Bool { ("A"..."Z").contains(s) }
    private static func isASCIIDigit(_ s: Unicode.Scalar) -> Bool { ("0"..."9").contains(s) }
}
