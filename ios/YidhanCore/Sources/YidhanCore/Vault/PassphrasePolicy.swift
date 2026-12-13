import Foundation

/// The rules a new passphrase must pass (`src/utils/passphrasePolicy.ts`). Setup and the
/// re-wrap check it themselves, so no caller can forget.
///
/// Everything counts UTF-16 code units, because the web counts with `String.length` and
/// tests with regular expressions that have no `u` flag. One emoji is 2 here and 1 in
/// Swift's `count`.
public enum PassphrasePolicy {
    public static let minimumUTF16Count = 12
    static let minimumStrengthScore = 2

    public enum StrengthLabel: String, Sendable, Equatable {
        case tooShort = "Too short"
        case weak = "Weak"
        case fair = "Fair"
        case good = "Good"
        case strong = "Strong"
    }

    public struct Strength: Sendable, Equatable {
        public let label: StrengthLabel
        /// 1 to 4. "Too short" and "Weak" are both 1.
        public let score: Int
    }

    public enum Violation: Error, Sendable, Equatable {
        case tooShort
        case tooFewCharacterClasses
        case tooWeak

        /// The web's message for this refusal.
        public var message: String {
            switch self {
            case .tooShort: "Passphrase must be at least \(PassphrasePolicy.minimumUTF16Count) characters"
            case .tooFewCharacterClasses: "Use a stronger passphrase. Mix words with spaces, numbers, or symbols."
            case .tooWeak: "Use a stronger passphrase. Add length, spaces, numbers, or symbols."
            }
        }
    }

    /// `evaluatePassphraseStrength`. Nil for an empty passphrase.
    public static func strength(of passphrase: String) -> Strength? {
        let length = passphrase.utf16.count
        guard length > 0 else { return nil }
        guard length >= minimumUTF16Count else { return Strength(label: .tooShort, score: 1) }

        var score = 1
        if length >= 16 { score += 1 }
        if length >= 20 { score += 1 }

        let classes = characterClassCount(passphrase)
        if classes >= 2 { score += 1 }
        if classes >= 3 { score += 1 }
        if classes == 4 { score += 1 }

        if score <= 1 { return Strength(label: .weak, score: 1) }
        if score <= 3 { return Strength(label: .fair, score: 2) }
        if score <= 5 { return Strength(label: .good, score: 3) }
        return Strength(label: .strong, score: 4)
    }

    /// `validatePassphrasePolicy`. Nil when the passphrase passes.
    public static func validate(_ passphrase: String) -> Violation? {
        guard passphrase.utf16.count >= minimumUTF16Count else { return .tooShort }
        guard characterClassCount(passphrase) >= 2 else { return .tooFewCharacterClasses }
        guard let strength = strength(of: passphrase), strength.score >= minimumStrengthScore else { return .tooWeak }
        return nil
    }

    /// How many of the four classes appear: `[a-z]`, `[A-Z]`, `\d`, `[^A-Za-z0-9]`. All
    /// four are ASCII ranges over code units, so `é`, a Tamil letter and each half of an
    /// emoji are all "other".
    static func characterClassCount(_ passphrase: String) -> Int {
        var lower = false
        var upper = false
        var digit = false
        var other = false
        for unit in passphrase.utf16 {
            switch unit {
            case 0x61...0x7A: lower = true
            case 0x41...0x5A: upper = true
            case 0x30...0x39: digit = true
            default: other = true
            }
        }
        return [lower, upper, digit, other].filter { $0 }.count
    }
}
