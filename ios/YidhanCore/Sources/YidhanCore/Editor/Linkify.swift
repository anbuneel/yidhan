// Ported from linkifyjs 4.4.0 (https://github.com/nfrasser/linkifyjs), MIT licence.
// The licence travels with the app in ios/Yidhan/Licenses/linkifyjs-MIT.txt.
//
// Copyright (c) 2024 Nick Frasser
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in
// all copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN
// THE SOFTWARE.

import Foundation

/// A port of linkifyjs 4.4.0's scanner and parser, the autolinker the web editor runs
/// through Tiptap's Link extension. The iOS editor must link exactly what the web links,
/// so this follows `node_modules/linkifyjs/dist/linkify.mjs` step for step:
///
/// - The scanner is a character state machine that cuts text into tokens (WORD, TLD,
///   NUM, DOT, ...). It keeps the longest run that ends in an accepting state.
/// - The parser is a state machine over those tokens. It groups them into URLs, emails,
///   line breaks and plain text, again keeping the longest accepted run.
///
/// Both machines are built with linkify's own helpers (`tt`, `tr`, `ta`, `ts`,
/// `fastts`) in linkify's order. The order matters: `tt` copies the state an input
/// already leads to, so a state built later inherits the transitions built before it.
/// No custom protocols are registered, as on the web. `scripts/linkify-vectors.mjs`
/// records what linkify returns; `LinkifyTests` replays it.
///
/// Offsets are UTF-16 code units, as JavaScript counts them.
public enum Linkify {
    /// What a token is. `url` and `email` are links; `text` and `nl` are not.
    public enum Kind: String, Sendable {
        case url, email, text, nl
    }

    /// One token, as linkify's `toObject` returns it. `start` and `end` are UTF-16
    /// offsets into the input; `end` is exclusive.
    public struct Match: Equatable, Sendable {
        public let type: Kind
        public let value: String
        public let href: String
        public let isLink: Bool
        public let start: Int
        public let end: Int
    }

    /// Every token of `text`, links and plain text alike, in order. The web runs this on
    /// the word before a typed space: `tokenize(word).map(t => t.toObject(protocol))`.
    public static func tokenize(_ text: String, defaultProtocol: String = "http") -> [Match] {
        let units = Array(text.utf16)
        let scanned = scan(text)
        return parse(scanned).map { $0.match(units: units, tokens: scanned, defaultProtocol: defaultProtocol) }
    }

    /// Only the links in `text`, URLs and emails, as linkify's `find(text, { defaultProtocol })`
    /// returns them. The web runs this on pasted plain text.
    public static func find(_ text: String, defaultProtocol: String = "http") -> [Match] {
        tokenize(text, defaultProtocol: defaultProtocol).filter(\.isLink)
    }
}

// MARK: - Token names

/// The scanner's token names, as linkify spells them. The parser's transitions are keyed
/// by these strings.
private enum TK {
    static let word = "WORD", uword = "UWORD", asciinumerical = "ASCIINUMERICAL"
    static let alphanumerical = "ALPHANUMERICAL", localhost = "LOCALHOST", tld = "TLD"
    static let utld = "UTLD", scheme = "SCHEME", slashScheme = "SLASH_SCHEME", num = "NUM"
    static let ws = "WS", nl = "NL"
    static let openBrace = "OPENBRACE", closeBrace = "CLOSEBRACE"
    static let openBracket = "OPENBRACKET", closeBracket = "CLOSEBRACKET"
    static let openParen = "OPENPAREN", closeParen = "CLOSEPAREN"
    static let openAngle = "OPENANGLEBRACKET", closeAngle = "CLOSEANGLEBRACKET"
    static let fullWidthLeftParen = "FULLWIDTHLEFTPAREN", fullWidthRightParen = "FULLWIDTHRIGHTPAREN"
    static let leftCorner = "LEFTCORNERBRACKET", rightCorner = "RIGHTCORNERBRACKET"
    static let leftWhiteCorner = "LEFTWHITECORNERBRACKET", rightWhiteCorner = "RIGHTWHITECORNERBRACKET"
    static let fullWidthLess = "FULLWIDTHLESSTHAN", fullWidthGreater = "FULLWIDTHGREATERTHAN"
    static let ampersand = "AMPERSAND", apostrophe = "APOSTROPHE", asterisk = "ASTERISK"
    static let at = "AT", backslash = "BACKSLASH", backtick = "BACKTICK", caret = "CARET"
    static let colon = "COLON", comma = "COMMA", dollar = "DOLLAR", dot = "DOT"
    static let equals = "EQUALS", exclamation = "EXCLAMATION", hyphen = "HYPHEN"
    static let percent = "PERCENT", pipe = "PIPE", plus = "PLUS", pound = "POUND"
    static let query = "QUERY", quote = "QUOTE", fullWidthMiddleDot = "FULLWIDTHMIDDLEDOT"
    static let semi = "SEMI", slash = "SLASH", tilde = "TILDE", underscore = "UNDERSCORE"
    static let emoji = "EMOJI", sym = "SYM"
}

/// The group names linkify files scanner tokens under.
private enum Group {
    static let numeric = "numeric", ascii = "ascii", alpha = "alpha"
    static let asciinumeric = "asciinumeric", alphanumeric = "alphanumeric"
    static let domain = "domain", emoji = "emoji", scheme = "scheme"
    static let slashscheme = "slashscheme", whitespace = "whitespace"
    static let tld = "tld", utld = "utld"
}

// MARK: - Character classes

