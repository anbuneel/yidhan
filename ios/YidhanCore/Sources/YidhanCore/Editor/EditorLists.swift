import Foundation

// List editing (milestone 167, session 4). TextKit has none, so it is written here.
//
// The reference for every rule is what the web editor stores after the same key or
// command. `scripts/note-html-corpus.mjs` records those results (the `edit` cases in
// `web-note-html.json`), and `EditorListCorpusTests` replays each one here. Where iOS
// differs on purpose, the case says why. The differences all come from one limit: an
// item holds one paragraph, then lists, so a web result outside that subset is replaced
// by the nearest one inside it.
//
// The storage holds every list item as one paragraph whose kind is `.listItem(path)`:
// the lists it is in, outermost first (178). Each list has a number of its own, so items
// with the same path are items of one list. An item whose path is one level longer than
// the item before it starts a list nested in that item. Each list's number covers one
// unbroken stretch: when an edit splits a list, the part after the split gets a fresh
// number, so deleting what separated the two parts later leaves two lists, as the web
// does. Every structural edit ends with `repairNesting`, which keeps the flat paragraphs
// a tree the model can hold.

/// The kinds of list the editor edits: bullet and ordered (167-4), and checklists (178-2).
///
/// Tiptap keys a list by its item node: bullet and ordered lists hold `listItem`, a
/// checklist holds `taskItem`. Tab, Shift-Tab and the list commands look for the
/// innermost list of one family, so a key in a bullet item nested in a task item can act
/// on the task item. `isTask` names the family.
extension EditorListLevel {
    /// Ends a tree path that stands for a block inside an item (171-4): never a list of
    /// its own, and never in the text view, where `EditorBlockKind.inItem` holds the
    /// item's levels alone.
    static let continuation = EditorListLevel(kind: .bullet, number: -1)

    var isContinuation: Bool { number < 0 }
}

public enum EditorListKind: Hashable, Sendable {
    case bullet
    case ordered
    case task

    public func item(list: Int) -> EditorBlockKind {
        switch self {
        case .bullet: .bulletItem(list: list)
        case .ordered: .orderedItem(list: list)
        case .task: .taskItem(list: list)
        }
    }

    /// Whether this list holds task items rather than list items.
    public var isTask: Bool { self == .task }
}

extension EditorBlockKind {
    /// The kind of list this item is in (its own, innermost list); nil for a paragraph
    /// or heading.
    public var listKind: EditorListKind? { listPath?.list.kind }

    /// The kind of list the block is in: an item's own list, or for a block inside an
    /// item (171-4), the list of that item. The toolbar shows it as active.
    public var enclosingListKind: EditorListKind? { listKind ?? itemLevels?.last?.kind }

    var listNumber: Int? { listPath?.list.number }

    /// Whether this is a task item whose box is ticked.
    public var isChecked: Bool { listPath.map { $0.isTaskItem && $0.checked } ?? false }

    /// How many ticked task items each block sits inside. Inside one, its text is struck
    /// through and faded, and so is its marker, as on the web
    /// (`li[data-checked="true"] > div`); the fade compounds for each, as the web's nested
    /// opacity does. An item's own tick does not count, so its own box is not faded by it.
    /// `kinds` must start at the start of a run of list items, or before it.
    public static func tickedAncestors(_ kinds: [EditorBlockKind]) -> [Int] {
        // Whether the item at each depth is ticked, for the items nested in it.
        var tickedAtDepth: [Bool] = []
        return kinds.map { kind in
            if let levels = kind.itemLevels {
                // A block inside an item (171-4) is inside the item and those around it,
                // so the item's own tick fades and strikes it.
                tickedAtDepth = Array(tickedAtDepth.prefix(levels.count))
                return tickedAtDepth.filter { $0 }.count
            }
            guard let path = kind.listPath else {
                tickedAtDepth = []
                return 0
            }
            let depth = path.levels.count
            tickedAtDepth = Array(tickedAtDepth.prefix(depth - 1))
            let inside = tickedAtDepth.filter { $0 }.count
            while tickedAtDepth.count < depth - 1 { tickedAtDepth.append(false) }
            tickedAtDepth.append(kind.isChecked)
            return inside
        }
    }

    /// The same kind with the box unticked: what a new task item starts as.
    var unchecked: EditorBlockKind {
        guard case .listItem(var path) = self else { return self }
        path.checked = false
        return .listItem(path)
    }
}

/// The keys whose rules live here. The app maps UIKit's events to them.
public enum EditorKey: Hashable, Sendable {
    case returnKey
    case deleteBackward
    case deleteForward
    /// Tab on a hardware keyboard.
    case tab
    /// Shift-Tab on a hardware keyboard.
    case shiftTab
}

/// What a key did, for the app.
public enum EditorKeyOutcome: Equatable, Sendable {
    /// The engine changed the note. Set this selection; it is one undo step.
    case edited(NSRange)
    /// The note did not change, but the caret goes here.
    case moved(NSRange)
    /// Nothing happens.
    case unchanged
    /// An ordinary edit inside one paragraph: let UIKit make it, as typing.
    case system
}

extension EditorEngine {
    /// Runs a key at a selection.
    ///
    /// - Return: `insertParagraphBreak`.
    /// - Backspace straight after a Smart typography rule: undoes the rule.
    /// - Backspace and Delete: across a paragraph boundary, or over a selection that
    ///   crosses one, the rules below. Inside one paragraph, UIKit deletes as usual.
    /// - Tab: in a list, the items go one level in (`sinkListItems`). Anywhere else,
    ///   nothing: a tab character would be saved as a space, so Tab never types. (After a
    ///   checklist the web moves the paragraph into the last item as a second paragraph,
    ///   which the editor cannot hold.)
    /// - Shift-Tab: items go one level out, as on the web (`liftListItems`).
    public func press(_ key: EditorKey, at selection: NSRange) -> EditorKeyOutcome {
        let caret = { (location: Int) in EditorKeyOutcome.edited(NSRange(location: location, length: 0)) }
        switch key {
        case .returnKey:
            return caret(insertParagraphBreak(replacing: selection))
        case .deleteBackward, .deleteForward:
            // Backspace straight after a Smart typography rule puts back what was typed.
            if key == .deleteBackward, let caret = undoSmartTypography(at: selection) {
                return .edited(NSRange(location: caret, length: 0))
            }
            if selection.length > 0 {
                guard string.substring(with: selection).contains("\n") else { return .system }
                let marks = marksAcross(selection)
                let location = deleteSelection(selection)
                if let marks { pending = (location, marks) }
                return caret(location)
            }
            return key == .deleteBackward ? deleteBackward(at: selection.location) : deleteForward(at: selection.location)
        case .tab:
            if sinkListItems(for: selection) { return .edited(selection) }
            return moveIntoChecklistBefore(selection) ? .edited(selection) : .unchanged
        case .shiftTab:
            return liftListItems(for: selection) ? .edited(selection) : .unchanged
        }
    }

    // MARK: Delete

