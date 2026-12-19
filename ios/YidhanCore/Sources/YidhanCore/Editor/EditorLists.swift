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
    /// The kind of list this item is in (its own, innermost list); nil for a paragraph
    /// or heading.
    public var listKind: EditorListKind? { listPath?.list.kind }

    var listNumber: Int? { listPath?.list.number }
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
    ///   nothing: a tab character would be saved as a space, so Tab never types.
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
                let crosses = string.substring(with: selection).contains("\n")
                return crosses ? caret(deleteSelection(selection)) : .system
            }
            return key == .deleteBackward ? deleteBackward(at: selection.location) : deleteForward(at: selection.location)
        case .tab:
            return sinkListItems(for: selection) ? .edited(selection) : .unchanged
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
    func deleteBackward(at caret: Int) -> EditorKeyOutcome {
        let current = paragraph(at: caret)
        guard caret == current.content.location else { return .system }
        if blockKind(of: current).isListItem {
            storage.beginEditing()
            liftOneLevel([current])
            repairNesting()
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
    ///   second list joins the first). Before its own first nested item the web puts
    ///   two paragraphs in the item, outside the subset; iOS joins the text;
    /// - a nested item before a paragraph: the paragraph's text joins the item;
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
        if let path = kind.listPath {
            if afterKind.isListItem { return .edited(NSRange(location: join(current, after), length: 0)) }
            if case .heading = afterKind { return .edited(NSRange(location: join(current, after), length: 0)) }
            if path.depth > 1 { return .edited(NSRange(location: join(current, after), length: 0)) }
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
            storage.deleteCharacters(in: range)
            return 0
        }
        let firstKind = blockKind(of: first)
        let startsAnItem = firstKind.isListItem && range.location == first.content.location
        let endsAParagraph = NSMaxRange(range) == NSMaxRange(last.content)
        if startsAnItem, endsAParagraph, subtreeEnd(of: first) == last {
            return deleteParagraphs(from: first, through: last)
        }
        let firstRun = firstKind.isListItem ? startOfList(from: first) : first
        let lastRunEnd = endOfList(from: last)
        let fromStartOfTopBlock = range.location == first.content.location && firstRun == first
        if fromStartOfTopBlock, firstKind.isListItem, endsAParagraph, endOfList(from: first) == last {
            return deleteParagraphs(from: first, through: last)
        }
        let sameList = firstKind.isListItem && blockKind(of: last) == firstKind
        let reachesEndOfLastTopBlock = endsAParagraph && (!blockKind(of: last).isListItem || lastRunEnd == last)
        if fromStartOfTopBlock, !sameList, !reachesEndOfLastTopBlock {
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

    /// Return in an empty item with nothing nested in it: it goes one level out, as
    /// Tiptap's `splitListItem` lifts it. A top-level item leaves the list as an empty
    /// paragraph, and a middle item splits the list in two. Marks chosen for typing are
    /// dropped, as the web drops them here.
    ///
    /// In an empty nested item that is not the last of its list, the web puts an empty
    /// paragraph inside the item around it, outside the subset; iOS lifts it as it lifts
    /// the last one.
    func liftEmptyItem(_ item: EditorParagraph) -> Int {
        liftOneLevel([item])
        repairNesting()
        pending = nil
        return item.content.location
    }

    // MARK: Commands

    /// The bullet list or numbered list button, as Tiptap's `toggleBulletList` and
    /// `toggleOrderedList` do within the subset. Over items that share a list (the
    /// innermost list they are all in):
    /// - that list is already this kind: the items go one level out (`liftListItems`);
    /// - otherwise that list changes kind, whole. Lists nested in it keep theirs.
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
        let selected = selectedParagraphs(selection)
        let paths = selected.compactMap { blockKind(of: $0).listPath }
        storage.beginEditing()
        defer { storage.endEditing() }
        pending = nil
        defer { repairNesting() }
        if paths.count == selected.count {
            if let items = itemRange(selected) {
                let own = blockKind(of: items[0]).listPath!
                if own.list.kind == list {
                    liftOneLevel(items)
                    return true
                }
                changeKind(of: startOfList(from: items[0]), to: list)
                mergeAdjacentLists(from: items[0], through: items[items.count - 1])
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
            mergeAdjacentLists(from: selected[0], through: selected[selected.count - 1])
            return true
        }
        let target = EditorListLevel(kind: list, number: newListNumber())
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
        mergeAdjacentLists(from: selected[0], through: selected[selected.count - 1])
        return true
    }

    /// Shift-Tab: the items the selection covers go one level out, as Tiptap's
    /// `liftListItem` does: those of the innermost list the selection is all in, with
    /// what is nested in them. Over items of several top-level lists, every item it
    /// touches goes one level out. Paragraphs and headings are left alone. Returns
    /// whether anything changed.
    @discardableResult
    public func liftListItems(for selection: NSRange) -> Bool {
        let selected = selectedParagraphs(selection)
        let items = itemRange(selected) ?? selected.filter { blockKind(of: $0).isListItem }
        guard !items.isEmpty else { return false }
        storage.beginEditing()
        liftOneLevel(items)
        repairNesting()
        storage.endEditing()
        pending = nil
        return true
    }

    /// Whether Tab would nest anything at this selection: the toolbar's Indent button.
    public func canSinkListItems(for selection: NSRange) -> Bool {
        guard let items = itemRange(selectedParagraphs(selection)), let first = items.first else { return false }
        return previousSibling(of: first) != nil
    }

    /// Tab: the items the selection covers go one level in, as Tiptap's `sinkListItem`
    /// does: those of the innermost list the selection is all in, with what is nested in
    /// them. They join the list nested last in the item before them when it is the
    /// same kind as their own list, or start a new one of that kind. Nothing changes
    /// when the first of them is the first item of its list, or the selection is not
    /// all in one list. Returns whether anything changed.
    @discardableResult
    public func sinkListItems(for selection: NSRange) -> Bool {
        let selected = selectedParagraphs(selection)
        guard let items = itemRange(selected), let first = items.first, previousSibling(of: first) != nil,
              let path = blockKind(of: first).listPath, let before = previous(first),
              let beforePath = blockKind(of: before).listPath else { return false }
        let depth = path.depth
        let into: EditorListLevel
        if beforePath.depth > depth, beforePath.levels[depth].kind == path.list.kind {
            into = beforePath.levels[depth]
        } else {
            into = EditorListLevel(kind: path.list.kind, number: newListNumber())
        }
        storage.beginEditing()
        var paragraph: EditorParagraph? = first
        let end = subtreeEnd(of: items[items.count - 1])
        while let current = paragraph, current.content.location <= end.content.location {
            if var levels = blockKind(of: current).listPath?.levels {
                levels.insert(into, at: depth)
                setKind(.listItem(EditorListPath(levels)), of: current)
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

    private func path(of paragraph: EditorParagraph) -> EditorListPath? {
        blockKind(of: paragraph).listPath
    }

    /// Whether a path is in the list `prefix` ends with: an item of it, or nested in one.
    private static func path(_ path: EditorListPath?, isIn prefix: ArraySlice<EditorListLevel>) -> Bool {
        guard let path, path.depth >= prefix.count else { return false }
        return path.levels[0..<prefix.count] == prefix
    }

    /// The last paragraph of an item with everything nested in it; the item itself when
    /// nothing is.
    func subtreeEnd(of item: EditorParagraph) -> EditorParagraph {
        guard let own = path(of: item) else { return item }
        var last = item
        while let after = next(last), let afterPath = path(of: after), own.isPrefix(of: afterPath) { last = after }
        return last
    }

    func hasNestedItems(_ item: EditorParagraph) -> Bool {
        subtreeEnd(of: item) != item
    }

    /// The first item of the list this item is in.
    func startOfList(from item: EditorParagraph) -> EditorParagraph {
        guard let own = path(of: item) else { return item }
        var first = item
        while let before = previous(first), Self.path(path(of: before), isIn: own.levels[...]) { first = before }
        return first
    }

    /// The last paragraph of the list this item is in, what is nested in it included.
    func endOfList(from item: EditorParagraph) -> EditorParagraph {
        guard let own = path(of: item) else { return item }
        var last = item
        while let after = next(last), Self.path(path(of: after), isIn: own.levels[...]) { last = after }
        return last
    }

    /// The item before this one in its own list, past whatever is nested in it.
    func previousSibling(of item: EditorParagraph) -> EditorParagraph? {
        guard let own = path(of: item) else { return nil }
        var before = previous(item)
        while let candidate = before, let candidatePath = path(of: candidate), own.isPrefix(of: candidatePath) {
            before = previous(candidate)
        }
        guard let candidate = before, path(of: candidate) == own else { return nil }
        return candidate
    }

    /// The top-level item this item is in, or the item itself.
    private func topLevelItem(of item: EditorParagraph) -> EditorParagraph {
        var current = item
        while let own = path(of: current), own.depth > 1, let before = previous(current) { current = before }
        return current
    }

    /// The items a command acts on, as ProseMirror's `blockRange` finds them: the items
    /// of the innermost list every selected paragraph is in, from the one holding the
    /// first paragraph to the one holding the last. Nil when a paragraph or heading is
    /// selected, or the selection spans two top-level lists.
    func itemRange(_ selected: [EditorParagraph]) -> [EditorParagraph]? {
        let paths = selected.compactMap(path(of:))
        guard paths.count == selected.count, let firstPath = paths.first else { return nil }
        let depth = paths.reduce(firstPath.depth) { min($0, firstPath.sharedDepth(with: $1)) }
        guard depth >= 1 else { return nil }
        let list = Array(firstPath.levels[0..<depth])
        func holder(of paragraph: EditorParagraph) -> EditorParagraph {
            var current = paragraph
            while path(of: current)?.levels != list, let before = previous(current) { current = before }
            return current
        }
        let firstItem = holder(of: selected[0])
        let lastItem = holder(of: selected[selected.count - 1])
        var items = [firstItem]
        var current = firstItem
        while current != lastItem {
            guard let after = next(subtreeEnd(of: current)), path(of: after)?.levels == list else { break }
            items.append(after)
            current = after
        }
        return items
    }

    /// Gives a run of paragraphs one kind, in one attribute write.
    func setKind(_ kind: EditorBlockKind, from first: EditorParagraph, through last: EditorParagraph) {
        if last.terminator == nil { lastBlock = kind }
        let range = NSRange(location: first.content.location, length: NSMaxRange(last.full) - first.content.location)
        if range.length > 0 { storage.addAttribute(.yidhanBlock, value: kind.attributeValue, range: range) }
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
            guard let itemPath = path(of: item) else { continue }
            if itemPath.depth == 1 {
                setKind(.paragraph, of: item)
                continue
            }
            let depth = itemPath.depth
            let end = subtreeEnd(of: item)
            if index == items.count - 1, end != item, let endPath = path(of: end),
               endPath.levels[depth].kind == itemPath.list.kind, let after = next(end),
               Self.path(path(of: after), isIn: itemPath.levels[0..<depth]) {
                let nestedList = endPath.levels[depth]
                rewriteLevels(from: after, through: endOfList(from: after)) { levels in
                    if levels.count >= depth, levels[depth - 1] == itemPath.list { levels[depth - 1] = nestedList }
                }
            }
            setKind(.listItem(EditorListPath(Array(itemPath.levels.dropLast()))), of: item)
        }
    }

    /// Items leave every list as `kind`, a paragraph or heading, as Tiptap's
    /// `clearNodes` lifts them. The caller runs `repairNesting` after.
    func lift(_ items: [EditorParagraph], to kind: EditorBlockKind) {
        for item in items where blockKind(of: item).isListItem {
            setKind(kind, of: item)
        }
    }

    /// Changes the kind of the list an item is in, for every item of it. Lists nested in
    /// it keep their own kinds.
    private func changeKind(of item: EditorParagraph, to kind: EditorListKind) {
        guard let own = path(of: item) else { return }
        let depth = own.depth
        var level = own.list
        level.kind = kind
        rewriteLevels(from: startOfList(from: item), through: endOfList(from: item)) { levels in
            if levels.count >= depth, levels[depth - 1] == own.list { levels[depth - 1] = level }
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
            if var levels = path(of: current)?.levels {
                let before = levels
                change(&levels)
                if levels != before { setKind(.listItem(EditorListPath(levels)), of: current) }
            }
            paragraph = next(current)
        }
    }

    /// Joins lists of the same kind that touch at the same depth in the same item (or at
    /// the top level), from the block before `first`'s top-level list (or that list's
    /// first item, at the start of the note) to the end of `last`'s list, as Tiptap joins
    /// a list with its neighbours after a list command.
    func mergeAdjacentLists(from first: EditorParagraph, through last: EditorParagraph) {
        let start = startOfList(from: topLevelItem(of: first))
        var current = previous(start) ?? start
        let end = NSMaxRange(endOfList(from: topLevelItem(of: last)).full)
        while current.content.location < end, let after = next(current) {
            if let currentPath = path(of: current), let afterPath = path(of: after), afterPath.depth <= currentPath.depth {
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
    /// `liftListItem` joins the items after a lifted one to its nested list.
    /// Running it on a tree changes nothing.
    public func repairNesting() {
        var open: [EditorListLevel] = []
        var seen: Set<EditorListLevel> = []
        var renamed: [EditorListLevel: EditorListLevel] = [:]
        var paragraph: EditorParagraph? = self.paragraph(at: 0)
        while let current = paragraph {
            defer { paragraph = next(current) }
            guard let itemPath = path(of: current) else {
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
            if levels != path.levels { setKind(.listItem(EditorListPath(levels)), of: current) }
            open = levels
            seen.formUnion(levels)
        }
    }
}
