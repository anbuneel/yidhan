import Foundation

/// The free-text index over the decrypted library, written by hand after MiniSearch 7.2
/// (`minisearch` in `package.json`), with the options `useNoteSearch.ts` passes.
///
/// It holds plaintext. It lives in memory only: it is never written to disk, logged,
/// encoded, put on the pasteboard or kept in state restoration (`CLAUDE.md`, Library;
/// a persisted index is roadmap item 142). `LibrarySearch` owns the only copy and drops
/// it with the library.
///
/// What matches what, as on the web:
/// - Text splits on newlines, spaces and punctuation, and is lowercased.
/// - Words of two or more UTF-16 units match as a prefix; a one-unit word matches only
///   itself. Words of four or more also match with edits: one edit up to seven units,
///   two from eight. A quoted phrase uses neither.
/// - BM25+ (k 1.2, b 0.7, d 0.5) per field, title boosted 8, content 1; prefix matches
///   weighted 0.85 and fuzzy matches 0.65, falling with distance; the words of one term
///   are ANDed and the score multiplied by the number of distinct words.
///
/// Where the score can differ from MiniSearch:
/// - MiniSearch adds up a word's prefix and fuzzy matches in the order of its radix tree;
///   this adds them in sorted order. Floating-point sums can then differ in the last
///   bits, so two notes whose scores are within about 1e-12 could swap. Exact ties break
///   by id on both sides.
/// - The web reconciles its index in place, and MiniSearch keeps removed notes' terms
///   until it vacuums them, which nudges document counts and average lengths. This index
///   is rebuilt whole on each library load, so it matches a freshly built MiniSearch.
/// - The note text comes from `SearchText.plainText(fromHTML:)`, which keeps blocks apart
///   where the web runs them together.
public struct NoteSearchIndex: Sendable {
    enum Field: Int, Sendable {
        case title = 0
        case content = 1

        /// `boost: { title: 8, content: 1 }`, in MiniSearch's field order.
        var boost: Double { self == .title ? 8 : 1 }
    }

    struct Document: Sendable {
        let id: LowercaseUUID
        /// The title and content, lowercased, for quoted phrases.
        let titleLower: String
        let contentLower: String
        /// MiniSearch's field length: the number of distinct raw tokens, empty ones too.
        let fieldLength: (title: Int, content: Int)
    }

    struct Posting: Sendable {
        let document: Int32
        let frequency: Int32
    }

    private(set) var documents: [Document] = []
    /// Term text as UTF-16 units, by term number.
    private var termUnits: [[UInt16]] = []
    private var termNumbers: [ExactString: Int32] = [:]
    /// Postings by term number, per field, in document order.
    private var titlePostings: [[Posting]] = []
    private var contentPostings: [[Posting]] = []
    /// Term numbers sorted by their units, for prefix ranges.
    private var sortedTerms: [Int32] = []
    /// Term numbers by length in units, for fuzzy candidates.
    private var termsByLength: [Int: [Int32]] = [:]
    private var averageFieldLength: (title: Double, content: Double) = (0, 0)

    /// The ids of the notes in the index.
    public var documentIds: [LowercaseUUID] { documents.map(\.id) }
    public var isEmpty: Bool { documents.isEmpty }
    public static let empty = NoteSearchIndex()

    private init() {}

    /// Builds the index from the library, in library order. Locked notes are left out:
    /// they have no text, and their id and empty title must never match. Returns nil if
    /// the task is cancelled part way, so a lock mid-build leaves nothing behind.
    public static func build(_ notes: [LibraryNote]) -> NoteSearchIndex? {
        var index = NoteSearchIndex()
        for (position, note) in notes.enumerated() {
            if position % 64 == 0, Task.isCancelled { return nil }
            guard !note.decryptionFailed else { continue }
            index.add(note)
        }
        if Task.isCancelled { return nil }
        index.finish()
        return index
    }

    private mutating func add(_ note: LibraryNote) {
        let number = Int32(documents.count)
        let content = SearchText.plainText(fromHTML: note.content)
        let titleLength = addField(note.title, field: .title, document: number)
        let contentLength = addField(content, field: .content, document: number)
        documents.append(Document(
            id: note.id,
            titleLower: SearchText.lowercased(note.title),
            contentLower: SearchText.lowercased(content),
            fieldLength: (titleLength, contentLength)
        ))
        // `addFieldLength`: a running average, in MiniSearch's order of operations.
        let count = Double(documents.count - 1)
        averageFieldLength.title = (averageFieldLength.title * count + Double(titleLength)) / (count + 1)
        averageFieldLength.content = (averageFieldLength.content * count + Double(contentLength)) / (count + 1)
    }