    /// Backspace with a caret. `.system` when this is an ordinary delete inside a
    /// paragraph that UIKit makes itself (one grapheme back), or there is nothing before
    /// the caret.
    ///
    /// - At the start of a list item: the item goes one level out (Tiptap's
    ///   `liftListItem`, `liftOneLevel`). A top-level item leaves its list as a
    ///   paragraph and the list splits around it; a nested item joins the list around
    ///   its own. First, middle, last and only item alike, and at the start of the
    ///   document too.
    /// - At the start of any other block: it joins the block before (`join`).
    ///
    /// Tiptap's list keymap runs its Backspace for list items and then for task items,
    /// each on what the one before left. So a bullet or numbered item that leaves its list
    /// as a paragraph right after a checklist then joins the checklist's last item, as a
    /// paragraph after a checklist does (178-2).
    func deleteBackward(at caret: Int) -> EditorKeyOutcome {
        let current = paragraph(at: caret)
        let kind = blockKind(of: current)
        let edited = { (location: Int) in EditorKeyOutcome.edited(NSRange(location: location, length: 0)) }
        // A caret on a rule is the rule selected: it goes (171-3).
        if kind.isRule { return edited(deleteRule(current)) }
        guard caret == current.content.location else { return .system }
        if kind.isCode {
            let lines = codeLines(of: current)
            if lines.first != current, let before = previous(current) {
                // Between two lines of one code block: they join.
                return edited(replace(NSRange(location: NSMaxRange(before.content), length: 1), with: "", marks: []))
            }
            // An empty code block, or one at the very start of the note, becomes a
            // paragraph outside every quote (CodeBlock's Backspace, `clearNodes`).
            if (lines.first == lines.last && current.content.length == 0) || caret == 0 {
                return edited(clearCode(current))
            }
        }
        if let path = kind.listPath {
            storage.beginEditing()
            liftOneLevel([current])
            repairNesting()
            storage.endEditing()
            pending = nil
            let lifted = paragraph(at: caret)
            if !path.isTaskItem, path.depth == 1, let before = previous(lifted),
               blockKind(of: before).listPath?.levels[0].kind == .task {
                return .edited(NSRange(location: join(before, lifted), length: 0))
            }
            return .edited(NSRange(location: caret, length: 0))
        }
        // A paragraph inside an item right after a list nested in that item joins that
        // list as its last item, as ProseMirror's `joinBackward` wraps it (171-4).
        if let levels = kind.itemLevels, kind.leafKind == .paragraph, ownQuotes(of: current).isEmpty,
           let before = previous(current), let beforePath = treePath(of: before),
           beforePath.depth > levels.count + (beforePath.list.isContinuation ? 1 : 0), beforePath.levels.starts(with: levels) {
            storage.beginEditing()
            setKind(.listItem(EditorListPath(Array(beforePath.levels.prefix(levels.count + 1)))), of: current)
            repairNesting()
            storage.endEditing()
            pending = nil
            return edited(caret)
        }
        let quotes = self.quotes(of: current)
        // After a list in the same quotes: the text joins the last block of the list's
        // last item, as the web's `joinBackward` does, also when that block is in a
        // quote inside the item (171-4).
        if treePath(of: current) == nil, !kind.isCode, let before = previous(current) {
            let beforeKind = blockKind(of: before)
            let beforeQuotes = self.quotes(of: before)
            let listQuotes = beforeKind.isInItem ? Array(beforeQuotes.prefix(outerQuoteCount(of: before))) : beforeQuotes
            if beforeKind.isListItem || beforeKind.isInItem, !beforeKind.leafKind.isRule, listQuotes == quotes,
               !quotes.isEmpty || beforeQuotes.count > quotes.count {
                return edited(joinBlocks(before, current))
            }
        }
        if !ownQuotes(of: current).isEmpty {
            storage.beginEditing()
            defer { storage.endEditing() }
            pending = nil
            let before = previous(current)
            let beforeQuotes = before.map(self.quotes(of:)) ?? []
            // Blockquote's Backspace: a block that is not the first in its quote leaves it.
            // The first one: ProseMirror's `joinBackward` lifts it out too, unless a quote
            // comes right before its own, and then the two quotes join.
            if let before, beforeQuotes.starts(with: quotes) == false {
                let shared = Self.sharedPrefix(beforeQuotes, quotes)
                if beforeQuotes.count > shared {
                    joinQuote(at: shared, startingAt: current, into: beforeQuotes[shared])
                    return edited(caret)
                }
            }
            liftOutOfQuote(current)
            return edited(caret)
        }
        guard let before = previous(current) else { return .system }
        let beforeKind = blockKind(of: before)
        let beforeQuotes = self.quotes(of: before)
        // The quotes before that this block is not in. A block inside an item is in its
        // item's quotes (171-4); anything else here is in none.
        if beforeQuotes.count > quotes.count, beforeQuotes.starts(with: quotes) {
            let extra = Array(beforeQuotes.dropFirst(quotes.count))
            // After a quote. Blockquote's Backspace joins the text to the quote's last
            // block when that is a paragraph, heading or code block directly in it.
            // Otherwise (`joinBackward`) the block moves into the quote, last.
            // A block inside an item is in a list, not directly in the quote (171-4).
            // A block inside an item is directly in the quote when the quote is its own,
            // inside the item; when the quote is around its list, it is in the list.
            if extra.count == 1, !beforeKind.isListItem, !beforeKind.isInItem || outerQuoteCount(of: before) == quotes.count,
               !beforeKind.isRule, !kind.isCode {
                return edited(joinBlocks(before, current))
            }
            storage.beginEditing()
            defer { storage.endEditing() }
            pending = nil
            let span = blockSpan(of: current)
            setQuotes(from: span.first, through: span.last) { _ in quotes + [extra[0]] }
            repairNesting()
            return edited(caret)
        }
        if beforeKind.isRule {
            // An empty paragraph goes and the caret lands on the rule, which the web
            // then has selected: the next Backspace deletes it, typing replaces it.
            if current.content.length == 0, !kind.isListItem, !isMultilineCode(current) {
                storage.beginEditing()
                defer { storage.endEditing() }
                pending = nil
                if current.terminator != nil {
                    storage.deleteCharacters(in: current.full)
                } else if let terminator = before.terminator {
                    // The rule keeps its kind, so one inside an item stays in it (171-4).
                    lastBlock = beforeKind
                    lastQuotes = beforeQuotes
                    lastAlign = nil
                    storage.deleteCharacters(in: NSRange(location: terminator, length: storage.length - terminator))
                }
                normalize(NSRange(location: before.content.location, length: 0))
                repairNesting()
                return edited(before.content.location)
            }
            return edited(deleteRule(before))
        }
        return edited(join(before, current))
    }

    /// A code block becomes a paragraph outside every quote, its lines joined by hard
    /// breaks: Tiptap's `clearNodes` on the block. Returns the caret, at its start.
    func clearCode(_ line: EditorParagraph) -> Int {
        let lines = codeLines(of: line)
        storage.beginEditing()
        defer { storage.endEditing() }
        pending = nil
        var current = lines.last
        while current.content.location > lines.first.content.location, let before = previous(current) {
            storage.replaceCharacters(in: NSRange(location: NSMaxRange(before.content), length: 1), with: NSAttributedString(string: EditorText.hardBreakString, attributes: [.yidhanBlock: blockValue(of: before)]))
            current = before
        }
        let joined = paragraph(at: lines.first.content.location)
        // Inside an item (171-4), only the quotes inside the item go.
        let own = ownQuotes(of: joined)
        let all = quotes(of: joined)
        setBlock(.paragraph, quotes: blockKind(of: joined).isInItem ? Array(all.dropLast(own.count)) : [], of: joined)
        normalize(joined.full)
        repairNesting()
        return joined.content.location
    }

