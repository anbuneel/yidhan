import Foundation

/// The passphrase setup suggests (`src/lib/passphraseGenerator.ts`, item 27).
///
/// Six words drawn uniformly from the web's list, joined by hyphens:
/// `maple-orbit-velvet-harbor-candle-ripple`. With 1,831 words that is about 65 bits.
/// The words are lowercase a to z, so every result has two character classes and at
/// least 23 characters, and passes `PassphrasePolicy` (the tests check the shortest case
/// and a large sample).
///
/// The list ships as `passphrase-words.txt`, a copy of `src/data/passphraseWords.ts`.
/// `PassphraseWordListTests` fails when the two differ.
///
/// A suggestion is a secret. Nothing here logs, stores or sends it.
public enum PassphraseSuggestion {
    public static let wordCount = 6
    public static let separator = "-"

    /// The length of the web's `PASSPHRASE_WORDS`. `PassphraseWordListTests` checks it
    /// against `src/data/passphraseWords.ts`, so a change there fails until this moves.
    public static let expectedWordCount = 1831

    /// The web's `PASSPHRASE_WORDS`, in its order. Empty when the bundled file is
    /// missing or is not the expected list, and then `make()` offers nothing and step 1
    /// asks the reader to type their own.
    public static let words: [String] = usable(loadWords())

    /// A new suggestion from the system's secure random source. Nil when the bundled
    /// list is missing or not the expected one.
    public static func make() -> String? {
        // `words` is checked once, when it loads.
        guard !words.isEmpty else { return nil }
        var generator = SystemRandomNumberGenerator()
        return draw(from: words) { UInt32.random(in: .min ... .max, using: &generator) }
    }

    /// Whether `passphrase` has the shape `make()` gives: six words from the list, joined by
    /// hyphens (`isGeneratedPassphrase`). False when the list is missing.
    public static func isSuggestion(_ passphrase: String) -> Bool {
        let picked = passphrase.components(separatedBy: separator)
        return picked.count == wordCount && picked.allSatisfy(wordSet.contains)
    }

    private static let wordSet = Set(words)

    /// A suggestion from `next`, for tests. Nil unless `words` is the expected list.
    static func make(words: [String], next: () -> UInt32) -> String? {
        // Fails closed: six words from a truncated list would still pass the policy.
        guard !usable(words).isEmpty else { return nil }
        return draw(from: words, next: next)
    }

    private static func draw(from words: [String], next: () -> UInt32) -> String {
        var picked: [String] = []
        for _ in 0..<wordCount {
            picked.append(words[uniformIndex(below: words.count, next: next)])
        }
        return picked.joined(separator: separator)
    }

    /// `uniformIndex`: an index below `count`, by rejection sampling. A 32-bit value in
    /// the last, partial block of 2^32 is drawn again, so no word is likelier than another.
    static func uniformIndex(below count: Int, next: () -> UInt32) -> Int {
        precondition(count >= 1 && UInt64(count) <= 1 << 32, "count must be from 1 to 2^32")
        let range: UInt64 = 1 << 32
        let limit = range - range % UInt64(count)
        while true {
            let value = UInt64(next())
            if value < limit { return Int(value % UInt64(count)) }
        }
    }

    /// `words` when it is the expected list: the exact count, each word three to eight
    /// lowercase letters, no word twice. Otherwise empty.
    static func usable(_ words: [String]) -> [String] {
        guard
            words.count == expectedWordCount,
            Set(words).count == words.count,
            words.allSatisfy({ $0.wholeMatch(of: /[a-z]{3,8}/) != nil })
        else { return [] }
        return words
    }

    /// One word per line. Lines that start with `#` (the licence) and blank lines are
    /// skipped.
    static func parse(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    private static func loadWords() -> [String] {
        guard
            let url = Bundle.module.url(forResource: "passphrase-words", withExtension: "txt"),
            let text = try? String(contentsOf: url, encoding: .utf8)
        else { return [] }
        return parse(text)
    }
}
