/// Which link targets the web keeps, so the iOS editor keeps the same ones (171-2).
///
/// A stored `href` went through two filters on the web: Tiptap's Link mark, which drops
/// a link on load unless `isAllowedUri` passes, and DOMPurify, which drops an `href`
/// unless `IS_ALLOWED_URI` passes and trims it. A link iOS edits or makes must pass both,
/// so a note it saves holds nothing the web would drop or change on its next save.
///
/// This decides what may be stored, not what may open. Opening is `LinkPolicy`'s, which
/// is stricter: a relative or `ftp:` target is kept here and never opens.
public enum LinkHref {
    /// True when the web editor and its sanitizer both keep this `href` unchanged, and
    /// the serializer writes it the same way in every browser.
    public static func isKeptByWeb(_ href: String) -> Bool {
        guard !href.isEmpty else { return false }
        let scalars = Array(href.unicodeScalars)
        // DOMPurify trims (`String.prototype.trim`), so a stored target never starts or
        // ends with whitespace.
        if let first = scalars.first, isJavaScriptTrimmed(first) { return false }
        if let last = scalars.last, isJavaScriptTrimmed(last) { return false }
        // Browsers disagree on `<` and `>` in an attribute: newer ones write `&lt;`, jsdom
        // and older ones write them raw. Controls and line breaks have no place in a target.
        if scalars.contains(where: { $0 == "<" || $0 == ">" || $0.value < 0x20 || $0.value == 0x7F }) { return false }
        return tiptapAllows(scalars) && sanitizerAllows(scalars)
    }

    /// Tiptap's `isAllowedUri` with no extra protocols: the target, with Tiptap's
    /// whitespace removed, matches
    /// `^(?:(?:http|https|ftp|ftps|mailto|tel|callto|sms|cid|xmpp):|[^a-z]|[a-z0-9+.\-]+(?:[^a-z+.\-:]|$))`
    /// with the `i` flag.
    static func tiptapAllows(_ text: String) -> Bool {
        tiptapAllows(Array(text.unicodeScalars))
    }

    static func tiptapAllows(_ scalars: [Unicode.Scalar]) -> Bool {
        let compact = scalars.filter { !isLinkWhitespace($0) }
        return matchesAllowed(compact, protocols: tiptapProtocols, runAllowsDigits: true)
    }

    /// DOMPurify's `IS_ALLOWED_URI` for an `href`, after it removes `ATTR_WHITESPACE`:
    /// `^(?:(?:(?:f|ht)tps?|mailto|tel|callto|sms|cid|xmpp|matrix):|[^a-z]|[a-z+.\-]+(?:[^a-z+.\-:]|$))`
    /// with the `i` flag.
    static func sanitizerAllows(_ scalars: [Unicode.Scalar]) -> Bool {
        let compact = scalars.filter { !isLinkWhitespace($0) }
        return matchesAllowed(compact, protocols: sanitizerProtocols, runAllowsDigits: false)
    }

    static let tiptapProtocols = ["http", "https", "ftp", "ftps", "mailto", "tel", "callto", "sms", "cid", "xmpp"]
    static let sanitizerProtocols = ["ftp", "ftps", "http", "https", "mailto", "tel", "callto", "sms", "cid", "xmpp", "matrix"]

    /// The shared shape of both patterns, written out so no regex engine's idea of
    /// case-insensitive matching outside ASCII can differ from JavaScript's.
    private static func matchesAllowed(_ s: [Unicode.Scalar], protocols: [String], runAllowsDigits: Bool) -> Bool {
        let lowered = String(String.UnicodeScalarView(s)).lowercased()
        for name in protocols where lowered.hasPrefix(name + ":") {
            // `lowercased()` keeps ASCII positions only when the prefix was ASCII.
            if s.count > name.count, s.prefix(name.count).allSatisfy(\.isASCII) { return true }
        }
        guard let first = s.first else { return false }
        // `[^a-z]`, case-insensitive: anything but an ASCII letter.
        if !isASCIILetter(first) { return true }
        // `[a-z0-9+.\-]+(?:[^a-z+.\-:]|$)`, with backtracking: the run may end early at a
        // digit, which the second class accepts.
        var index = 0
        while index < s.count {
            let scalar = s[index]
            let inRun = isASCIILetter(scalar) || scalar == "+" || scalar == "." || scalar == "-"
                || (runAllowsDigits && isASCIIDigit(scalar))
            if !inRun { break }
            if runAllowsDigits, index > 0, isASCIIDigit(scalar) { return true }
            index += 1
        }
        if index == s.count { return true }
        return s[index] != ":"
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    private static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
        ("0"..."9").contains(scalar)
    }

    /// Tiptap's `UNICODE_WHITESPACE_PATTERN`, which is DOMPurify's `ATTR_WHITESPACE` too:
    /// U+0000 to U+0020, U+00A0, U+1680, U+180E, U+2000 to U+2029, U+205F and U+3000. The
    /// range U+2000 to U+2029 takes in dashes, curly quotes, bullets and the ellipsis, so
    /// autolink treats those as word breaks too.
    public static func isLinkWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x00...0x20, 0xA0, 0x1680, 0x180E, 0x2000...0x2029, 0x205F, 0x3000: true
        default: false
        }
    }

    /// What JavaScript's `String.prototype.trim` removes.
    public static func isJavaScriptTrimmed(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF: true
        default: false
        }
    }

    /// `String.prototype.trim`.
    public static func javaScriptTrimmed(_ text: String) -> String {
        let scalars = Array(text.unicodeScalars)
        guard let start = scalars.firstIndex(where: { !isJavaScriptTrimmed($0) }),
              let end = scalars.lastIndex(where: { !isJavaScriptTrimmed($0) }) else { return "" }
        return String(String.UnicodeScalarView(scalars[start...end]))
    }
}