    /// Forward delete with a caret. `.system` when this is an ordinary delete inside a
    /// paragraph that UIKit makes itself, or there is nothing after the caret.
    ///
    /// At the end of a block, what the web's list keymap does there:
    /// - an item before another item: the two join (across two lists, the rest of the
    ///   second list joins the first). Before its own first nested item the web puts
    ///   two paragraphs in the item, outside the subset; iOS joins the text;
    /// - a nested item before a paragraph: the paragraph's text joins the item;
    /// - the last item of a list before a heading: the heading's text joins the item;
    /// - the last item before a paragraph: the paragraph becomes the list's next item,
    ///   and a list of the same kind right after it joins too. An empty last item only
    ///   moves the caret to that paragraph, as the web does;
    /// - a paragraph or heading with text before an item: the item leaves its list;
    /// - a top-level item before a top-level item of the other family (a checklist and a
    ///   bullet or numbered list): as a paragraph before it, since Tiptap joins items of
    ///   one type only (178-2);
    /// - anything else: the two blocks join.
    func deleteForward(at caret: Int) -> EditorKeyOutcome {
        let current = paragraph(at: caret)
        let kind = blockKind(of: current)
        if kind.isRule { return .edited(NSRange(location: deleteRule(current), length: 0)) }
        guard caret == NSMaxRange(current.content), let after = next(current) else { return .system }
        let afterKind = blockKind(of: after)
        let stay = EditorKeyOutcome.edited(NSRange(location: caret, length: 0))
        let quotes = self.quotes(of: current)
        let afterQuotes = self.quotes(of: after)
        if afterQuotes != quotes {
            // A quote ends or starts here (171-3), as ProseMirror's `joinForward` and
            // `deleteBarrier` handle it.
            let shared = Self.sharedPrefix(quotes, afterQuotes)
            if shared < quotes.count, let afterPath = afterKind.listPath, let levels = kind.itemLevels,
               shared >= outerQuoteCount(of: current) {
                // After a quote inside an item (171-4). The next item of the same list
                // joins this item, as a paragraph after the quote.
                if afterPath.levels == levels {
                    storage.beginEditing()
                    defer { storage.endEditing() }
                    pending = nil
                    setKind(.inItem(levels: levels, leaf: .paragraph), of: after)
                    repairNesting()
                    return stay
                }
                // A list nested in the item: the web moves it into the quote, which the
                // editor cannot hold, so nothing changes.
                return .unchanged
            }
            if shared < quotes.count {
                storage.beginEditing()
                defer { storage.endEditing() }
                pending = nil
                if afterQuotes.count > shared {
                    // Two quotes meet: they join.
                    joinQuote(at: shared, startingAt: after, into: quotes[shared])
                    return stay
                }
                // The block after the quote moves into it, last: a whole list, a whole
                // code block, a rule, a paragraph or a heading.
                let last: EditorParagraph
                if afterKind.isListItem {
                    last = endOfList(from: after)
                } else {
                    last = blockSpan(of: after).last
                }
                setQuotes(from: after, through: last) { quotes in Array(quotes.prefix(shared)) + [self.quotes(of: current)[shared]] + Array(quotes.dropFirst(shared)) }
                repairNesting()
                return stay
            }
            // A quote starts after this block.
            if current.content.length == 0, !kind.isListItem, !isMultilineCode(current) {
                return .edited(NSRange(location: join(current, after), length: 0))
            }
            storage.beginEditing()
            defer { storage.endEditing() }
            pending = nil
            if let afterPath = afterKind.listPath {
                if afterPath.depth == 1 { setKind(.paragraph, of: after) }
                repairNesting()
            } else {
                liftOutOfQuote(after)
            }
            return stay
        }
        if afterKind.isRule {
            deleteRule(after)
            return stay
        }
        // Long items (171-4). A block inside an item after this one: its text joins.
        if afterKind.isInItem {
            return .edited(NSRange(location: join(current, after), length: 0))
        }
        if let levels = kind.itemLevels ?? kind.listPath?.levels, !kind.isCode,
           let afterPath = afterKind.listPath, afterPath.depth == levels.count + 1, afterPath.levels.starts(with: levels) {
            // Before the first item of a list nested in this item: that item's paragraph
            // moves into this item, after this block, as Tiptap's `joinItemForward` does.
            storage.beginEditing()
            setKind(.inItem(levels: levels, leaf: .paragraph), of: after)
            repairNesting()
            storage.endEditing()
            pending = nil
            return stay
        }
        if let levels = kind.itemLevels, !kind.isCode {
            if afterKind.isListItem || afterKind.leafKind != .paragraph || levels.count > 1 {
                return .edited(NSRange(location: join(current, after), length: 0))
            }
            if current.content.length == 0 { return .moved(NSRange(location: after.content.location, length: 0)) }
            // A paragraph after the item becomes the list's next item.
            storage.beginEditing()
            setKind(.listItem(EditorListPath(levels)), of: after)
            mergeAdjacentLists(around: after)
            storage.endEditing()
            pending = nil
            return stay
        }
        if kind.isCode, afterKind == kind {
            // Two lines of one code block join.
            return .edited(NSRange(location: replace(NSRange(location: caret, length: 1), with: "", marks: []), length: 0))
        }
        if kind.isListItem, afterKind.isCode {
            return .edited(NSRange(location: join(current, after), length: 0))
        }
        if let path = kind.listPath, let afterPath = afterKind.listPath, !(path.depth == 1 && afterPath.depth == 1 && path.isTaskItem != afterPath.isTaskItem) {
            // Long items (171-4), as Tiptap's `joinItemForward` makes them.
            if afterPath.depth == path.depth, afterPath.list != path.list,
               afterPath.levels.dropLast() == path.levels.dropLast(), afterPath.isTaskItem == path.isTaskItem {
                // The first item of the next list: its paragraph moves into this item,
                // and the rest of that list joins this one.
                storage.beginEditing()
                let end = endOfList(from: after)
                let depth = path.depth
                // The rest of that item (its blocks and nested lists) goes with its
                // paragraph into this item, and the rest of the list joins this one.
                if let rest = next(after), rest.content.location <= end.content.location {
                    rewriteLevels(from: rest, through: end) { levels in
                        if levels.count >= depth, levels[depth - 1] == afterPath.list { levels[depth - 1] = path.list }
                    }
                }
                setKind(.inItem(levels: path.levels, leaf: .paragraph), of: after)
                repairNesting()
                storage.endEditing()
                pending = nil
                return stay
            }
            if afterPath.levels == Array(path.levels.dropLast()), afterPath.isTaskItem != path.isTaskItem {
                // An item of the list around, of the other family: its paragraph moves
                // into the item before it, after this nested list.
                storage.beginEditing()
                setKind(.inItem(levels: afterPath.levels, leaf: .paragraph), of: after)
                repairNesting()
                storage.endEditing()
                pending = nil
                return stay
            }
        }
        if let path = kind.listPath {
            if let afterPath = afterKind.listPath, path.depth == 1, afterPath.depth == 1,
               path.isTaskItem != afterPath.isTaskItem {
                if current.content.length == 0 { return .moved(NSRange(location: after.content.location, length: 0)) }
                storage.beginEditing()
                setKind(.paragraph, of: after)
                repairNesting()
                storage.endEditing()
                pending = nil
                return stay
            }
            if afterKind.isListItem { return .edited(NSRange(location: join(current, after), length: 0)) }
            if case .heading = afterKind { return .edited(NSRange(location: join(current, after), length: 0)) }
            if path.depth > 1 { return .edited(NSRange(location: join(current, after), length: 0)) }
            if current.content.length == 0 { return .moved(NSRange(location: after.content.location, length: 0)) }
            storage.beginEditing()
            // The paragraph becomes a new item, so its box starts unticked.
            setKind(kind.unchecked, of: after)
            mergeAdjacentLists(around: after)
            storage.endEditing()
            pending = nil
            return stay
        }
        if afterKind.isListItem, current.content.length > 0 {
            storage.beginEditing()
            setKind(.paragraph, of: after)
            repairNesting()
            storage.endEditing()
            pending = nil
            return stay
        }
        return .edited(NSRange(location: join(current, after), length: 0))
    }

    /// Backspace or Delete across the `\n` between two paragraphs. The joined paragraph
    /// keeps the first one's kind, as ProseMirror's `joinBackward` does, with one
    /// exception it also makes: an empty paragraph or heading before a block is deleted
    /// whole, so the block keeps its own kind.
    func join(_ first: EditorParagraph, _ second: EditorParagraph) -> Int {
        guard first.terminator != nil else { return first.content.location }
        if first.content.length == 0, !blockKind(of: first).isListItem, !isMultilineCode(first) {
            storage.beginEditing()
            storage.deleteCharacters(in: first.full)
            normalize(NSRange(location: first.content.location, length: 0))
            storage.endEditing()
            pending = nil
            return first.content.location
        }
        return joinBlocks(first, second)
    }