/// The scanner's regular expressions. Each tests one code point of the input after
/// A-Z are lowercased, as linkify's do.
private enum Matcher: Sendable {
    /// `/[a-z]/`
    case asciiLetter
    /// `/\p{L}/u`
    case letter
    /// `/\d/`: ASCII digits only.
    case digit
    /// `/\s/`: JavaScript's whitespace set.
    case space
    /// `/\p{Emoji}/u`. Digits, `#` and `*` are Emoji too.
    case emoji

    func matches(_ scalar: Unicode.Scalar) -> Bool {
        switch self {
        case .asciiLetter:
            return (0x61...0x7A).contains(scalar.value)
        case .digit:
            return (0x30...0x39).contains(scalar.value)
        case .letter:
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
                return true
            default:
                return false
            }
        case .space:
            switch scalar.value {
            case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF:
                return true
            default:
                return false
            }
        case .emoji:
            return scalar.properties.isEmoji
        }
    }
}

// MARK: - Building the machines

/// A key the machine can also test against its regular expressions. The scanner's keys
/// are code points; the parser's are token names and have no regular expressions.
private protocol MachineKey: Hashable, Sendable {
    var scalar: Unicode.Scalar? { get }
}

extension Unicode.Scalar: MachineKey {
    fileprivate var scalar: Unicode.Scalar? { self }
}

extension String: MachineKey {
    fileprivate var scalar: Unicode.Scalar? { nil }
}

/// Token groups: group name to the token names in it, in the order they joined.
private final class Groups {
    var lists: [String: [String]] = [:]

    /// linkify's `addToGroups`, with its implied flags.
    func add(_ token: String, flags: Set<String>) {
        var flags = flags
        if flags.contains(Group.numeric) {
            flags.insert(Group.asciinumeric)
            flags.insert(Group.alphanumeric)
        }
        if flags.contains(Group.ascii) {
            flags.insert(Group.asciinumeric)
            flags.insert(Group.alpha)
        }
        if flags.contains(Group.asciinumeric) { flags.insert(Group.alphanumeric) }
        if flags.contains(Group.alpha) { flags.insert(Group.alphanumeric) }
        if flags.contains(Group.alphanumeric) { flags.insert(Group.domain) }
        if flags.contains(Group.emoji) { flags.insert(Group.domain) }
        for name in flags {
            var list = lists[name] ?? []
            if !list.contains(token) { list.append(token) }
            lists[name] = list
        }
    }

    /// linkify's `flagsForToken`: every group the token is in.
    func flags(for token: String) -> Set<String> {
        Set(lists.compactMap { $0.value.contains(token) ? $0.key : nil })
    }

    func list(_ name: String) -> [String] { lists[name] ?? [] }
}

/// linkify's `State`, used only while a machine is built. `t` is the token name the
/// state accepts, or nil when it does not accept.
private final class Builder<Key: MachineKey> {
    var j: [Key: Builder] = [:]
    var jr: [(Matcher, Builder?)] = []
    var jd: Builder?
    var t: String?

    init(_ t: String? = nil) { self.t = t }

    func go(_ key: Key) -> Builder? {
        if let next = j[key] { return next }
        if let scalar = key.scalar {
            for (matcher, next) in jr {
                if let next, matcher.matches(scalar) { return next }
            }
        }
        return jd
    }

    /// `tt` with a state: a plain transition.
    @discardableResult
    func tt(_ key: Key, _ next: Builder) -> Builder {
        j[key] = next
        return next
    }

    /// `tt` with a token or nothing: a new state copied from wherever `key` leads now.
    @discardableResult
    func tt(_ key: Key, token: String? = nil, flags: Set<String>? = nil, groups: Groups? = nil) -> Builder {
        let next = Builder()
        if let template = go(key) {
            next.j = template.j
            next.jr = template.jr
            next.jd = template.jd
            next.t = template.t
        }
        if let token {
            if let groups {
                if let old = next.t {
                    groups.add(token, flags: groups.flags(for: old).union(flags ?? []))
                } else if let flags {
                    groups.add(token, flags: flags)
                }
            }
            next.t = token
        }
        j[key] = next
        return next
    }

    func ta(_ keys: [Key], _ next: Builder) {
        for key in keys { tt(key, next) }
    }

    /// `tr` with a state.
    @discardableResult
    func tr(_ matcher: Matcher, _ next: Builder) -> Builder {
        jr.append((matcher, next))
        return next
    }

    /// `tr` with a token or nothing: a new state.
    @discardableResult
    func tr(_ matcher: Matcher, token: String? = nil, flags: Set<String>? = nil, groups: Groups? = nil) -> Builder {
        let next = Builder(token)
        if let token, let flags, let groups { groups.add(token, flags: flags) }
        jr.append((matcher, next))
        return next
    }
}

extension Builder where Key == Unicode.Scalar {
    /// `ts`: one `tt` per character; only the last gets the token.
    @discardableResult
    func ts(_ input: String, token: String, flags: Set<String>, groups: Groups) -> Builder {
        let scalars = Array(input.unicodeScalars)
        var state = self
        for scalar in scalars.dropLast() { state = state.tt(scalar, groups: groups) }
        return state.tt(scalars[scalars.count - 1], token: token, flags: flags, groups: groups)
    }

