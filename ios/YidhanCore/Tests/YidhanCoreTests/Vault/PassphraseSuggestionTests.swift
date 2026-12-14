import Foundation
import Testing
@testable import YidhanCore

// The suggested passphrase in setup (`src/lib/passphraseGenerator.ts`). The word list
// must be the web's, word for word and in order; the draw must be uniform; every result
// must pass the policy.

/// The repository root, from this file's place in it.
enum RepoFiles {
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent() // Vault
        .deletingLastPathComponent() // YidhanCoreTests
        .deletingLastPathComponent() // Tests
        .deletingLastPathComponent() // YidhanCore
        .deletingLastPathComponent() // ios
        .deletingLastPathComponent()

    static func text(_ path: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// `PASSPHRASE_WORDS` as `src/data/passphraseWords.ts` writes it: the lines of the
    /// template literal inside `Object.freeze(` and `.trim().split('\n')`.
    static func webWords() throws -> [String] {
        let source = try text("src/data/passphraseWords.ts")
        let start = try #require(source.range(of: "Object.freeze(`"))
        let end = try #require(source.range(of: "`.trim().split('\\n')", range: start.upperBound..<source.endIndex))
        return source[start.upperBound..<end.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: "\n")
    }
}

@Suite("Passphrase word list")
struct PassphraseWordListTests {
    @Test func theBundledListIsTheWebsWordForWordInOrder() throws {
        let web = try RepoFiles.webWords()
        // A floor, so a parse that found nothing fails instead of comparing two empty lists.
        #expect(web.count == PassphraseSuggestion.expectedWordCount)
        #expect(PassphraseSuggestion.words.count == web.count)
        #expect(PassphraseSuggestion.words == web)
        if PassphraseSuggestion.words != web {
            let first = zip(PassphraseSuggestion.words, web).enumerated().first { $0.element.0 != $0.element.1 }
            Issue.record("first difference at \(first?.offset ?? min(web.count, PassphraseSuggestion.words.count))")
        }
    }

    @Test func everyWordIsThreeToEightLowercaseLettersAndUnique() {
        let words = PassphraseSuggestion.words
        #expect(!words.isEmpty)
        #expect(words.allSatisfy { $0.wholeMatch(of: /[a-z]{3,8}/) != nil })
        #expect(Set(words).count == words.count)
        // The web's promise: no two share their first four letters.
        #expect(Set(words.map { $0.prefix(4) }).count == words.count)
    }

    @Test func theLicenceLinesAreNotWords() {
        #expect(PassphraseSuggestion.parse("# a note\n\nmaple\n  orbit \n#x\n") == ["maple", "orbit"])
    }
}

@Suite("Passphrase suggestion")
struct PassphraseSuggestionTests {
    /// A source that returns `values` in order, and counts the draws.
    final class Source {
        var values: [UInt32]
        var draws = 0
        init(_ values: [UInt32]) { self.values = values }
        func next() -> UInt32 {
            draws += 1
            return values.removeFirst()
        }
    }

    // MARK: Should not fire

    @Test func aValueInTheLastPartialBlockIsDrawnAgainNotFoldedIn() {
        // 2^32 = 2,345,678 * 1831 + r. Values at or above 2^32 - r would make the first
        // r words likelier if folded in with %.
        let count = 1831
        let remainder = UInt32((UInt64(1) << 32) % UInt64(count))
        let limit = UInt32.max - remainder + 1
        #expect(remainder > 0)
        let source = Source([UInt32.max, limit, 5])
        #expect(PassphraseSuggestion.uniformIndex(below: count, next: source.next) == 5)
        #expect(source.draws == 3)
        // Just under the limit is kept.
        let kept = Source([limit - 1])
        #expect(PassphraseSuggestion.uniformIndex(below: count, next: kept.next) == Int((limit - 1) % UInt32(count)))
        #expect(kept.draws == 1)
    }