    /// Deletes a selection, as ProseMirror's `deleteSelection` (`deleteRange`) does.
    /// Returns the caret.
    ///
    /// - Within one paragraph: the text goes.
    /// - The whole note: everything goes, and one empty paragraph is left.
    /// - One whole list of two or more items, from the start of its first item to the
    ///   end of its last (nested lists included): the list goes, with no empty item
    ///   left behind.
    /// - One item and everything nested in it, from the start of the item to the end of
    ///   its last nested item: the item goes, with no empty item left behind.
    /// - From the very start of a top-level block (a paragraph, a heading, or a list from
    ///   its first item) into a later top-level block that it does not reach the end of:
    ///   the first block goes whole, so what is left keeps the kind of the block the
    ///   selection ends in.
    /// - Otherwise: the paragraphs join and keep the first one's kind, and across two
    ///   lists the rest of the second list joins the first (`replace`).
    @discardableResult
    public func deleteSelection(_ selection: NSRange) -> Int {
        let range = EditorText.graphemeAligned(selection, in: string)
        let first = paragraph(at: range.location)
        let last = paragraph(at: NSMaxRange(range))
        guard range.length > 0, first != last else { return replace(range, with: "", marks: []) }
        storage.beginEditing()
        defer { storage.endEditing() }
        pending = nil
        if range.location == 0, NSMaxRange(range) == storage.length {
            lastBlock = .paragraph
            lastQuotes = []
            lastAlign = nil
            storage.deleteCharacters(in: range)
            return 0
        }
        let firstKind = blockKind(of: first)
        let startsAnItem = firstKind.isListItem && range.location == first.content.location
        let endsAParagraph = NSMaxRange(range) == NSMaxRange(last.content)
        // From the start of an item to the end of one of its own later blocks: the item
        // stays, emptied, as ProseMirror's `deleteRange` empties the paragraphs (171-4).
        let lastKind = blockKind(of: last)
        if startsAnItem, endsAParagraph, lastKind.itemLevels == firstKind.listPath?.levels,
           !lastKind.leafKind.isRule, ownQuotes(of: last).isEmpty, holderItem(of: last) == first {
            return replace(range, with: "", marks: [])
        }
        if startsAnItem, endsAParagraph, subtreeEnd(of: first) == last {
            return deleteParagraphs(from: first, through: last)
        }
        let firstRun = firstKind.isListItem ? startOfList(from: first) : first
        let lastRunEnd = endOfList(from: last)
        // A block after an item's first paragraph is inside the item, not a top block.
        let fromStartOfTopBlock = range.location == first.content.location && firstRun == first && !firstKind.isInItem
        if fromStartOfTopBlock, firstKind.isListItem, endsAParagraph, endOfList(from: first) == last {
            return deleteParagraphs(from: first, through: last)
        }
        // Into the same list: an item of it, or a block inside one of its items (171-4).
        let sameList = firstKind.isListItem && (lastKind.listPath?.levels ?? lastKind.itemLevels) == firstKind.listPath?.levels
        // A block inside an item reaches the end of its top block only at the end of the
        // whole top-level list (171-4).
        let reachesEndOfLastTopBlock = endsAParagraph && (lastKind.isInItem
            ? endOfTopList(from: last) == last
            : (!lastKind.isListItem || lastRunEnd == last))
        if fromStartOfTopBlock, !sameList, !reachesEndOfLastTopBlock {
            // Into a block after an item's first paragraph, with the item's first
            // paragraph going: what is left is the item's first paragraph now (171-4).
            if lastKind.isInItem, lastKind.leafKind == .paragraph, ownQuotes(of: last).isEmpty,
               let holder = holderItem(of: last), holder.content.location >= range.location {
                setKind(blockKind(of: holder), of: last)
            }
            storage.deleteCharacters(in: range)
            normalize(NSRange(location: range.location, length: 0))
            repairNesting()
            return range.location
        }
        return replace(range, with: "", marks: [])
    }

    /// Deletes whole paragraphs, `\n`s included, as a whole list or item goes.
    private func deleteParagraphs(from first: EditorParagraph, through last: EditorParagraph) -> Int {
        defer { repairNesting() }
        if let after = next(last) {
            storage.deleteCharacters(in: NSRange(location: first.content.location, length: after.content.location - first.content.location))
            normalize(NSRange(location: first.content.location, length: 0))
            return first.content.location
        }
        if let before = previous(first), let terminator = before.terminator {
            let kind = blockKind(of: before)
            lastQuotes = quotes(of: before)
            lastAlign = align(of: before)
            lastBlock = kind
            storage.deleteCharacters(in: NSRange(location: terminator, length: storage.length - terminator))
            normalize(NSRange(location: before.content.location, length: 0))
            return terminator
        }
        lastBlock = .paragraph
        lastQuotes = []
        lastAlign = nil
        storage.deleteCharacters(in: NSRange(location: 0, length: storage.length))
        return 0
    }

    // MARK: Return in an empty item

    /// Return in an empty item with nothing nested in it: it goes one level out, as
    /// Tiptap's `splitListItem` lifts it. A top-level item leaves the list as an empty
    /// paragraph, and a middle item splits the list in two. Marks chosen for typing are
    /// dropped, as the web drops them here.
    ///
    /// In an empty nested item that is not the last of its list, the web puts an empty
    /// paragraph inside the item around it, outside the subset; iOS lifts it as it lifts
    /// the last one.
    ///
    /// A lifted task item starts unticked: Tiptap makes a new item there.
    func liftEmptyItem(_ item: EditorParagraph) -> Int {
        if let path = blockKind(of: item).listPath, path.depth > 1, nextSibling(of: item) != nil {
            // Not the last of a nested list: `splitListItem` leaves an empty paragraph in
            // the item around it, between the two halves of the list (171-4).
            setKind(.inItem(levels: Array(path.levels.dropLast()), leaf: .paragraph), of: item)
            repairNesting()
            pending = nil
            return item.content.location
        }
        liftOneLevel([item])
        let lifted = paragraph(at: item.content.location)
        if blockKind(of: lifted).isChecked { setKind(blockKind(of: lifted).unchecked, of: lifted) }
        repairNesting()
        pending = nil
        return item.content.location
    }

    /// Return in an empty paragraph that ends an item, after its first paragraph
    /// (171-4): it leaves the item, one level out, as ProseMirror lifts an empty block at
    /// the end of a list item. In a top-level item it becomes a paragraph after the list
    /// (splitting the list when items follow); in a nested item, an item of the list
    /// around it.
    func liftEmptyBlockInItem(_ paragraph: EditorParagraph) -> Int {
        guard let levels = blockKind(of: paragraph).itemLevels else { return paragraph.content.location }
        if levels.count == 1 {
            setBlockOutsideItem(.paragraph, quotes: quotes(of: paragraph), align: align(of: paragraph), of: paragraph)
        } else {
            setKind(.listItem(EditorListPath(Array(levels.dropLast()))), of: paragraph)
        }
        repairNesting()
        pending = nil
        return paragraph.content.location
    }

    // MARK: Commands