    /// `fastts`: walks or makes a trie path. New inner states accept `defaultToken`; the
    /// last state is always new and accepts `token`. Each gets its own copy of `jr`.
    @discardableResult
    func fastts(_ input: String, token: String, defaultToken: String, jr: [(Matcher, Builder?)]) -> Builder {
        let scalars = Array(input.unicodeScalars)
        var state = self
        for scalar in scalars.dropLast() {
            if let existing = state.j[scalar] {
                state = existing
            } else {
                let next = Builder(defaultToken)
                next.jr = jr
                state.j[scalar] = next
                state = next
            }
        }
        let last = Builder(token)
        last.jr = jr
        state.j[scalars[scalars.count - 1]] = last
        return last
    }
}

/// A built machine, frozen. States are indices; state 0 is the start.
private struct Machine<Key: MachineKey>: Sendable {
    struct Edge: Sendable {
        let matcher: Matcher
        let next: Int?
    }

    struct Node: Sendable {
        let j: [Key: Int]
        let jr: [Edge]
        let jd: Int?
        let t: String?
    }

    let nodes: [Node]

    init(start: Builder<Key>) {
        var index: [ObjectIdentifier: Int] = [:]
        var order: [Builder<Key>] = []
        func visit(_ state: Builder<Key>?) {
            guard let state, index[ObjectIdentifier(state)] == nil else { return }
            index[ObjectIdentifier(state)] = order.count
            order.append(state)
        }
        visit(start)
        var cursor = 0
        while cursor < order.count {
            let state = order[cursor]
            for next in state.j.values { visit(next) }
            for (_, next) in state.jr { visit(next) }
            visit(state.jd)
            cursor += 1
        }
        nodes = order.map { state in
            Node(
                j: state.j.mapValues { index[ObjectIdentifier($0)]! },
                jr: state.jr.map { Edge(matcher: $0.0, next: $0.1.map { index[ObjectIdentifier($0)]! }) },
                jd: state.jd.map { index[ObjectIdentifier($0)]! },
                t: state.t
            )
        }
    }

    /// linkify's `State.go`: an exact transition, then the first matching regular
    /// expression with a state, then the default.
    func go(_ state: Int, _ key: Key) -> Int? {
        let node = nodes[state]
        if let next = node.j[key] { return next }
        if let scalar = key.scalar {
            for edge in node.jr {
                if let next = edge.next, edge.matcher.matches(scalar) { return next }
            }
        }
        return node.jd
    }
}

// MARK: - Scanner

private struct ScanToken {
    let t: String
    let s: Int
    let e: Int
}

private struct Machines: Sendable {
    let scanner: Machine<Unicode.Scalar>
    let parser: Machine<String>
}

extension Linkify {
    /// Both machines, built once on first use. A `static let` is initialised lazily and
    /// exactly once, so this is thread-safe.
    private static let machines: Machines = {
        let groups = Groups()
        let scanner = buildScanner(groups: groups)
        let parser = buildParser(groups: groups)
        return Machines(scanner: Machine(start: scanner), parser: Machine(start: parser))
    }()

    /// The decoded TLD lists, in linkify's order. Internal for the tests.
    static let tlds: [String] = decodeTlds(encodedTlds)
    static let utlds: [String] = decodeTlds(encodedUtlds)

    /// linkify's `decodeTlds`: the encoded string walks a trie. Letters go down a level;
    /// a number ends a word and goes up that many levels.
    static func decodeTlds(_ encoded: String) -> [String] {
        let chars = Array(encoded.unicodeScalars)
        var words: [String] = []
        var stack: [Unicode.Scalar] = []
        var i = 0
        func isDigit(_ index: Int) -> Bool {
            index < chars.count && (0x30...0x39).contains(chars[index].value)
        }
        while i < chars.count {
            var digits = 0
            while isDigit(i + digits) { digits += 1 }
            if digits > 0 {
                var word = ""
                word.unicodeScalars.append(contentsOf: stack)
                words.append(word)
                var count = Int(String(String.UnicodeScalarView(chars[i..<(i + digits)]))) ?? 0
                while count > 0 {
                    stack.removeLast()
                    count -= 1
                }
                i += digits
            } else {
                stack.append(chars[i])
                i += 1
            }
        }
        return words
    }