    /// Adds one field's terms and returns its length.
    private mutating func addField(_ text: String, field: Field, document: Int32) -> Int {
        let raw = SearchText.rawTokens(text)
        let length = Set(raw.map(ExactString.init)).count
        var frequencies: [Int32: Int32] = [:]
        var order: [Int32] = []
        for token in raw where !token.isEmpty {
            let term = termNumber(for: SearchText.lowercased(token))
            if frequencies[term] == nil { order.append(term) }
            frequencies[term, default: 0] += 1
        }
        for term in order {
            let posting = Posting(document: document, frequency: frequencies[term]!)
            if field == .title {
                titlePostings[Int(term)].append(posting)
            } else {
                contentPostings[Int(term)].append(posting)
            }
        }
        return length
    }

    private mutating func termNumber(for term: String) -> Int32 {
        let key = ExactString(term)
        if let number = termNumbers[key] { return number }
        let number = Int32(termUnits.count)
        termNumbers[key] = number
        termUnits.append(Array(term.utf16))
        titlePostings.append([])
        contentPostings.append([])
        return number
    }

    private mutating func finish() {
        sortedTerms = Array(0..<Int32(termUnits.count))
        sortedTerms.sort { termUnits[Int($0)].lexicographicallyPrecedes(termUnits[Int($1)]) }
        for number in sortedTerms {
            termsByLength[termUnits[Int(number)].count, default: []].append(number)
        }
    }

    // MARK: Searching

    /// One note's result for a search term: `score`, and for each index term that
    /// matched, the fields it matched in (MiniSearch's `match`).
    struct Hit: Sendable {
        var score: Double
        var match: [Int32: [Field]]
        var sourceTerms: [String]
    }

    func termText(_ number: Int32) -> String {
        String(decoding: termUnits[Int(number)], as: UTF16.self)
    }

    /// `index.search(value, options)` for one free-text term from the query, with the
    /// options of `searchTerm` in `useNoteSearch.ts`. Keys are document numbers.
    func search(_ term: SearchTextTerm) -> [Int32: Hit] {
        let words = SearchText.terms(term.value)
        guard !words.isEmpty else { return [:] }
        var combined: [Int32: Hit]?
        for word in words {
            let units = Array(word.utf16)
            let prefix = !term.quoted && units.count >= 2
            let fuzzy: Double? = !term.quoted && units.count >= 4 ? 0.2 : nil
            let hits = searchWord(word, units: units, prefix: prefix, fuzzy: fuzzy)
            guard let previous = combined else {
                combined = hits
                continue
            }
            // The AND combinator: keep notes in both, add scores, merge matches with
            // the later word's fields winning for the same term (`Object.assign`).
            var next: [Int32: Hit] = [:]
            for (document, hit) in hits {
                guard var existing = previous[document] else { continue }
                for source in hit.sourceTerms where !existing.sourceTerms.contains(source) {
                    existing.sourceTerms.append(source)
                }
                existing.score += hit.score
                existing.match.merge(hit.match) { _, later in later }
                next[document] = existing
            }
            combined = next
        }
        // `search` multiplies each score by the number of distinct query words matched.
        return (combined ?? [:]).mapValues { hit in
            var hit = hit
            hit.score *= Double(max(hit.sourceTerms.count, 1))
            return hit
        }
    }