    /// The bullet list, numbered list and checklist buttons, as Tiptap's
    /// `toggleBulletList`, `toggleOrderedList` and `toggleTaskList` do within the subset.
    /// Over items that share a list, the command acts on the list the selection starts in,
    /// as Tiptap's `toggleList` does (`findParentNode` from `$from`):
    /// - that list is already this kind: the items of the innermost list of this item
    ///   type (task, or bullet and numbered) that holds the whole selection go one level
    ///   out, as `liftListItem` does; with no such list nothing changes;
    /// - otherwise that list changes kind, whole. Between bullet and numbered, lists nested
    ///   in it keep their kinds; to or from a checklist every list nested in it changes too,
    ///   as Tiptap rebuilds the items as the other item type. New task items are unticked.
    /// Over items of several top-level lists: if every one is an item of this kind, each
    /// goes one level out; otherwise each top-level list they are in changes kind.
    /// Over anything else, every paragraph or heading becomes an item of this kind (a
    /// heading loses its level), and top-level items of the other kind join it. A list
    /// that starts right after a block this made into an item is nested in that item,
    /// whole, as the web wraps it. Nested items keep their place.
    /// A list of the same kind right before or after the result joins it. Returns
    /// whether anything changed.
    @discardableResult
    public func toggleList(_ list: EditorListKind, for selection: NSRange) -> Bool {
        var selected: [EditorParagraph] = []
        let covered = selectedParagraphs(selection)
        for paragraph in covered {
            // A block inside an item (171-4) stands for its item. In a quote inside an
            // item the web makes a list there, which the editor cannot hold.
            if blockKind(of: paragraph).isInItem {
                guard ownQuotes(of: paragraph).isEmpty, let item = holderItem(of: paragraph) else { return false }
                if !selected.contains(item) { selected.append(item) }
            } else {
                selected.append(paragraph)
            }
        }
        guard !selected.isEmpty else { return false }
        let paths = selected.compactMap { blockKind(of: $0).listPath }
        storage.beginEditing()
        defer { storage.endEditing() }
        pending = nil
        defer { repairNesting() }
        if paths.count == selected.count {
            if itemRange(selected) != nil {
                // Tiptap acts on the list the selection starts in (`findParentNode` from
                // `$from`), not on the list both ends share. So a selection from a nested
                // list into a later outer item leaves the outer list, and its ticks, alone.
                let own = treePath(of: selected[0])!
                if own.list.kind == list {
                    // `liftListItem` lifts the items of the innermost list of the command's
                    // item type that holds both ends; with none, nothing changes.
                    guard let items = itemRange(selected, tasks: list.isTask) else { return false }
                    liftOneLevel(items)
                    return true
                }
                changeKind(of: selected[0], to: list)
                // Tiptap joins only the list it changed with its neighbours. Any other
                // lists that touch stay apart, those nested in it too.
                joinNeighbours(ofListAt: selected[0])
                return true
            }
            if paths.allSatisfy({ $0.list.kind == list }) {
                liftOneLevel(selected)
                return true
            }
            var paragraph: EditorParagraph? = topLevelItem(of: selected[0])
            let end = NSMaxRange(selected[selected.count - 1].content)
            while let start = paragraph, start.content.location <= end {
                if blockKind(of: start).isListItem {
                    changeKind(of: start, to: list)
                    paragraph = next(endOfList(from: start))
                } else {
                    paragraph = next(start)
                }
            }
            mergeAdjacentLists(from: selected[0], through: selected[selected.count - 1], topLevelOnly: true)
            return true
        }
        let target = EditorListLevel(kind: list, number: newListNumber())
        if blockKind(of: selected[0]).isListItem {
            // From a list into other blocks, the web cannot wrap (an item starts with a
            // paragraph), so it clears every block out of its list first: each becomes a
            // top-level item of the new list, in order. A block inside an item becomes an
            // item of its own; the item it was in stays where it is unless it is
            // selected too (171-4).
            for paragraph in covered where blockKind(of: paragraph).leafKind == .paragraph || !blockKind(of: paragraph).isInItem {
                setKind(.listItem(EditorListPath([target])), of: paragraph)
            }
            mergeAdjacentLists(from: selected[0], through: selected[selected.count - 1], topLevelOnly: true)
            return true
        }
        var wrapped: EditorParagraph?
        var handledUpTo = -1
        for paragraph in selected where paragraph.content.location > handledUpTo {
            guard let path = blockKind(of: paragraph).listPath else {
                setKind(.listItem(EditorListPath([target])), of: paragraph)
                wrapped = paragraph
                continue
            }
            guard path.depth == 1 else { continue }
            if let wrapped, previous(paragraph) == wrapped, startOfList(from: paragraph) == paragraph {
                // The web wraps the block and the list after it in one item.
                let end = endOfList(from: paragraph)
                prefixPaths(from: paragraph, through: end, with: target)
                handledUpTo = end.content.location
                continue
            }
            if path.list != target { setItemLevel(paragraph, depth: 1, to: target) }
        }
        mergeAdjacentLists(from: selected[0], through: selected[selected.count - 1], topLevelOnly: true)
        return true
    }

    /// Shift-Tab: the items the selection covers go one level out, as Tiptap's
    /// `liftListItem` does: those of the innermost list the selection is all in, with
    /// what is nested in them. Over items of several top-level lists, every item it
    /// touches goes one level out. Paragraphs and headings are left alone. Returns
    /// whether anything changed.
    ///
    /// As on the web, the innermost checklist the selection is in goes first: Shift-Tab in
    /// a bullet item nested in a task item lifts the task item (178-2).
    @discardableResult
    public func liftListItems(for selection: NSRange) -> Bool {
        let selected = selectedParagraphs(selection)
        let items = itemRange(selected, tasks: true) ?? itemRange(selected, tasks: false)
            ?? selected.filter { blockKind(of: $0).isListItem }
        guard !items.isEmpty else { return false }
        storage.beginEditing()
        liftOneLevel(items)
        repairNesting()
        storage.endEditing()
        pending = nil
        return true
    }

    /// Tab in a paragraph right after a checklist: the paragraph goes into the list's last
    /// top-level item, after what is in it, as the web's task item Tab does (171-4).
    /// Returns whether it did.
    func moveIntoChecklistBefore(_ selection: NSRange) -> Bool {
        let selected = selectedParagraphs(selection)
        guard selected.count == 1, blockKind(of: selected[0]) == .paragraph, quotes(of: selected[0]).isEmpty,
              let before = previous(selected[0]), let beforePath = treePath(of: before),
              beforePath.levels[0].kind == .task, quotes(of: before).isEmpty else { return false }
        storage.beginEditing()
        setKind(.inItem(levels: [beforePath.levels[0]], leaf: .paragraph), of: selected[0])
        repairNesting()
        storage.endEditing()
        pending = nil
        return true
    }

    /// Whether Tab would nest anything at this selection: the toolbar's Indent button.
    public func canSinkListItems(for selection: NSRange) -> Bool {
        sinkableItems(selectedParagraphs(selection)) != nil
    }

    /// The items Tab nests: those of the innermost checklist the selection is in, else of
    /// the innermost bullet or numbered list, as Tiptap runs the task item's Tab before
    /// the list item's. A family whose first selected item is the first of its list
    /// cannot nest, and the other one is tried.
    private func sinkableItems(_ selected: [EditorParagraph]) -> [EditorParagraph]? {
        for tasks in [true, false] {
            if let items = itemRange(selected, tasks: tasks), let first = items.first, previousSibling(of: first) != nil {
                return items
            }
        }
        return nil
    }

    /// Tab: the items the selection covers go one level in, as Tiptap's `sinkListItem`
    /// does: those of the innermost list the selection is all in (a checklist first, see
    /// `sinkableItems`), with what is nested in them. They join the list nested last in
    /// the item before them when it is the same kind as their own list, or start a new
    /// one of that kind. Nothing changes when the first of them is the first item of its
    /// list, or the selection is not all in one list. Returns whether anything changed.
    @discardableResult
    public func sinkListItems(for selection: NSRange) -> Bool {
        let selected = selectedParagraphs(selection)
        guard let items = sinkableItems(selected), let first = items.first,
              let path = blockKind(of: first).listPath, let before = previous(first),
              let beforePath = treePath(of: before) else { return false }
        let depth = path.depth
        let into: EditorListLevel
        if beforePath.depth > depth, !beforePath.levels[depth].isContinuation, beforePath.levels[depth].kind == path.list.kind {
            into = beforePath.levels[depth]
        } else {
            into = EditorListLevel(kind: path.list.kind, number: newListNumber())
        }
        storage.beginEditing()
        var paragraph: EditorParagraph? = first
        let end = subtreeEnd(of: items[items.count - 1])
        while let current = paragraph, current.content.location <= end.content.location {
            if let currentPath = treePath(of: current) {
                var levels = currentPath.levels
                levels.insert(into, at: depth)
                setTreePath(currentPath.replacingLevels(levels), of: current)
            }
            paragraph = next(current)
        }
        repairNesting()
        storage.endEditing()
        pending = nil
        return true
    }