    /// linkify's scanner `init` with no custom schemes.
    private static func buildScanner(groups: Groups) -> Builder<Unicode.Scalar> {
        typealias S = Builder<Unicode.Scalar>
        let start = S()
        func c(_ text: String) -> Unicode.Scalar { text.unicodeScalars.first! }

        let symbols: [(String, String)] = [
            ("'", TK.apostrophe), ("{", TK.openBrace), ("}", TK.closeBrace), ("[", TK.openBracket),
            ("]", TK.closeBracket), ("(", TK.openParen), (")", TK.closeParen), ("<", TK.openAngle),
            (">", TK.closeAngle), ("（", TK.fullWidthLeftParen), ("）", TK.fullWidthRightParen),
            ("「", TK.leftCorner), ("」", TK.rightCorner), ("『", TK.leftWhiteCorner),
            ("』", TK.rightWhiteCorner), ("＜", TK.fullWidthLess), ("＞", TK.fullWidthGreater),
            ("&", TK.ampersand), ("*", TK.asterisk), ("@", TK.at), ("`", TK.backtick),
            ("^", TK.caret), (":", TK.colon), (",", TK.comma), ("$", TK.dollar), (".", TK.dot),
            ("=", TK.equals), ("!", TK.exclamation), ("-", TK.hyphen), ("%", TK.percent),
            ("|", TK.pipe), ("+", TK.plus), ("#", TK.pound), ("?", TK.query), ("\"", TK.quote),
            ("/", TK.slash), (";", TK.semi), ("~", TK.tilde), ("_", TK.underscore),
            ("\\", TK.backslash), ("・", TK.fullWidthMiddleDot),
        ]
        for (char, token) in symbols { start.tt(c(char), token: token, groups: groups) }

        let num = start.tr(.digit, token: TK.num, flags: [Group.numeric], groups: groups)
        num.tr(.digit, num)
        let asciinumeric = num.tr(.asciiLetter, token: TK.asciinumerical, flags: [Group.asciinumeric], groups: groups)
        let alphanumeric = num.tr(.letter, token: TK.alphanumerical, flags: [Group.alphanumeric], groups: groups)

        // Words of a-z, and of other letters (for IDN).
        let word = start.tr(.asciiLetter, token: TK.word, flags: [Group.ascii], groups: groups)
        word.tr(.digit, asciinumeric)
        word.tr(.asciiLetter, word)
        asciinumeric.tr(.digit, asciinumeric)
        asciinumeric.tr(.asciiLetter, asciinumeric)
        let uword = start.tr(.letter, token: TK.uword, flags: [Group.alpha], groups: groups)
        uword.tr(.asciiLetter, groups: groups) // Non-accepting
        uword.tr(.digit, alphanumeric)
        uword.tr(.letter, uword)
        alphanumeric.tr(.digit, alphanumeric)
        alphanumeric.tr(.asciiLetter, groups: groups) // Non-accepting
        alphanumeric.tr(.letter, alphanumeric)

        // Whitespace. A newline is its own token; other whitespace runs together.
        let cr = Unicode.Scalar(0x0D)!, lf = Unicode.Scalar(0x0A)!, objectReplacement = Unicode.Scalar(0xFFFC)!
        let nl = start.tt(lf, token: TK.nl, flags: [Group.whitespace], groups: groups)
        let crState = start.tt(cr, token: TK.ws, flags: [Group.whitespace], groups: groups)
        let ws = start.tr(.space, token: TK.ws, flags: [Group.whitespace], groups: groups)
        start.tt(objectReplacement, ws)
        crState.tt(lf, nl)
        crState.tt(objectReplacement, ws)
        crState.tr(.space, ws)
        ws.tt(cr, groups: groups)
        ws.tt(lf, groups: groups)
        ws.tr(.space, ws)
        ws.tt(objectReplacement, ws)

        // Emoji, joined into one token by variation selectors and zero-width joiners.
        let emoji = start.tr(.emoji, token: TK.emoji, flags: [Group.emoji], groups: groups)
        emoji.tt(c("#"), groups: groups)
        emoji.tr(.emoji, emoji)
        emoji.tt(Unicode.Scalar(0xFE0F)!, emoji)
        let emojiJoiner = emoji.tt(Unicode.Scalar(0x200D)!, groups: groups)
        emojiJoiner.tt(c("#"), groups: groups)
        emojiJoiner.tr(.emoji, emoji)

        // Top-level domains.
        let wordjr: [(Matcher, S?)] = [(.asciiLetter, word), (.digit, asciinumeric)]
        let uwordjr: [(Matcher, S?)] = [(.asciiLetter, nil), (.letter, uword), (.digit, alphanumeric)]
        for tld in tlds { start.fastts(tld, token: TK.tld, defaultToken: TK.word, jr: wordjr) }
        for utld in utlds { start.fastts(utld, token: TK.utld, defaultToken: TK.uword, jr: uwordjr) }
        groups.add(TK.tld, flags: [Group.tld, Group.ascii])
        groups.add(TK.utld, flags: [Group.utld, Group.alpha])

        // Schemes. `file` and `mailto` need only a colon; the rest need `://`.
        start.fastts("file", token: TK.scheme, defaultToken: TK.word, jr: wordjr)
        start.fastts("mailto", token: TK.scheme, defaultToken: TK.word, jr: wordjr)
        start.fastts("http", token: TK.slashScheme, defaultToken: TK.word, jr: wordjr)
        start.fastts("https", token: TK.slashScheme, defaultToken: TK.word, jr: wordjr)
        start.fastts("ftp", token: TK.slashScheme, defaultToken: TK.word, jr: wordjr)
        start.fastts("ftps", token: TK.slashScheme, defaultToken: TK.word, jr: wordjr)
        groups.add(TK.scheme, flags: [Group.scheme, Group.ascii])
        groups.add(TK.slashScheme, flags: [Group.slashscheme, Group.ascii])

        start.ts("localhost", token: TK.localhost, flags: [Group.ascii], groups: groups)

        // Anything else is a symbol.
        start.jd = S(TK.sym)
        return start
    }

