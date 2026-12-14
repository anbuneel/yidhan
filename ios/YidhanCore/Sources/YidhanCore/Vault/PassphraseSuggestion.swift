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

    /// The web's `PASSPHRASE_WORDS`, in its order. Empty if the bundled file is missing,
    /// and then `make()` offers nothing.
    public static let words: [String] = loadWords()

    /// A new suggestion from the system's secure random source. Nil when the word list
    /// did not load.
    public static func make() -> String? {
        var generator = SystemRandomNumberGenerator()
        return make(words: words) { UInt32.random(in: .min ... .max, using: &generator) }
    }

    /// A suggestion from `next`, for tests. Nil for an empty list.
    static func make(words: [String], next: () -> UInt32) -> String? {
        guard !words.isEmpty else { return nil }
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