    // MARK: Helpers

    /// The paragraphs a selection touches, for a command. A selection that ends just
    /// after a `\n` stops before the next paragraph (167-3, decision 6).
    func selectedParagraphs(_ selection: NSRange) -> [EditorParagraph] {
        var range = EditorText.graphemeAligned(selection, in: string)
        if range.length > 0, string.character(at: NSMaxRange(range) - 1) == EditorText.paragraphSeparator {
            range.length -= 1
        }
        return EditorText.paragraphs(touching: range, in: string)
    }

    func next(_ paragraph: EditorParagraph) -> EditorParagraph? {
        paragraph.terminator.map { self.paragraph(at: $0 + 1) }
    }

    func previous(_ paragraph: EditorParagraph) -> EditorParagraph? {
        paragraph.content.location > 0 ? self.paragraph(at: paragraph.content.location - 1) : nil
    }

    // MARK: The list tree

    /// A paragraph's place in the list tree: an item's path, or, for a block inside an
    /// item after its first paragraph (171-4), the item's levels and then
    /// `EditorListLevel.continuation`, so it reads as part of what is nested in the item.
    func treePath(of paragraph: EditorParagraph) -> EditorListPath? {
        switch blockKind(of: paragraph) {
        case .listItem(let path): path
        case .inItem(let levels, _): EditorListPath(levels + [.continuation])
        default: nil
        }
    }

    /// Puts a paragraph at this place in the list tree, as `treePath` reads it: an item, or
    /// a block inside the item the levels before `continuation` name.
    func setTreePath(_ path: EditorListPath, of paragraph: EditorParagraph) {
        if path.list.isContinuation {
            guard path.depth > 1 else { return }
            let kind = blockKind(of: paragraph)
            setKind(.inItem(levels: Array(path.levels.dropLast()), leaf: kind.leafKind), of: paragraph)
        } else {
            setKind(.listItem(path), of: paragraph)
        }
    }

    /// The item a block inside an item belongs to (171-4); an item is its own.
    func holderItem(of paragraph: EditorParagraph) -> EditorParagraph? {
        switch blockKind(of: paragraph) {
        case .listItem: return paragraph
        case .inItem(let levels, _):
            var current = paragraph
            while let before = previous(current) {
                if blockKind(of: before).listPath?.levels == levels { return before }
                guard let beforePath = treePath(of: before), beforePath.levels.starts(with: levels) else { return nil }
                current = before
            }
            return nil
        default: return nil
        }
    }

    /// The kind of a new `leaf` block beside `paragraph`: inside the same item when
    /// `paragraph` is an item or a block inside one (171-4), else `leaf` itself.
    func kindBeside(_ paragraph: EditorParagraph, _ leaf: EditorBlockKind) -> EditorBlockKind {
        switch blockKind(of: paragraph) {
        case .listItem(let path): .inItem(levels: path.levels, leaf: leaf)
        case .inItem(let levels, _): .inItem(levels: levels, leaf: leaf)
        default: leaf
        }
    }

    /// The block inside `item` right after its first paragraph (171-4), if there is one.
    func blockAfterFirstParagraph(of item: EditorParagraph) -> EditorParagraph? {
        guard let path = blockKind(of: item).listPath, let after = next(item),
              blockKind(of: after).itemLevels == path.levels else { return nil }
        return after
    }

    /// When an item's first paragraph leaves it, the paragraph after it in the item
    /// starts the item instead, ticked as it was, as ProseMirror leaves the rest of the
    /// item in place (171-4). Only a paragraph outside any quote in the item can start
    /// it. Run before the first paragraph changes. Returns whether one did.
    @discardableResult
    /// Before a range across paragraphs is replaced (deleted, typed or pasted over): when
    /// it ends in an item's first paragraph from outside the item, shallower, what is left
    /// of that paragraph joins the start and the rest of the item stays an item (171-4),
    /// as ProseMirror's replace keeps the item open.
    ///
    /// The same holds from a later block of the item: what comes after it in the item
    /// stays. A paragraph there becomes the item's first; a nested list there gets an
    /// empty first paragraph, as ProseMirror fills an item that must start with one.
    func keepItemOpen(across range: NSRange) {
        guard range.length > 0 else { return }
        let first = paragraph(at: range.location)
        let last = paragraph(at: NSMaxRange(range))
        guard first != last, let holder = holderItem(of: last), let path = blockKind(of: holder).listPath else { return }
        if blockKind(of: last).isInItem, !ownQuotes(of: last).isEmpty { return }
        let firstLevels = treePath(of: first).map { $0.list.isContinuation ? Array($0.levels.dropLast()) : $0.levels } ?? []
        guard firstLevels.count < path.depth, let after = next(last) else { return }
        let afterKind = blockKind(of: after)
        if afterKind.itemLevels == path.levels {
            guard afterKind.leafKind == .paragraph, ownQuotes(of: after).isEmpty else { return }
            setKind(.listItem(path), of: after)
        } else if let afterPath = afterKind.listPath, afterPath.depth > path.depth, afterPath.levels.starts(with: path.levels) {
            let value = EditorText.blockValue(.listItem(path), quotes: quotes(of: holder), align: nil)
            storage.insert(NSAttributedString(string: "\n", attributes: [.yidhanBlock: value]), at: after.content.location)
        }
    }

    /// The last paragraph of the top-level list a paragraph is in, everything nested in
    /// it included; the paragraph itself outside a list.
    func endOfTopList(from paragraph: EditorParagraph) -> EditorParagraph {
        guard let top = treePath(of: paragraph)?.levels.first else { return paragraph }
        var last = paragraph
        while let after = next(last), treePath(of: after)?.levels.first == top { last = after }
        return last
    }

    @discardableResult
    func promoteBlockAfterFirstParagraph(of item: EditorParagraph) -> Bool {
        guard let path = blockKind(of: item).listPath, let after = blockAfterFirstParagraph(of: item),
              blockKind(of: after).leafKind == .paragraph, ownQuotes(of: after).isEmpty else { return false }
        setKind(.listItem(path), of: after)
        return true
    }

    /// Whether a block inside an item is the item's last: nothing after it is in the
    /// item, neither another block nor a nested list.
    func isLastInItem(_ paragraph: EditorParagraph) -> Bool {
        guard let levels = blockKind(of: paragraph).itemLevels else { return false }
        guard let after = next(paragraph), let afterPath = treePath(of: after) else { return true }
        return !(afterPath.depth > levels.count && afterPath.levels.starts(with: levels))
    }

    /// How many of a block's quotes are around the list it is in (171-4): for a block
    /// inside an item, the item's quotes; for anything else, none. Quote
    /// bars up to this count are drawn at the quote's edge, the rest past the item's
    /// indent.
    public func outerQuoteCount(of paragraph: EditorParagraph) -> Int {
        quotes(of: paragraph).count - ownQuotes(of: paragraph).count
    }

    /// The quotes a paragraph is in at its own level: for a block inside an item (171-4),
    /// the quotes inside the item, past those the item is in; for anything else, all.
    func ownQuotes(of paragraph: EditorParagraph) -> [Int] {
        let quotes = self.quotes(of: paragraph)
        guard blockKind(of: paragraph).isInItem else { return quotes }
        let outer = holderItem(of: paragraph).map { self.quotes(of: $0).count } ?? 0
        return Array(quotes.dropFirst(min(outer, quotes.count)))
    }