    /// linkify's parser `init`.
    private static func buildParser(groups: Groups) -> Builder<String> {
        typealias S = Builder<String>
        let domainGroup = groups.list(Group.domain)

        // Tokens a URL can end in.
        let qsAccepting = domainGroup + [
            TK.ampersand, TK.asterisk, TK.at, TK.backslash, TK.backtick, TK.caret, TK.dollar,
            TK.equals, TK.hyphen, TK.num, TK.percent, TK.pipe, TK.plus, TK.pound, TK.slash,
            TK.sym, TK.tilde, TK.underscore,
        ]
        // Tokens a URL can hold but not end in.
        let qsNonAccepting = [
            TK.apostrophe, TK.colon, TK.comma, TK.dot, TK.exclamation, TK.percent, TK.query,
            TK.quote, TK.semi, TK.openAngle, TK.closeAngle, TK.openBrace, TK.closeBrace,
            TK.closeBracket, TK.openBracket, TK.openParen, TK.closeParen, TK.fullWidthLeftParen,
            TK.fullWidthRightParen, TK.leftCorner, TK.rightCorner, TK.leftWhiteCorner,
            TK.rightWhiteCorner, TK.fullWidthLess, TK.fullWidthGreater,
        ]
        // Tokens an email's local part can hold.
        let localpartAccepting = [
            TK.ampersand, TK.apostrophe, TK.asterisk, TK.backslash, TK.backtick, TK.caret,
            TK.dollar, TK.equals, TK.hyphen, TK.openBrace, TK.closeBrace, TK.percent, TK.pipe,
            TK.plus, TK.pound, TK.query, TK.slash, TK.sym, TK.tilde, TK.underscore,
        ]

        let start = S()
        let localpart = start.tt(TK.tilde)
        localpart.ta(localpartAccepting, localpart)
        localpart.ta(domainGroup, localpart)
        let domain = S(), scheme = S(), slashScheme = S()
        start.ta(domainGroup, domain)
        start.ta(groups.list(Group.scheme), scheme)
        start.ta(groups.list(Group.slashscheme), slashScheme)

        domain.ta(localpartAccepting, localpart)
        domain.ta(domainGroup, domain)
        let localpartAt = domain.tt(TK.at)
        localpart.tt(TK.at, localpartAt)
        scheme.tt(TK.at, localpartAt)
        slashScheme.tt(TK.at, localpartAt)
        let localpartDot = localpart.tt(TK.dot)
        localpartDot.ta(localpartAccepting, localpart)
        localpartDot.ta(domainGroup, localpart)
        let emailDomain = S()
        localpartAt.ta(domainGroup, emailDomain)
        emailDomain.ta(domainGroup, emailDomain)
        let emailDomainDot = emailDomain.tt(TK.dot)
        emailDomainDot.ta(domainGroup, emailDomain)
        let email = S(Linkify.Kind.email.rawValue)
        emailDomainDot.ta(groups.list(Group.tld), email)
        emailDomainDot.ta(groups.list(Group.utld), email)
        localpartAt.tt(TK.localhost, email)

        let emailDomainHyphen = emailDomain.tt(TK.hyphen)
        emailDomainHyphen.tt(TK.hyphen, emailDomainHyphen)
        emailDomainHyphen.ta(domainGroup, emailDomain)
        email.ta(domainGroup, emailDomain)
        email.tt(TK.dot, emailDomainDot)
        email.tt(TK.hyphen, emailDomainHyphen)

        let domainHyphen = domain.tt(TK.hyphen)
        let domainDot = domain.tt(TK.dot)
        domainHyphen.tt(TK.hyphen, domainHyphen)
        domainHyphen.ta(domainGroup, domain)
        domainDot.ta(localpartAccepting, localpart)
        domainDot.ta(domainGroup, domain)
        let domainDotTld = S(Linkify.Kind.url.rawValue)
        domainDot.ta(groups.list(Group.tld), domainDotTld)
        domainDot.ta(groups.list(Group.utld), domainDotTld)
        domainDotTld.ta(domainGroup, domain)
        domainDotTld.ta(localpartAccepting, localpart)
        domainDotTld.tt(TK.dot, domainDot)
        domainDotTld.tt(TK.hyphen, domainHyphen)
        domainDotTld.tt(TK.at, localpartAt)
        let domainDotTldColon = domainDotTld.tt(TK.colon)
        let domainDotTldColonPort = S(Linkify.Kind.url.rawValue)
        domainDotTldColon.ta(groups.list(Group.numeric), domainDotTldColonPort)

        let url = S(Linkify.Kind.url.rawValue)
        let urlNonaccept = S()
        url.ta(qsAccepting, url)
        url.ta(qsNonAccepting, urlNonaccept)
        urlNonaccept.ta(qsAccepting, url)
        urlNonaccept.ta(qsNonAccepting, urlNonaccept)

        domainDotTld.tt(TK.slash, url)
        domainDotTldColonPort.tt(TK.slash, url)
        domainDotTld.tt(TK.query, urlNonaccept)
        domainDotTld.tt(TK.pound, url)
        domainDotTldColonPort.tt(TK.query, urlNonaccept)
        domainDotTldColonPort.tt(TK.pound, url)

        let schemeColon = scheme.tt(TK.colon)
        let slashSchemeColon = slashScheme.tt(TK.colon)
        let slashSchemeColonSlash = slashSchemeColon.tt(TK.slash)
        let uriPrefix = slashSchemeColonSlash.tt(TK.slash)

        scheme.ta(domainGroup, domain)
        scheme.tt(TK.dot, domainDot)
        scheme.tt(TK.hyphen, domainHyphen)
        slashScheme.ta(domainGroup, domain)
        slashScheme.tt(TK.dot, domainDot)
        slashScheme.tt(TK.hyphen, domainHyphen)

        schemeColon.ta(domainGroup, url)
        schemeColon.tt(TK.slash, url)
        schemeColon.tt(TK.query, url)
        uriPrefix.ta(domainGroup, url)
        uriPrefix.ta(qsAccepting, url)
        uriPrefix.tt(TK.slash, url)

        let bracketPairs = [
            (TK.openBrace, TK.closeBrace), (TK.openBracket, TK.closeBracket),
            (TK.openParen, TK.closeParen), (TK.openAngle, TK.closeAngle),
            (TK.fullWidthLeftParen, TK.fullWidthRightParen), (TK.leftCorner, TK.rightCorner),
            (TK.leftWhiteCorner, TK.rightWhiteCorner), (TK.fullWidthLess, TK.fullWidthGreater),
        ]
        for (open, close) in bracketPairs {
            let urlOpen = url.tt(open)
            urlNonaccept.tt(open, urlOpen)
            let urlOpenQ = S(Linkify.Kind.url.rawValue)
            urlOpen.ta(qsAccepting, urlOpenQ)
            let urlOpenSyms = S()
            urlOpen.ta(qsNonAccepting, urlOpenSyms)
            // The closing bracket stays in the URL. Set after qsNonAccepting so it wins.
            urlOpen.tt(close, url)
            urlOpenQ.ta(qsAccepting, urlOpenQ)
            urlOpenQ.ta(qsNonAccepting, urlOpenSyms)
            urlOpenSyms.ta(qsAccepting, urlOpenQ)
            urlOpenSyms.ta(qsNonAccepting, urlOpenSyms)
            urlOpenQ.tt(close, url)
            urlOpenSyms.tt(close, url)
        }
        start.tt(TK.localhost, domainDotTld)
        start.tt(TK.nl, token: Linkify.Kind.nl.rawValue)
        return start
    }