    /// `executeQuerySpec` for one word.
    private func searchWord(_ word: String, units: [UInt16], prefix: Bool, fuzzy: Double?) -> [Int32: Hit] {
        var results: [Int32: Hit] = [:]
        let exact = termNumbers[ExactString(word)]
        if let exact {
            addResults(source: word, derived: exact, weight: 1, into: &results)
        }

        var prefixMatches: Set<Int32> = []
        if prefix {
            for number in prefixRange(units) {
                prefixMatches.insert(number)
                let length = termUnits[Int(number)].count
                let distance = length - units.count
                if distance == 0 { continue }
                let weight = 0.85 * Double(length) / (Double(length) + 0.3 * Double(distance))
                addResults(source: word, derived: number, weight: weight, into: &results)
            }
        }

        if let fuzzy {
            let rounded = (Double(units.count) * fuzzy + 0.5).rounded(.down)
            let maxDistance = min(2, Int(rounded))
            if maxDistance > 0 {
                for length in max(0, units.count - maxDistance)...(units.count + maxDistance) {
                    for number in termsByLength[length] ?? [] where !prefixMatches.contains(number) {
                        guard let distance = Self.editDistance(units, termUnits[Int(number)], limit: maxDistance), distance > 0 else { continue }
                        let weight = 0.65 * Double(length) / (Double(length) + Double(distance))
                        addResults(source: word, derived: number, weight: weight, into: &results)
                    }
                }
            }
        }
        return results
    }

    /// `termResults`: BM25+ for every note holding the term, per field.
    private func addResults(source: String, derived: Int32, weight: Double, into results: inout [Int32: Hit]) {
        for field in [Field.title, .content] {
            let postings = field == .title ? titlePostings[Int(derived)] : contentPostings[Int(derived)]
            if postings.isEmpty { continue }
            let average = field == .title ? averageFieldLength.title : averageFieldLength.content
            for posting in postings {
                let document = documents[Int(posting.document)]
                let length = field == .title ? document.fieldLength.title : document.fieldLength.content
                let raw = Self.bm25(
                    frequency: Double(posting.frequency),
                    matching: Double(postings.count),
                    total: Double(documents.count),
                    fieldLength: Double(length),
                    averageLength: average
                )
                let score = weight * field.boost * raw
                if var hit = results[posting.document] {
                    hit.score += score
                    if !hit.sourceTerms.contains(source) { hit.sourceTerms.append(source) }
                    hit.match[derived, default: []].append(field)
                    results[posting.document] = hit
                } else {
                    results[posting.document] = Hit(score: score, match: [derived: [field]], sourceTerms: [source])
                }
            }
        }
    }

    /// `calcBM25Score` with `{ k: 1.2, b: 0.7, d: 0.5 }`, in the same order of operations.
    static func bm25(frequency: Double, matching: Double, total: Double, fieldLength: Double, averageLength: Double) -> Double {
        let k = 1.2, b = 0.7, d = 0.5
        let inverseFrequency = log(1 + (total - matching + 0.5) / (matching + 0.5))
        return inverseFrequency * (d + frequency * (k + 1) / (frequency + k * (1 - b + b * fieldLength / averageLength)))
    }

    /// Every term that starts with `prefix`, the term itself included.
    private func prefixRange(_ prefix: [UInt16]) -> ArraySlice<Int32> {
        var low = 0
        var high = sortedTerms.count
        while low < high {
            let middle = (low + high) / 2
            if termUnits[Int(sortedTerms[middle])].lexicographicallyPrecedes(prefix) {
                low = middle + 1
            } else {
                high = middle
            }
        }
        var end = low
        while end < sortedTerms.count, termUnits[Int(sortedTerms[end])].starts(with: prefix) { end += 1 }
        return sortedTerms[low..<end]
    }

    /// Levenshtein distance over UTF-16 units, as MiniSearch's `fuzzySearch` counts it
    /// (insert, delete, replace; no transpositions). Nil when it is over `limit`.
    static func editDistance(_ a: [UInt16], _ b: [UInt16], limit: Int) -> Int? {
        if abs(a.count - b.count) > limit { return nil }
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            var rowMinimum = current[0]
            for j in 1...b.count {
                let replace = previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
                current[j] = min(replace, previous[j] + 1, current[j - 1] + 1)
                rowMinimum = min(rowMinimum, current[j])
            }
            if rowMinimum > limit { return nil }
            swap(&previous, &current)
        }
        return previous[b.count] <= limit ? previous[b.count] : nil
    }
}

/// A string compared and hashed by its code points, as JavaScript compares strings.
/// Swift's own `String ==` would make a composed and a decomposed word one term.
struct ExactString: Hashable, Sendable {
    let value: String

    init(_ value: String) {
        self.value = value
    }

    static func == (left: ExactString, right: ExactString) -> Bool {
        left.value.utf8.elementsEqual(right.value.utf8)
    }

    func hash(into hasher: inout Hasher) {
        var copy = value
        copy.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
    }
}