    /// Whether a path is in the list `prefix` ends with: an item of it, or nested in one.
    static func path(_ path: EditorListPath?, isIn prefix: ArraySlice<EditorListLevel>) -> Bool {
        guard let path, path.depth >= prefix.count else { return false }
        return path.levels[0..<prefix.count] == prefix
    }

    /// The last paragraph of an item with everything nested in it; the item itself when
    /// nothing is.
    func subtreeEnd(of item: EditorParagraph) -> EditorParagraph {
        guard let own = treePath(of: item) else { return item }
        var last = item
        while let after = next(last), let afterPath = treePath(of: after), own.isPrefix(of: afterPath) { last = after }
        return last
    }

    func hasNestedItems(_ item: EditorParagraph) -> Bool {
        subtreeEnd(of: item) != item
    }

    /// The first item of the list this item is in.
    func startOfList(from item: EditorParagraph) -> EditorParagraph {
        guard let own = treePath(of: item) else { return item }
        var first = item
        while let before = previous(first), Self.path(treePath(of: before), isIn: own.levels[...]) { first = before }
        return first
    }

    /// The last paragraph of the list this item is in, what is nested in it included.
    func endOfList(from item: EditorParagraph) -> EditorParagraph {
        guard let own = treePath(of: item) else { return item }
        var last = item
        while let after = next(last), Self.path(treePath(of: after), isIn: own.levels[...]) { last = after }
        return last
    }

    /// The item before this one in its own list, past whatever is nested in it.
    func previousSibling(of item: EditorParagraph) -> EditorParagraph? {
        guard let own = treePath(of: item) else { return nil }
        var before = previous(item)
        while let candidate = before, let candidatePath = treePath(of: candidate), own.isPrefix(of: candidatePath) {
            before = previous(candidate)
        }
        guard let candidate = before, treePath(of: candidate)?.levels == own.levels else { return nil }
        return candidate
    }

    /// The item after this one in its own list, past whatever is nested in it.
    func nextSibling(of item: EditorParagraph) -> EditorParagraph? {
        guard let own = treePath(of: item), let after = next(subtreeEnd(of: item)),
              treePath(of: after)?.levels == own.levels else { return nil }
        return after
    }

    /// The top-level item this item is in, or the item itself.
    private func topLevelItem(of item: EditorParagraph) -> EditorParagraph {
        var current = item
        while let own = treePath(of: current), own.depth > 1, let before = previous(current) { current = before }
        return current
    }

    /// The items a command acts on, as ProseMirror's `blockRange` finds them: the items
    /// of the innermost list every selected paragraph is in, from the one holding the
    /// first paragraph to the one holding the last. Nil when a paragraph or heading is
    /// selected, or the selection spans two top-level lists.
    ///
    /// `tasks` limits the list to one family, as a key's `blockRange` looks only for a
    /// list of its own item type: true for the innermost checklist, false for the
    /// innermost bullet or numbered list, nil for the innermost list of any kind.
    func itemRange(_ selected: [EditorParagraph], tasks: Bool? = nil) -> [EditorParagraph]? {
        let paths = selected.compactMap(treePath(of:))
        guard paths.count == selected.count, let firstPath = paths.first else { return nil }
        var depth = paths.reduce(firstPath.depth) { min($0, firstPath.sharedDepth(with: $1)) }
        // A block inside an item (171-4) stands for its item.
        while depth >= 1, firstPath.levels[depth - 1].isContinuation { depth -= 1 }
        if let tasks {
            while depth >= 1, firstPath.levels[depth - 1].kind.isTask != tasks { depth -= 1 }
        }
        guard depth >= 1 else { return nil }
        let list = Array(firstPath.levels[0..<depth])
        func holder(of paragraph: EditorParagraph) -> EditorParagraph {
            var current = paragraph
            while treePath(of: current)?.levels != list, let before = previous(current) { current = before }
            return current
        }
        let firstItem = holder(of: selected[0])
        let lastItem = holder(of: selected[selected.count - 1])
        var items = [firstItem]
        var current = firstItem
        while current != lastItem {
            guard let after = next(subtreeEnd(of: current)), treePath(of: after)?.levels == list else { break }
            items.append(after)
            current = after
        }
        return items
    }

    /// Gives a run of paragraphs one kind, in one attribute write.
    func setKind(_ kind: EditorBlockKind, from first: EditorParagraph, through last: EditorParagraph) {
        var paragraph: EditorParagraph? = first
        while let current = paragraph, current.content.location <= last.content.location {
            setKind(kind, of: current)
            paragraph = next(current)
        }
    }

    /// Items go one level out: a top-level item becomes a paragraph, a nested one an
    /// item of the list around its own. What is nested in them moves out with them, and
    /// the items after them in their lists stay where they are; `repairNesting`, which
    /// the caller runs after, places both.
    ///
    /// After the last nested item lifted, the items that followed it in its list become
    /// its own nested items, as ProseMirror's `liftListItem` makes them. When its last
    /// nested list is the same kind, they join that list, as the web joins them.
    func liftOneLevel(_ items: [EditorParagraph]) {
        for (index, item) in items.enumerated() {
            guard let itemPath = treePath(of: item) else { continue }
            if itemPath.depth == 1 {
                setKind(.paragraph, of: item)
                continue
            }
            let depth = itemPath.depth
            if itemPath.list.kind.isTask != itemPath.levels[depth - 2].kind.isTask {
                // Out of a checklist into a bullet or numbered item, or the other way:
                // Tiptap lifts it out of its own list only, so its paragraph stays in the
                // item around it, after what comes before it there (171-4).
                setKind(.inItem(levels: Array(itemPath.levels.dropLast()), leaf: .paragraph), of: item)
                continue
            }
            let end = subtreeEnd(of: item)
            // A paragraph of the item around it, right after: it stays where it is, so it
            // starts an item of its own, as ProseMirror splits that item (171-4).
            if index == items.count - 1, let after = next(end), case .inItem(let levels, .paragraph) = blockKind(of: after),
               levels == Array(itemPath.levels.dropLast()), ownQuotes(of: after).isEmpty {
                setKind(.listItem(EditorListPath(levels)), of: after)
            }
            if index == items.count - 1, end != item, let endPath = treePath(of: end),
               !endPath.levels[depth].isContinuation,
               endPath.levels[depth].kind == itemPath.list.kind, let after = next(end),
               Self.path(treePath(of: after), isIn: itemPath.levels[0..<depth]) {
                let nestedList = endPath.levels[depth]
                rewriteLevels(from: after, through: endOfList(from: after)) { levels in
                    if levels.count >= depth, levels[depth - 1] == itemPath.list { levels[depth - 1] = nestedList }
                }
            }
            setKind(.listItem(itemPath.replacingLevels(Array(itemPath.levels.dropLast()))), of: item)
        }
    }

    /// Items leave every list as `kind`, a paragraph or heading, as Tiptap's
    /// `clearNodes` lifts them. The caller runs `repairNesting` after.
    func lift(_ items: [EditorParagraph], to kind: EditorBlockKind) {
        for item in items where blockKind(of: item).isListItem {
            setKind(kind, of: item)
        }
    }

    /// Changes the kind of the list an item is in, for every item of it. Between bullet
    /// and numbered, lists nested in it keep their own kinds (`setNodeMarkup`). To or from
    /// a checklist, every list nested in it takes the new kind too, as Tiptap's
    /// `convertListItems` rebuilds them; the items come out unticked.
    private func changeKind(of item: EditorParagraph, to kind: EditorListKind) {
        guard let own = treePath(of: item) else { return }
        let depth = own.depth
        let convertsNested = own.list.kind.isTask != kind.isTask
        var level = own.list
        level.kind = kind
        var paragraph: EditorParagraph? = startOfList(from: item)
        let end = endOfList(from: item)
        while let current = paragraph, current.content.location <= end.content.location {
            if let currentPath = treePath(of: current), currentPath.depth >= depth, currentPath.levels[depth - 1] == own.list {
                var levels = currentPath.levels
                levels[depth - 1] = level
                if convertsNested {
                    for index in depth..<levels.count where !levels[index].isContinuation { levels[index].kind = kind }
                }
                var changed = currentPath.replacingLevels(levels)
                if convertsNested { changed.checked = false }
                if changed != currentPath { setTreePath(changed, of: current) }
            }
            paragraph = next(current)
        }
    }