    /// linkify's scanner `run`. Only A-Z are lowercased, so offsets never move.
    private static func scan(_ text: String) -> [ScanToken] {
        let machine = machines.scanner
        var chars: [(key: Unicode.Scalar, length: Int)] = []
        for scalar in text.unicodeScalars {
            let lowered = (0x41...0x5A).contains(scalar.value) ? Unicode.Scalar(scalar.value + 0x20)! : scalar
            chars.append((lowered, scalar.utf16.count))
        }
        var tokens: [ScanToken] = []
        var cursor = 0
        var charCursor = 0
        while charCursor < chars.count {
            var state = 0
            var tokenLength = 0
            var latestAccepting: Int?
            var sinceAccepts = -1
            var charsSinceAccepts = -1
            while charCursor < chars.count, let next = machine.go(state, chars[charCursor].key) {
                state = next
                if machine.nodes[state].t != nil {
                    sinceAccepts = 0
                    charsSinceAccepts = 0
                    latestAccepting = state
                } else if sinceAccepts >= 0 {
                    sinceAccepts += chars[charCursor].length
                    charsSinceAccepts += 1
                }
                tokenLength += chars[charCursor].length
                cursor += chars[charCursor].length
                charCursor += 1
            }
            cursor -= sinceAccepts
            charCursor -= charsSinceAccepts
            tokenLength -= sinceAccepts
            // The start state's default makes every first character accept, so this
            // always has a state. SYM is the safe answer if it ever did not.
            let type = latestAccepting.flatMap { machine.nodes[$0].t } ?? TK.sym
            tokens.append(ScanToken(t: type, s: cursor - tokenLength, e: cursor))
        }
        return tokens
    }

    /// A parsed token: its kind and the scanner tokens it spans.
    private struct Multi {
        let kind: Kind
        let tokens: Range<Int>

        func match(units: [UTF16.CodeUnit], tokens scanned: [ScanToken], defaultProtocol: String) -> Match {
            let start = scanned[tokens.lowerBound].s
            let end = scanned[tokens.upperBound - 1].e
            let value = String(decoding: units[start..<end], as: UTF16.self)
            let href: String
            switch kind {
            case .url:
                // `hasProtocol`: a scheme then a colon, unless the first token is localhost.
                let hasProtocol = tokens.count >= 2
                    && scanned[tokens.lowerBound].t != TK.localhost
                    && scanned[tokens.lowerBound + 1].t == TK.colon
                href = hasProtocol ? value : "\(defaultProtocol)://\(value)"
            case .email:
                href = "mailto:" + value
            case .text, .nl:
                href = value
            }
            return Match(type: kind, value: value, href: href, isLink: kind == .url || kind == .email, start: start, end: end)
        }
    }

    /// linkify's parser `run`, with its memo of states that cannot reach an accepting
    /// state from a given position (it keeps runs like `a.a.a.a…` linear).
    private static func parse(_ tokens: [ScanToken]) -> [Multi] {
        let machine = machines.parser
        let len = tokens.count
        var cursor = 0
        var multis: [Multi] = []
        var textStart: Int?
        var dead = [Set<Int>](repeating: [], count: len + 1)

        func closeText(at end: Int) {
            if let begin = textStart {
                multis.append(Multi(kind: .text, tokens: begin..<end))
                textStart = nil
            }
        }

        while cursor < len {
            var state = 0
            var secondState: Int?
            var multiLength = 0
            var latestAccepting: Int?
            var sinceAccepts = -1
            var visited: [Int] = []
            while cursor < len {
                secondState = machine.go(state, tokens[cursor].t)
                if secondState != nil { break }
                // A first token with nowhere to go is plain text.
                if textStart == nil { textStart = cursor }
                cursor += 1
            }
            while cursor < len, let next = secondState ?? machine.go(state, tokens[cursor].t) {
                secondState = nil
                state = next
                cursor += 1
                multiLength += 1
                if machine.nodes[state].t != nil {
                    sinceAccepts = 0
                    latestAccepting = state
                    visited = []
                } else {
                    if sinceAccepts >= 0 { sinceAccepts += 1 }
                    visited.append(state)
                    if dead[cursor].contains(state) { break }
                }
            }
            var position = cursor - visited.count + 1
            for state in visited {
                dead[position].insert(state)
                position += 1
            }
            if sinceAccepts < 0 {
                // Nothing accepted: the first token is text; try again from the next.
                cursor -= multiLength
                if cursor < len {
                    if textStart == nil { textStart = cursor }
                    cursor += 1
                }
            } else {
                cursor -= sinceAccepts
                multiLength -= sinceAccepts
                closeText(at: cursor - multiLength)
                let kind = latestAccepting.flatMap { machine.nodes[$0].t }.flatMap(Kind.init(rawValue:)) ?? .text
                multis.append(Multi(kind: kind, tokens: (cursor - multiLength)..<cursor))
            }
        }
        closeText(at: len)
        return multis
    }
}

