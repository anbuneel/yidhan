import Foundation

// List editing (milestone 167, session 4). TextKit has none, so it is written here.
//
// The reference for every rule is what the web editor stores after the same key or
// command. `scripts/note-html-corpus.mjs` records those results (the `edit` cases in
// `web-note-html.json`), and `EditorListCorpusTests` replays each one here. Where iOS
// differs on purpose, the case says why. The differences all come from one limit: v1
// has no nested lists and one paragraph per item, so a web result outside that subset
// is replaced by the nearest one inside it.
//
// The storage holds lists as runs of paragraphs with the same `.bulletItem(list:)` or
// `.orderedItem(list:)` kind. The number only keeps lists apart. Each list's number
// covers one unbroken run: when an edit splits a list, the part after the split gets a
// fresh number, so deleting what separated the two parts later leaves two lists, as
// the web does.

/// The two kinds of list v1 edits.
public enum EditorListKind: Hashable, Sendable {
    case bullet
    case ordered

    public func item(list: Int) -> EditorBlockKind {
        switch self {
        case .bullet: .bulletItem(list: list)
        case .ordered: .orderedItem(list: list)
        }
    }
}

extension EditorBlockKind {
    /// The kind of list this item is in; nil for a paragraph or heading.
    public var listKind: EditorListKind? {
        switch self {
        case .bulletItem: .bullet
        case .orderedItem: .ordered
        case .paragraph, .heading: nil
        }
    }