    /// Moves an item, with what is nested in it, into another list at the same depth.
    private func setItemLevel(_ item: EditorParagraph, depth: Int, to level: EditorListLevel) {
        rewriteLevels(from: item, through: subtreeEnd(of: item)) { levels in
            if levels.count >= depth { levels[depth - 1] = level }
        }
    }

    /// Nests every item from `first` to `last` one level deeper, inside `level`.
    private func prefixPaths(from first: EditorParagraph, through last: EditorParagraph, with level: EditorListLevel) {
        rewriteLevels(from: first, through: last) { levels in levels.insert(level, at: 0) }
    }

    private func rewriteLevels(from first: EditorParagraph, through last: EditorParagraph, _ change: (inout [EditorListLevel]) -> Void) {
        var paragraph: EditorParagraph? = first
        while let current = paragraph, current.content.location <= last.content.location {
            if let currentPath = treePath(of: current) {
                var levels = currentPath.levels
                change(&levels)
                if levels != currentPath.levels { setTreePath(currentPath.replacingLevels(levels), of: current) }
            }
            paragraph = next(current)
        }
    }

    /// Joins lists of the same kind that touch at the same depth in the same item (or at
    /// the top level), from the block before `first`'s top-level list (or that list's
    /// first item, at the start of the note) to the end of `last`'s list, as Tiptap joins
    /// a list with its neighbours after a list command.
    ///
    /// `topLevelOnly`: the list button, which makes top-level lists here. Lists that touch
    /// inside their items are not its own, and stay apart.
    func mergeAdjacentLists(from first: EditorParagraph, through last: EditorParagraph, topLevelOnly: Bool = false) {
        let start = startOfList(from: topLevelItem(of: first))
        var current = previous(start) ?? start
        let end = NSMaxRange(endOfList(from: topLevelItem(of: last)).full)
        while current.content.location < end, let after = next(current) {
            if let currentPath = treePath(of: current), let afterPath = treePath(of: after), afterPath.depth <= currentPath.depth, !topLevelOnly || afterPath.depth == 1,
               !afterPath.list.isContinuation, !currentPath.levels[afterPath.depth - 1].isContinuation {
                let depth = afterPath.depth
                let shareParent = currentPath.levels[0..<(depth - 1)] == afterPath.levels[0..<(depth - 1)]
                let before = currentPath.levels[depth - 1]
                if shareParent, before != afterPath.list, before.kind == afterPath.list.kind,
                   previousSibling(of: after) == nil {
                    rewriteLevels(from: after, through: endOfList(from: after)) { levels in
                        if levels.count >= depth, levels[depth - 1] == afterPath.list { levels[depth - 1] = before }
                    }
                }
            }
            current = after
        }
    }

    /// Joins the list an item is in with a list of the same kind right before or after it,
    /// at the same depth in the same item, as Tiptap's `joinListBackwards` and
    /// `joinListForwards` join the list a command made. Lists nested in it are left alone.
    func joinNeighbours(ofListAt item: EditorParagraph) {
        guard let own = treePath(of: item) else { return }
        let depth = own.depth
        let parent = own.levels[0..<(depth - 1)]
        func sibling(_ paragraph: EditorParagraph?) -> EditorListLevel? {
            guard let paragraph, let other = treePath(of: paragraph), other.depth >= depth,
                  other.levels[0..<(depth - 1)] == parent, !other.levels[depth - 1].isContinuation, other.levels[depth - 1] != own.list,
                  other.levels[depth - 1].kind == own.list.kind else { return nil }
            return other.levels[depth - 1]
        }
        let start = startOfList(from: item)
        let end = endOfList(from: item)
        if let after = next(end), let level = sibling(after) {
            rewriteLevels(from: after, through: endOfList(from: after)) { levels in
                if levels.count >= depth, levels[depth - 1] == level { levels[depth - 1] = own.list }
            }
        }
        if let before = previous(start), let level = sibling(before) {
            rewriteLevels(from: start, through: endOfList(from: start)) { levels in
                if levels.count >= depth, levels[depth - 1] == own.list { levels[depth - 1] = level }
            }
        }
    }

    func mergeAdjacentLists(around paragraph: EditorParagraph) {
        mergeAdjacentLists(from: paragraph, through: paragraph)
        repairNesting()
    }

    /// Makes the paragraphs a tree again after a structural edit. Walking in order, each
    /// item keeps the levels of its path that are open (shared with the item before it)
    /// and its own list. A level in between that is no longer open has lost the item it
    /// hung from, so it goes, and what was nested there moves out a level, as
    /// ProseMirror lifts content out of a list item it removes. A list that comes back
    /// after it was closed is a new list: it gets a fresh number, or, nested under an
    /// item whose last list is the same kind, it joins that list, as ProseMirror's
    /// `liftListItem` joins the items after a lifted one to its nested list. An item
    /// that is no longer in a checklist loses its tick, so a tick never comes back when a
    /// list is made a checklist again. Running it on a tree changes nothing.
    public func repairNesting() {
        repairBlocks()
        var open: [EditorListLevel] = []
        var seen: Set<EditorListLevel> = []
        var renamed: [EditorListLevel: EditorListLevel] = [:]
        var paragraph: EditorParagraph? = self.paragraph(at: 0)
        var openQuotes: [Int] = []
        // The quotes the item each open list level hangs from is in.
        while let current = paragraph {
            defer { paragraph = next(current) }
            // A list never runs across the edge of a quote (171-3). A block inside an item
            // is in the item's quotes, then in quotes of its own (171-4).
            let allQuotes = quotes(of: current)
            if case .inItem(let wanted, let leaf) = blockKind(of: current) {
                var shared = 0
                if allQuotes.starts(with: openQuotes) {
                    while shared < open.count, shared < wanted.count, open[shared] == (renamed[wanted[shared]] ?? wanted[shared]) { shared += 1 }
                }
                guard shared > 0 else {
                    // Its item is gone: it is a block of its own now.
                    setBlockOutsideItem(leaf, quotes: allQuotes, align: align(of: current), of: current)
                    open = []
                    openQuotes = allQuotes
                    continue
                }
                let levels = Array(open[0..<shared])
                if levels != wanted { setKind(.inItem(levels: levels, leaf: leaf), of: current) }
                open = levels
                continue
            }
            let currentQuotes = allQuotes
            if currentQuotes != openQuotes { open = [] }
            openQuotes = currentQuotes
            guard let itemPath = treePath(of: current) else {
                open = []
                continue
            }
            let path = itemPath
            var levels: [EditorListLevel] = []
            for (index, original) in path.levels.enumerated() {
                let level = renamed[original] ?? original
                if levels.count < open.count, open[levels.count] == level {
                    levels.append(level)
                    continue
                }
                guard index == path.depth - 1 else { continue }
                if !seen.contains(level) {
                    levels.append(level)
                } else if !levels.isEmpty, levels.count < open.count, open[levels.count].kind == level.kind {
                    renamed[original] = open[levels.count]
                    levels.append(open[levels.count])
                } else {
                    let fresh = EditorListLevel(kind: level.kind, number: newListNumber())
                    renamed[original] = fresh
                    levels.append(fresh)
                }
            }
            var repaired = path.replacingLevels(levels)
            if repaired.checked, !repaired.isTaskItem { repaired.checked = false }
            if repaired != path { setKind(.listItem(repaired), of: current) }
            open = levels
            seen.formUnion(levels)
        }
    }
}