    @Test func aCountThatDividesTwoToThe32RejectsNothing() {
        let source = Source([UInt32.max])
        #expect(PassphraseSuggestion.uniformIndex(below: 1024, next: source.next) == 1023)
        #expect(source.draws == 1)
        let one = Source([UInt32.max])
        #expect(PassphraseSuggestion.uniformIndex(below: 1, next: one.next) == 0)
    }

    /// A truncated bundled file must not become a short list to draw from.
    @Test(arguments: [1, 10, 1830])
    func aShortListOffersNothing(count: Int) {
        let words = Array(PassphraseSuggestion.words.prefix(count))
        #expect(words.count == count)
        let source = Source(Array(repeating: 3, count: 6))
        #expect(PassphraseSuggestion.make(words: words, next: source.next) == nil)
        #expect(source.draws == 0)
        #expect(PassphraseSuggestion.usable(words).isEmpty)
    }

    @Test func aLongerListOffersNothingEither() {
        let words = PassphraseSuggestion.words + ["extra"]
        #expect(PassphraseSuggestion.make(words: words, next: { 0 }) == nil)
    }

    @Test func anEmptyListOffersNothing() {
        let source = Source([1, 2, 3, 4, 5, 6])
        #expect(PassphraseSuggestion.make(words: [], next: source.next) == nil)
        #expect(source.draws == 0)
    }

    /// The web's "Another one" is a fresh draw and does not compare it with the last
    /// one. A source that repeats gives the same words again, there and here.
    @Test func anotherDrawIsFreshAndNotComparedWithTheLast() {
        let words = PassphraseSuggestion.words
        let repeating = Source(Array(repeating: 42, count: 12))
        let first = PassphraseSuggestion.make(words: words, next: repeating.next)
        let second = PassphraseSuggestion.make(words: words, next: repeating.next)
        #expect(first == second)
        #expect(repeating.draws == 12, "six draws each, nothing more")
    }

    // MARK: Should fire

    @Test func sixWordsFromTheListJoinedByHyphensInDrawOrder() throws {
        let words = PassphraseSuggestion.words
        let source = Source([0, 1, 2, 1830, 1831, UInt32(1831 * 2 + 7)])
        let made = try #require(PassphraseSuggestion.make(words: words, next: source.next))
        #expect(made == [words[0], words[1], words[2], words[1830], words[0], words[7]].joined(separator: "-"))
        #expect(made.split(separator: "-").count == PassphraseSuggestion.wordCount)
        #expect(made == made.lowercased())
    }

    @Test func theShortestPossibleSuggestionPassesThePolicy() throws {
        let words = PassphraseSuggestion.words
        let shortest = try #require(words.min { $0.count < $1.count })
        let passphrase = Array(repeating: shortest, count: PassphraseSuggestion.wordCount).joined(separator: "-")
        #expect(passphrase.utf16.count == 23)
        #expect(PassphrasePolicy.validate(passphrase) == nil)
    }

    @Test func everySuggestionPassesThePolicyOverManyDraws() throws {
        let words = Set(PassphraseSuggestion.words)
        var seen = Set<String>()
        for _ in 0..<5000 {
            let made = try #require(PassphraseSuggestion.make())
            #expect(PassphrasePolicy.validate(made) == nil, "a suggestion failed the policy")
            let parts = made.split(separator: "-").map(String.init)
            #expect(parts.count == 6)
            #expect(parts.allSatisfy(words.contains))
            seen.insert(made)
        }
        // 65 bits: 5000 draws never repeat.
        #expect(seen.count == 5000)
    }

    @Test func theDrawIsRoughlyUniformOverASmallList() {
        // The secure source over a list of 7 words: each word close to a seventh.
        var generator = SystemRandomNumberGenerator()
        var counts = [Int](repeating: 0, count: 7)
        let draws = 70_000
        for _ in 0..<draws {
            counts[PassphraseSuggestion.uniformIndex(below: 7) { UInt32.random(in: .min ... .max, using: &generator) }] += 1
        }
        // Expected 10,000 each; 5 standard deviations is about 460.
        #expect(counts.allSatisfy { abs($0 - draws / 7) < 600 }, "\(counts)")
    }
}