    var listNumber: Int? {
        switch self {
        case .bulletItem(let list), .orderedItem(let list): list
        case .paragraph, .heading: nil
        }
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
    /// - Tab: nothing, anywhere. The web nests a list item (Tiptap's `sinkListItem`),
    ///   but v1 cannot hold a nested list, and a tab character would be saved as a
    ///   space. So Tab neither nests nor types.
    /// - Shift-Tab: items leave their lists, as on the web (`liftListItems`).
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
                let crosses = string.substring(with: selection).contains("\n")
                return crosses ? caret(deleteSelection(selection)) : .system
            }
            return key == .deleteBackward ? deleteBackward(at: selection.location) : deleteForward(at: selection.location)
        case .tab:
            return .unchanged
        case .shiftTab:
            return liftListItems(for: selection) ? .edited(selection) : .unchanged
        }
    }

    // MARK: Delete

    /// Backspace with a caret. `.system` when this is an ordinary delete inside a
    /// paragraph that UIKit makes itself (one grapheme back), or there is nothing before
    /// the caret.
    ///
    /// - At the start of a list item: the item leaves its list as a paragraph, and the
    ///   list splits around it (Tiptap's `liftListItem`). First, middle, last and only
    ///   item alike, and at the start of the document too.
    /// - At the start of any other block: it joins the block before (`join`).
    func deleteBackward(at caret: Int) -> EditorKeyOutcome {
        let current = paragraph(at: caret)
        guard caret == current.content.location else { return .system }
        if blockKind(of: current).isListItem {
            storage.beginEditing()
            lift([current], to: .paragraph)
            storage.endEditing()
            pending = nil
            return .edited(NSRange(location: caret, length: 0))
        }
        guard let before = previous(current) else { return .system }
        return .edited(NSRange(location: join(before, current), length: 0))
    }

    /// Forward delete with a caret. `.system` when this is an ordinary delete inside a
    /// paragraph that UIKit makes itself, or there is nothing after the caret.
    ///
    /// At the end of a block, what the web's list keymap does there:
    /// - an item before another item: the two join (across two lists, the rest of the
    ///   second list joins the first);
    /// - the last item of a list before a heading: the heading's text joins the item;
    /// - the last item before a paragraph: the paragraph becomes the list's next item,
    ///   and a list of the same kind right after it joins too. An empty last item only
    ///   moves the caret to that paragraph, as the web does;
    /// - a paragraph or heading with text before an item: the item leaves its list;
    /// - anything else: the two blocks join.
    func deleteForward(at caret: Int) -> EditorKeyOutcome {
        let current = paragraph(at: caret)
        guard caret == NSMaxRange(current.content), let after = next(current) else { return .system }
        let kind = blockKind(of: current)
        let afterKind = blockKind(of: after)
        let stay = EditorKeyOutcome.edited(NSRange(location: caret, length: 0))
        if kind.isListItem {
            if afterKind.isListItem { return .edited(NSRange(location: join(current, after), length: 0)) }
            if case .heading = afterKind { return .edited(NSRange(location: join(current, after), length: 0)) }
            if current.content.length == 0 { return .moved(NSRange(location: after.content.location, length: 0)) }
            storage.beginEditing()
            setKind(kind, of: after)
            mergeAdjacentLists(around: after)
            storage.endEditing()
            pending = nil
            return stay
        }
        if afterKind.isListItem, current.content.length > 0 {
            storage.beginEditing()
            lift([after], to: .paragraph)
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
        guard let terminator = first.terminator else { return first.content.location }
        if first.content.length == 0, !blockKind(of: first).isListItem {
            storage.beginEditing()
            storage.deleteCharacters(in: first.full)
            normalize(NSRange(location: first.content.location, length: 0))
            storage.endEditing()
            pending = nil
            return first.content.location
        }
        return replace(NSRange(location: terminator, length: 1), with: "", marks: [])
    }

    /// Deletes a selection, as ProseMirror's `deleteSelection` (`deleteRange`) does.
    /// Returns the caret.
    ///
    /// - Within one paragraph: the text goes.
    /// - The whole note: everything goes, and one empty paragraph is left.
    /// - One whole list of two or more items, from the start of its first item to the
    ///   end of its last: the list goes, with no empty item left behind.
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
            storage.deleteCharacters(in: range)
            return 0
        }
        let firstKind = blockKind(of: first)
        let firstRun = firstKind.isListItem ? startOfRun(from: first) : first
        let lastRunEnd = endOfRun(from: last)
        let fromStartOfTopBlock = range.location == first.content.location && firstRun == first
        if fromStartOfTopBlock, firstKind.isListItem, NSMaxRange(range) == NSMaxRange(last.content), endOfRun(from: first) == last {
            return deleteWholeList(from: first, through: last)
        }
        let sameList = firstKind.isListItem && blockKind(of: last) == firstKind
        let reachesEndOfLastTopBlock = NSMaxRange(range) == NSMaxRange(last.content) && (!blockKind(of: last).isListItem || lastRunEnd == last)
        if fromStartOfTopBlock, !sameList, !reachesEndOfLastTopBlock {
            storage.deleteCharacters(in: range)
            normalize(NSRange(location: range.location, length: 0))
            return range.location
        }
        return replace(range, with: "", marks: [])
    }

    private func deleteWholeList(from first: EditorParagraph, through last: EditorParagraph) -> Int {
        if let after = next(last) {
            storage.deleteCharacters(in: NSRange(location: first.content.location, length: after.content.location - first.content.location))
            normalize(NSRange(location: first.content.location, length: 0))
            return first.content.location
        }
        if let before = previous(first), let terminator = before.terminator {
            let kind = blockKind(of: before)
            lastBlock = kind
            storage.deleteCharacters(in: NSRange(location: terminator, length: storage.length - terminator))
            normalize(NSRange(location: before.content.location, length: 0))
            return terminator
        }
        lastBlock = .paragraph
        storage.deleteCharacters(in: NSRange(location: 0, length: storage.length))
        return 0
    }

    // MARK: Return in an empty item

    /// Return in an empty item: it leaves the list as an empty paragraph, as Tiptap's
    /// `splitListItem` lifts it. A middle item splits the list in two. Marks chosen for
    /// typing are dropped, as the web drops them here.
    func liftEmptyItem(_ item: EditorParagraph) -> Int {
        lift([item], to: .paragraph)
        pending = nil
        return item.content.location
    }

    // MARK: Commands

    /// The bullet list or numbered list button, over the blocks the selection touches,
    /// as Tiptap's `toggleBulletList` and `toggleOrderedList` do within the v1 subset:
    /// - every block already an item of this kind: they leave their lists as paragraphs;
    /// - every block an item, some of the other kind: each list they are in changes kind,
    ///   whole;
    /// - otherwise: every block becomes an item of this kind. A heading loses its level.
    /// A list of the same kind right before or after the result joins it. Returns
    /// whether anything changed.
    @discardableResult
    public func toggleList(_ list: EditorListKind, for selection: NSRange) -> Bool {
        let selected = selectedParagraphs(selection)
        let kinds = selected.map(blockKind(of:))
        storage.beginEditing()
        defer { storage.endEditing() }
        pending = nil
        if kinds.allSatisfy({ $0.listKind == list }) {
            lift(selected, to: .paragraph)
            return true
        }
        if kinds.allSatisfy(\.isListItem) {
            var paragraph: EditorParagraph? = startOfRun(from: selected[0])
            let end = NSMaxRange(selected[selected.count - 1].content)
            while let start = paragraph, start.content.location <= end {
                let kind = blockKind(of: start)
                let runEnd = endOfRun(from: start)
                if let number = kind.listNumber { setKind(list.item(list: number), from: start, through: runEnd) }
                paragraph = next(runEnd)
            }
            mergeAdjacentLists(from: selected[0], through: selected[selected.count - 1])
            return true
        }
        let target = list.item(list: newListNumber())
        for paragraph in selected {
            let old = blockKind(of: paragraph)
            setKind(target, of: paragraph)
            if old.isListItem, old != target { detachRest(after: paragraph, of: old) }
        }
        mergeAdjacentLists(from: selected[0], through: selected[selected.count - 1])
        return true
    }

    /// Shift-Tab: every item the selection touches leaves its list as a paragraph, as
    /// Tiptap's `liftListItem` does. Paragraphs and headings are left alone. Returns
    /// whether anything changed.
    @discardableResult
    public func liftListItems(for selection: NSRange) -> Bool {
        let items = selectedParagraphs(selection).filter { blockKind(of: $0).isListItem }
        guard !items.isEmpty else { return false }
        storage.beginEditing()
        lift(items, to: .paragraph)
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

    /// The last paragraph of the unbroken run of this paragraph's kind that starts here.
    func endOfRun(from paragraph: EditorParagraph) -> EditorParagraph {
        let kind = blockKind(of: paragraph)
        var last = paragraph
        while let after = next(last), blockKind(of: after) == kind { last = after }
        return last
    }

    func startOfRun(from paragraph: EditorParagraph) -> EditorParagraph {
        let kind = blockKind(of: paragraph)
        var first = paragraph
        while let before = previous(first), blockKind(of: before) == kind { first = before }
        return first
    }

    /// Gives a run of paragraphs one kind, in one attribute write.
    func setKind(_ kind: EditorBlockKind, from first: EditorParagraph, through last: EditorParagraph) {
        if last.terminator == nil { lastBlock = kind }
        let range = NSRange(location: first.content.location, length: NSMaxRange(last.full) - first.content.location)
        if range.length > 0 { storage.addAttribute(.yidhanBlock, value: kind.attributeValue, range: range) }
    }

    /// Items leave their lists as `kind`. Each list they leave splits: the items after
    /// a lifted one become a list of their own.
    func lift(_ items: [EditorParagraph], to kind: EditorBlockKind) {
        for item in items {
            let old = blockKind(of: item)
            guard old.isListItem else { continue }
            setKind(kind, of: item)
            detachRest(after: item, of: old)
        }
    }

    /// The items of list `old` that follow `paragraph` become a list with a fresh number.
    func detachRest(after paragraph: EditorParagraph, of old: EditorBlockKind) {
        guard let listKind = old.listKind, let after = next(paragraph), blockKind(of: after) == old else { return }
        setKind(listKind.item(list: newListNumber()), from: after, through: endOfRun(from: after))
    }

    /// Joins lists of the same kind that touch, from the block before `first` to the
    /// block after `last`'s run, as Tiptap joins a list with its neighbours after a list
    /// command.
    func mergeAdjacentLists(from first: EditorParagraph, through last: EditorParagraph) {
        let start = startOfRun(from: first)
        var current = previous(start) ?? start
        let end = NSMaxRange(endOfRun(from: last).full)
        while current.content.location < end, let after = next(current) {
            let kind = blockKind(of: current)
            let afterKind = blockKind(of: after)
            if let listKind = kind.listKind, afterKind.listKind == listKind, afterKind != kind {
                let runEnd = endOfRun(from: after)
                setKind(kind, from: after, through: runEnd)
                current = runEnd
            } else {
                current = after
            }
        }
    }

    func mergeAdjacentLists(around paragraph: EditorParagraph) {
        mergeAdjacentLists(from: paragraph, through: paragraph)
    }
}