// MARK: - Top-level domains

extension Linkify {
    // Copied from linkify.mjs 4.4.0 (`encodedTlds`, `encodedUtlds`), which encodes
    // https://data.iana.org/TLD/tlds-alpha-by-domain.txt. LinkifyTests checks the
    // decoded lists against the ones linkify-vectors.mjs reads from the same file.
    private static let encodedTlds = "aaa1rp3bb0ott3vie4c1le2ogado5udhabi7c0ademy5centure6ountant0s9o1tor4d0s1ult4e0g1ro2tna4f0l1rica5g0akhan5ency5i0g1rbus3force5tel5kdn3l0ibaba4pay4lfinanz6state5y2sace3tom5m0azon4ericanexpress7family11x2fam3ica3sterdam8nalytics7droid5quan4z2o0l2partments8p0le4q0uarelle8r0ab1mco4chi3my2pa2t0e3s0da2ia2sociates9t0hleta5torney7u0ction5di0ble3o3spost5thor3o0s4w0s2x0a2z0ure5ba0by2idu3namex4d1k2r0celona5laycard4s5efoot5gains6seball5ketball8uhaus5yern5b0c1t1va3cg1n2d1e0ats2uty4er2rlin4st0buy5t2f1g1h0arti5i0ble3d1ke2ng0o3o1z2j1lack0friday9ockbuster8g1omberg7ue3m0s1w2n0pparibas9o0ats3ehringer8fa2m1nd2o0k0ing5sch2tik2on4t1utique6x2r0adesco6idgestone9oadway5ker3ther5ussels7s1t1uild0ers6siness6y1zz3v1w1y1z0h3ca0b1fe2l0l1vinklein9m0era3p2non3petown5ital0one8r0avan4ds2e0er0s4s2sa1e1h1ino4t0ering5holic7ba1n1re3c1d1enter4o1rn3f0a1d2g1h0anel2nel4rity4se2t2eap3intai5ristmas6ome4urch5i0priani6rcle4sco3tadel4i0c2y3k1l0aims4eaning6ick2nic1que6othing5ud3ub0med6m1n1o0ach3des3ffee4llege4ogne5m0mbank4unity6pany2re3uter5sec4ndos3struction8ulting7tact3ractors9oking4l1p2rsica5untry4pon0s4rses6pa2r0edit0card4union9icket5own3s1uise0s6u0isinella9v1w1x1y0mru3ou3z2dad1nce3ta1e1ing3sun4y2clk3ds2e0al0er2s3gree4livery5l1oitte5ta3mocrat6ntal2ist5si0gn4v2hl2iamonds6et2gital5rect0ory7scount3ver5h2y2j1k1m1np2o0cs1tor4g1mains5t1wnload7rive4tv2ubai3pont4rban5vag2r2z2earth3t2c0o2deka3u0cation8e1g1mail3erck5nergy4gineer0ing9terprises10pson4quipment8r0icsson6ni3s0q1tate5t1u0rovision8s2vents5xchange6pert3osed4ress5traspace10fage2il1rwinds6th3mily4n0s2rm0ers5shion4t3edex3edback6rrari3ero6i0delity5o2lm2nal1nce1ial7re0stone6mdale6sh0ing5t0ness6j1k1lickr3ghts4r2orist4wers5y2m1o0o0d1tball6rd1ex2sale4um3undation8x2r0ee1senius7l1ogans4ntier7tr2ujitsu5n0d2rniture7tbol5yi3ga0l0lery3o1up4me0s3p1rden4y2b0iz3d0n2e0a1nt0ing5orge5f1g0ee3h1i0ft0s3ves2ing5l0ass3e1obal2o4m0ail3bh2o1x2n1odaddy5ld0point6f2odyear5g0le4p1t1v2p1q1r0ainger5phics5tis4een3ipe3ocery4up4s1t1u0cci3ge2ide2tars5ru3w1y2hair2mburg5ngout5us3bo2dfc0bank7ealth0care8lp1sinki6re1mes5iphop4samitsu7tachi5v2k0t2m1n1ockey4ldings5iday5medepot5goods5s0ense7nda3rse3spital5t0ing5t0els3mail5use3w2r1sbc3t1u0ghes5yatt3undai7ibm2cbc2e1u2d1e0ee3fm2kano4l1m0amat4db2mo0bilien9n0c1dustries8finiti5o2g1k1stitute6urance4e4t0ernational10uit4vestments10o1piranga7q1r0ish4s0maili5t0anbul7t0au2v3jaguar4va3cb2e0ep2tzt3welry6io2ll2m0p2nj2o0bs1urg4t1y2p0morgan6rs3uegos6kaufen5ddi3e0rryhotels6properties14fh2g1h1i0a1ds2m1ndle4tchen5wi3m1n1oeln3matsu5sher5p0mg2n2r0d1ed3uokgroup8w1y0oto4z2la0caixa5mborghini8er3nd0rover6xess5salle5t0ino3robe5w0yer5b1c1ds2ease3clerc5frak4gal2o2xus4gbt3i0dl2fe0insurance9style7ghting6ke2lly3mited4o2ncoln4k2ve1ing5k1lc1p2oan0s3cker3us3l1ndon4tte1o3ve3pl0financial11r1s1t0d0a3u0ndbeck6xe1ury5v1y2ma0drid4if1son4keup4n0agement7go3p1rket0ing3s4riott5shalls7ttel5ba2c0kinsey7d1e0d0ia3et2lbourne7me1orial6n0u2rck0msd7g1h1iami3crosoft7l1ni1t2t0subishi9k1l0b1s2m0a2n1o0bi0le4da2e1i1m1nash3ey2ster5rmon3tgage6scow4to0rcycles9v0ie4p1q1r1s0d2t0n1r2u0seum3ic4v1w1x1y1z2na0b1goya4me2vy3ba2c1e0c1t0bank4flix4work5ustar5w0s2xt0direct7us4f0l2g0o2hk2i0co2ke1on3nja3ssan1y5l1o0kia3rton4w0ruz3tv4p1r0a1w2tt2u1yc2z2obi1server7ffice5kinawa6layan0group9lo3m0ega4ne1g1l0ine5oo2pen3racle3nge4g0anic5igins6saka4tsuka4t2vh3pa0ge2nasonic7ris2s1tners4s1y3y2ccw3e0t2f0izer5g1h0armacy6d1ilips5one2to0graphy6s4ysio5ics1tet2ures6d1n0g1k2oneer5zza4k1l0ace2y0station9umbing5s3m1n0c2ohl2ker3litie5rn2st3r0axi3ess3ime3o0d0uctions8f1gressive8mo2perties3y5tection8u0dential9s1t1ub2w0c2y2qa1pon3uebec3st5racing4dio4e0ad1lestate6tor2y4cipes5d0umbrella9hab3ise0n3t2liance6n0t0als5pair3ort3ublican8st0aurant8view0s5xroth6ich0ardli6oh3l1o1p2o0cks3deo3gers4om3s0vp3u0gby3hr2n2w0e2yukyu6sa0arland6fe0ty4kura4le1on3msclub4ung5ndvik0coromant12ofi4p1rl2s1ve2xo3b0i1s2c0b1haeffler7midt4olarships8ol3ule3warz5ience5ot3d1e0arch3t2cure1ity6ek2lect4ner3rvices6ven3w1x0y3fr2g1h0angrila6rp3ell3ia1ksha5oes2p0ping5uji3w3i0lk2na1gles5te3j1k0i0n2y0pe4l0ing4m0art3ile4n0cf3o0ccer3ial4ftbank4ware6hu2lar2utions7ng1y2y2pa0ce3ort2t3r0l2s1t0ada2ples4r1tebank4farm7c0group6ockholm6rage3e3ream4udio2y3yle4u0cks3pplies3y2ort5rf1gery5zuki5v1watch4iss4x1y0dney4stems6z2tab1ipei4lk2obao4rget4tamotors6r2too4x0i3c0i2d0k2eam2ch0nology8l1masek5nnis4va3f1g1h0d1eater2re6iaa2ckets5enda4ps2res2ol4j0maxx4x2k0maxx5l1m0all4n1o0day3kyo3ols3p1ray3shiba5tal3urs3wn2yota3s3r0ade1ing4ining5vel0ers0insurance16ust3v2t1ube2i1nes3shu4v0s2w1z2ua1bank3s2g1k1nicom3versity8o2ol2ps2s1y1z2va0cations7na1guard7c1e0gas3ntures6risign5mögensberater2ung14sicherung10t2g1i0ajes4deo3g1king4llas4n1p1rgin4sa1ion4va1o3laanderen9n1odka3lvo3te1ing3o2yage5u2wales2mart4ter4ng0gou5tch0es6eather0channel12b0cam3er2site5d0ding5ibo2r3f1hoswho6ien2ki2lliamhill9n0dows4e1ners6me2oodside6rk0s2ld3w2s1tc1f3xbox3erox4ihuan4n2xx2yz3yachts4hoo3maxun5ndex5e1odobashi7ga2kohama6u0tube6t1un3za0ppos4ra3ero3ip2m1one3uerich6w2"
    private static let encodedUtlds = "ελ1υ2бг1ел3дети4ею2католик6ом3мкд2он1сква6онлайн5рг3рус2ф2сайт3рб3укр3қаз3հայ3ישראל5קום3ابوظبي5رامكو5لاردن4بحرين5جزائر5سعودية6عليان5مغرب5مارات5یران5بارت2زار4يتك3ھارت5تونس4سودان3رية5شبكة4عراق2ب2مان4فلسطين6قطر3كاثوليك6وم3مصر2ليسيا5وريتانيا7قع4همراه5پاکستان7ڀارت4कॉम3नेट3भारत0म्3ोत5संगठन5বাংলা5ভারত2ৰত4ਭਾਰਤ4ભારત4ଭାରତ4இந்தியா6லங்கை6சிங்கப்பூர்11భారత్5ಭಾರತ4ഭാരതം5ලංකා4คอม3ไทย3ລາວ3გე2みんな3アマゾン4クラウド4グーグル4コム2ストア3セール3ファッション6ポイント4世界2中信1国1國1文网3亚马逊3企业2佛山2信息2健康2八卦2公司1益2台湾1灣2商城1店1标2嘉里0大酒店5在线2大拿2天主教3娱乐2家電2广东2微博2慈善2我爱你3手机2招聘2政务1府2新加坡2闻2时尚2書籍2机构2淡马锡3游戏2澳門2点看2移动2组织机构4网址1店1站1络2联通2谷歌2购物2通販2集团2電訊盈科4飞利浦3食品2餐厅2香格里拉3港2닷넷1컴2삼성2한국2"
}
