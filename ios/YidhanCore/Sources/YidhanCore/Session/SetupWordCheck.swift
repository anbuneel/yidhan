import Foundation

/// Step 2 of setup for a suggested passphrase: two of its six words, typed back
/// (`src/components/PassphraseCheck.tsx`). It catches a reader who kept nothing. It cannot
/// prove that they did, so no copy says so.
///
/// It holds the passphrase, so it is a secret: in memory only, and gone with the setup.
struct SetupWordCheck: Sendable {
    let passphrase: String
    /// Two different positions, from 0, in reading order.
    let positions: [Int]

    /// Nil unless `passphrase` is a suggestion.
    init?(passphrase: String) {
        guard PassphraseSuggestion.isSuggestion(passphrase) else { return nil }
        var generator = SystemRandomNumberGenerator()
        self.passphrase = passphrase
        positions = Self.pick { UInt32.random(in: .min ... .max, using: &generator) }
    }

    /// `pickTwoWords`: each pair of positions is as likely as another.
    static func pick(next: () -> UInt32) -> [Int] {
        let first = PassphraseSuggestion.uniformIndex(below: PassphraseSuggestion.wordCount, next: next)
        let other = PassphraseSuggestion.uniformIndex(below: PassphraseSuggestion.wordCount - 1, next: next)
        return [first, other >= first ? other + 1 : other].sorted()
    }

    /// Ignores case and the spaces around a word. A keyboard adds both.
    func matches(_ typed: [String]) -> Bool {
        let words = passphrase.components(separatedBy: PassphraseSuggestion.separator)
        return typed.count == positions.count && zip(positions, typed).allSatisfy { position, text in
            text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == words[position]
        }
    }
}
