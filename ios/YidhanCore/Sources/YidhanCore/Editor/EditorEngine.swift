import Foundation

/// The editor's rules over its text storage, without UIKit.
///
/// The app passes in the text view's `NSTextStorage` (an `NSMutableAttributedString`);
/// tests pass a plain one. Typing goes through UIKit as usual, then `normalize` makes
/// the touched paragraphs whole again. Every other edit (Return, a hard break, a block
/// command, a mark on a selection, a replacement across paragraphs) goes through a
/// method here, so the rules do not depend on which UIKit path an edit took. UIKit's
/// `insertText` from code skips the delegate (167-1 RESULTS.md, finding 3), so the app
/// never uses it for its own edits.
///
/// List editing (Return, Backspace and Delete at item edges, the list commands) is in
/// `EditorLists.swift`, paste in `EditorPaste.swift`, Smart typography in
/// `EditorSmartTypography.swift`. Saving is the autosaver's (167-6). Numbers are drawn by
/// the app; the storage holds none.
public final class EditorEngine {
    public let storage: NSMutableAttributedString
    /// The kind of the last paragraph, which has no `\n` to carry it.
    public internal(set) var lastBlock: EditorBlockKind
    /// The quotes the last paragraph is in, for the same reason (171-3).
    public internal(set) var lastQuotes: [Int]
    /// The last paragraph's alignment, for the same reason (171-4).
    public internal(set) var lastAlign: TextAlign?
    public private(set) var emptyIsNoBlocks: Bool
    var lastListNumber: Int
    /// Marks chosen with a caret and nothing typed yet (ProseMirror's stored marks).
    /// They hold only while the caret stays where they were chosen.
    var pending: (location: Int, marks: EditableMarks)?
    /// The Smart typography rule that just ran, for Backspace to undo. Any later change
    /// to the storage forgets it (`normalize` runs on every change).
    var smartRuleUndo: SmartRuleUndo?

    /// Loads the note into `storage`, replacing whatever it held. Opening changes no
    /// byte: no trailing paragraph is added here, only by `serializeForSave` on save.
    public init(note: EditableNote, storage: NSMutableAttributedString) {
        let content = EditorText.content(for: note.document)
        self.storage = storage
        lastBlock = content.lastBlock
        lastQuotes = content.lastQuotes
        lastAlign = content.lastAlign
        emptyIsNoBlocks = content.emptyIsNoBlocks
        lastListNumber = content.lastListNumber
        storage.setAttributedString(content.text)
    }

    /// Replaces the whole note with another stored version of it, as opening it would.
    /// For a change made elsewhere (168-4). `lastBlock` is set first, as in `restore`.
    func load(_ note: EditableNote) {
        let content = EditorText.content(for: note.document)
        lastBlock = content.lastBlock
        lastQuotes = content.lastQuotes
        lastAlign = content.lastAlign
        emptyIsNoBlocks = content.emptyIsNoBlocks
        lastListNumber = max(lastListNumber, content.lastListNumber)
        pending = nil
        smartRuleUndo = nil
        storage.setAttributedString(content.text)
    }

    public var string: NSString { storage.string as NSString }

    /// The model for what the text view holds now.
    public var document: EditableDocument {
        EditorText.document(from: storage, lastBlock: lastBlock, lastQuotes: lastQuotes, lastAlign: lastAlign, emptyIsNoBlocks: emptyIsNoBlocks)
    }

    public func paragraph(at location: Int) -> EditorParagraph {
        EditorText.paragraph(at: location, in: string)
    }

    public func blockKind(of paragraph: EditorParagraph) -> EditorBlockKind {
        EditorText.blockKind(of: paragraph, in: storage, lastBlock: lastBlock)
    }

    /// The quotes a paragraph is in, outermost first (171-3).
    public func quotes(of paragraph: EditorParagraph) -> [Int] {
        guard let terminator = paragraph.terminator else { return lastQuotes }
        return EditorText.quotes(at: terminator, in: storage)
    }

    /// A paragraph's alignment (171-4); nil for none, and always for code and rules.
    public func align(of paragraph: EditorParagraph) -> TextAlign? {
        guard let terminator = paragraph.terminator else { return blockKind(of: paragraph).holdsAlignment ? lastAlign : nil }
        return EditorText.alignment(at: terminator, in: storage)
    }

    /// A paragraph's whole `.yidhanBlock` value: its quotes, its kind and its alignment.
    func blockValue(of paragraph: EditorParagraph) -> String {
        EditorText.blockValue(blockKind(of: paragraph), quotes: quotes(of: paragraph), align: align(of: paragraph))
    }

    // MARK: Normalizing

    /// Makes every paragraph the range touches carry one kind on every character, read
    /// from its `\n` (or `lastBlock`), and strips marks from `\n`. Run after any edit;
    /// running it twice changes nothing. Returns the range of the paragraphs touched.
    @discardableResult
    public func normalize(_ range: NSRange) -> NSRange {
        smartRuleUndo = nil
        let string = self.string
        let clamped = NSRange(location: min(range.location, string.length), length: min(range.length, string.length - min(range.location, string.length)))
        let touched = EditorText.paragraphs(touching: clamped, in: string)
        for paragraph in touched where paragraph.full.length > 0 {
            // A rule holds only its rule character; anything else makes it a paragraph,
            // and code holds no marks (171-3).
            let blockKind = self.blockKind(of: paragraph)
            if blockKind.isRule, string.substring(with: paragraph.content) != EditorText.ruleString {
                setBlock(.paragraph, quotes: quotes(of: paragraph), of: paragraph)
            } else if blockKind.isCode, paragraph.content.length > 0 {
                // A hard break in code is a new line: the same length, so a caret stays.
                if string.substring(with: paragraph.content).contains(EditorText.hardBreakString) || hasMarks(in: paragraph.content) {
                    settleCode(in: paragraph)
                }
            }
            let kind = blockValue(of: paragraph)
            var uniform = true
            storage.enumerateAttribute(.yidhanBlock, in: paragraph.full, options: []) { value, _, stop in
                if value as? String != kind { uniform = false; stop.pointee = true }
            }
            if !uniform { storage.addAttribute(.yidhanBlock, value: kind, range: paragraph.full) }
            if let terminator = paragraph.terminator, !EditorText.marks(at: terminator, in: storage).isEmpty {
                EditorText.setMarks([], range: NSRange(location: terminator, length: 1), in: storage)
            }
        }
        guard let first = touched.first, let last = touched.last else { return clamped }
        return NSRange(location: first.content.location, length: NSMaxRange(last.full) - first.content.location)
    }

    // MARK: Typing state

    /// The kind and marks the next typed character takes at this selection.
    ///
    /// Marks follow ProseMirror's `$from.marks()`: the character before the caret in
    /// the same paragraph, or the first character of the paragraph when the caret is at
    /// its start. Never the `\n` before it, so bold at the end of one paragraph does not
    /// carry into the next.
    public func typingState(at selection: NSRange) -> (block: EditorBlockKind, marks: EditableMarks) {
        let paragraph = self.paragraph(at: selection.location)
        let block = blockKind(of: paragraph)
        // Code and rules hold no marks.
        guard block.holdsMarks else { return (block, []) }
        if selection.length == 0, let pending, pending.location == selection.location {
            return (block, pending.marks)
        }
        let marks: EditableMarks
        if selection.location > paragraph.content.location {
            marks = EditorText.marks(at: selection.location - 1, in: storage)
        } else if paragraph.content.length > 0 {
            marks = EditorText.marks(at: paragraph.content.location, in: storage)
        } else {
            marks = []
        }
        return (block, marks)
    }

    /// The marks text typed over this selection takes, as ProseMirror's
    /// `replaceSelectionWith` gives them: with a caret, `typingState`; over a selection,
    /// the marks of its first character (`marksAcross`), or none when it starts at the
    /// end of its paragraph.
    public func typingMarks(replacing selection: NSRange) -> EditableMarks {
        selection.length == 0 ? typingState(at: selection).marks : marksAcross(selection) ?? []
    }

    /// ProseMirror's `$from.marksAcross($to)`: the marks of the first selected
    /// character, or nil when the selection starts at the end of its paragraph.
    public func marksAcross(_ selection: NSRange) -> EditableMarks? {
        let paragraph = self.paragraph(at: selection.location)
        guard selection.location < NSMaxRange(paragraph.content) else { return nil }
        return EditorText.marks(at: selection.location, in: storage)
    }

    /// Deleting a selection keeps the marks of its first character for the next typed
    /// text, as ProseMirror's `TextSelection.replace` runs `ensureMarks(marksAcross)`.
    /// Called before the selection is deleted; the marks hold while the caret stays at
    /// the start of the deleted range.
    public func keepMarksOfDeletedSelection(_ selection: NSRange) {
        guard selection.length > 0, let marks = marksAcross(selection) else { return }
        pending = (selection.location, marks)
    }

    /// The semantic attributes for typing at this selection.
    public func typingAttributes(at selection: NSRange) -> [NSAttributedString.Key: Any] {
        let state = typingState(at: selection)
        return EditorText.attributes(block: state.block.attributeValue, marks: state.block.holdsMarks ? typingMarks(replacing: selection) : [])
    }

    // MARK: Edits

    /// Replaces a range with text in the given marks. Each `\n` in the text starts a new
    /// paragraph; U+2028 is a hard break. When the range crosses paragraphs, everything
    /// it joins takes the kind of the paragraph where it starts, as ProseMirror joins
    /// blocks. Returns the caret after the inserted text.
    @discardableResult
    public func replace(_ range: NSRange, with text: String, marks: EditableMarks) -> Int {
        let range = EditorText.graphemeAligned(range, in: string)
        storage.beginEditing()
        keepItemOpen(across: range)
        let startParagraph = paragraph(at: range.location)
        let kind = blockKind(of: startParagraph)
        let quotes = self.quotes(of: startParagraph)
        let align = self.align(of: startParagraph)
        let value = EditorText.blockValue(kind, quotes: quotes, align: align)
        let endParagraph = paragraph(at: NSMaxRange(range))
        let endKind = blockKind(of: endParagraph)
        let endsInLastParagraph = endParagraph.terminator == nil
        let crossesParagraphs = endParagraph.content.location != paragraph(at: range.location).content.location
        let inserted = NSMutableAttributedString()
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if index > 0 { inserted.append(NSAttributedString(string: "\n", attributes: [.yidhanBlock: value])) }
            inserted.append(NSAttributedString(string: line, attributes: EditorText.attributes(block: value, marks: kind.holdsMarks ? marks : [])))
        }
        storage.replaceCharacters(in: range, with: inserted)
        let caret = range.location + inserted.length
        // The paragraph the edit ends in kept the `\n` of the paragraph the range ended
        // in. It is joined to the start paragraph now, so it takes that kind.
        let joined = paragraph(at: caret)
        if let terminator = joined.terminator {
            storage.addAttribute(.yidhanBlock, value: value, range: NSRange(location: terminator, length: 1))
        } else if endsInLastParagraph {
            lastBlock = kind
            lastQuotes = quotes
            lastAlign = kind.holdsAlignment ? align : nil
        }
        normalize(NSRange(location: range.location, length: inserted.length))
        // Across two lists at the same depth, the rest of the second list joins the
        // first, as ProseMirror joins the two list nodes when it deletes between them. A
        // checklist and a bullet or numbered list hold different item types and never
        // join (178-2).
        // The rest of the item the range ended in goes too: its blocks and nested lists
        // (171-4).
        if let path = kind.listPath, let endPath = endKind.listPath, endPath.levels != path.levels,
           endPath.depth == path.depth, endPath.isTaskItem == path.isTaskItem,
           let next = self.next(joined), Self.path(treePath(of: next), isIn: endPath.levels[...]) {
            var paragraph: EditorParagraph? = next
            while let current = paragraph, let currentPath = treePath(of: current), Self.path(currentPath, isIn: endPath.levels[...]) {
                let moved = path.levels + currentPath.levels[path.depth...]
                setTreePath(currentPath.replacingLevels(Array(moved)), of: current)
                paragraph = self.next(current)
            }
        }
        // What was nested in a paragraph this joined away moves out (`repairNesting`).
        if crossesParagraphs { repairNesting() }
        storage.endEditing()
        pending = nil
        return caret
    }

    /// Return. A selection is deleted first, by the rules of `deleteSelection`, as
    /// ProseMirror's `splitBlock` and `splitListItem` delete it. Then the paragraph splits
    /// at the caret; both halves keep its kind, except that Return at the end of a
    /// heading starts a paragraph, as ProseMirror does. In a list item the split makes a
    /// new item in the same list, and what is nested in the item goes with the second
    /// half. Return in an empty item with nothing nested in it goes one level out
    /// instead (`liftEmptyItem`). The marks at the caret carry on into the new paragraph, as
    /// Tiptap's `splitBlock` keeps bold and italic. Returns the new caret.
    ///
    /// A task item's tick stays with the item that was there (178-2): the new item after
    /// the split starts unticked, or, at the very start of the item, the new empty item
    /// before it does (Tiptap's `splitListItem`, `keepOnSplit: false`).
    @discardableResult
    public func insertParagraphBreak(replacing range: NSRange) -> Int {
        let marks = marksKeptOnSplit(range)
        let range = EditorText.graphemeAligned(range, in: string)
        // Over a selection across paragraphs, ProseMirror's `splitListItem` does not run
        // (the selection's ends are in two blocks) and `splitBlock` splits the joined
        // paragraph inside the item (171-4).
        let acrossParagraphs = range.length > 0 && paragraph(at: range.location) != paragraph(at: NSMaxRange(range))
        storage.beginEditing()
        defer { storage.endEditing() }
        // Tiptap runs its input rules on Enter too, reading it as "\n": `>`, three
        // backticks or `___` then Return makes the block (171-3).
        if range.length == 0, let match = blockInputRuleMatch(typing: "\n", over: range) {
            return applyBlockInputRule(match.rule, range: NSRange(location: match.range.location, length: match.range.length - 1))
        }
        let start = range.length > 0 ? deleteSelection(range) : range.location
        let original = paragraph(at: start)
        let kind = blockKind(of: original)
        if kind.isRule {
            let caret = insertEmptyParagraph(after: original)
            normalize(NSRange(location: caret, length: 0))
            pending = nil
            return caret
        }
        if kind.isCode {
            pending = nil
            return codeReturn(at: start, in: original)
        }
        // The web checks for an empty block before it deletes the selection, so a
        // selection never lifts: what it empties splits (171-4).
        let wasEmpty = range.length == 0 && original.content.length == 0
        if kind.isListItem, wasEmpty, !hasNestedItems(original) {
            return liftEmptyItem(original)
        }
        let inItemParagraph = kind.isInItem && kind.leafKind == .paragraph && ownQuotes(of: original).isEmpty
        if inItemParagraph, wasEmpty, isLastInItem(original) {
            return liftEmptyBlockInItem(original)
        }
        if !kind.isListItem, wasEmpty, !ownQuotes(of: original).isEmpty {
            return liftEmptyBlock(original)
        }
        let atEnd = start >= NSMaxRange(original.content)
        let atStart = start == original.content.location
        let caret = replace(NSRange(location: start, length: 0), with: "\n", marks: [])
        if case .heading = kind.leafKind, atEnd {
            setKind(.paragraph, of: paragraph(at: caret))
        }
        if acrossParagraphs, case .listItem(let path) = kind {
            setKind(.inItem(levels: path.levels, leaf: .paragraph), of: paragraph(at: caret))
        } else if inItemParagraph, !acrossParagraphs, let levels = kind.itemLevels {
            // `splitListItem`: the rest of the item, from the caret on, is a new item.
            setKind(.listItem(EditorListPath(levels)), of: paragraph(at: caret))
            repairNesting()
        }
        if kind.isChecked, !acrossParagraphs {
            let fresh = atStart ? paragraph(at: start) : paragraph(at: caret)
            setKind(kind.unchecked, of: fresh)
        }
        if let marks { pending = (caret, marks) }
        // The web's autolink runs on the paragraph before the split (171-2).
        applyLinkRules(inserted: NSRange(location: start, length: 1), changed: NSRange(location: start, length: 1))
        return caret
    }

    /// A hard break (`<br>`), as Tiptap's `setHardBreak` inserts it: the break itself
    /// carries no mark, and the next typed character takes the marks kept on a split
    /// (`marksKeptOnSplit`).
    @discardableResult
    public func insertHardBreak(replacing range: NSRange) -> Int {
        // In a code block, Shift-Return leaves it (`exitCode`); elsewhere a hard break.
        let head = paragraph(at: NSMaxRange(range))
        if blockKind(of: head).isCode { return exitCode(from: head) }
        if blockKind(of: head).isRule { return insertParagraphBreak(replacing: range) }
        let marks = marksKeptOnSplit(range)
        let start = EditorText.graphemeAligned(range, in: string).location
        let caret = replace(range, with: EditorText.hardBreakString, marks: [])
        if let marks { pending = (caret, marks) }
        applyLinkRules(inserted: NSRange(location: start, length: 1), changed: NSRange(location: start, length: 1))
        return caret
    }

    /// The marks Tiptap's `splitBlock` and `setHardBreak` keep for the next typed text:
    /// the stored marks, or else, away from the start of the paragraph, the marks at the
    /// selection; without the link, which is not kept on a split (`keepOnSplit: false`).
    /// Nil at the start of a paragraph with no stored marks: the next typed text then
    /// takes the marks where it lands.
    func marksKeptOnSplit(_ range: NSRange) -> EditableMarks? {
        if range.length == 0, let pending, pending.location == range.location { return pending.marks.withoutLink }
        let end = NSMaxRange(range)
        guard end > paragraph(at: end).content.location else { return nil }
        return typingState(at: range).marks.withoutLink
    }

    /// Makes every paragraph or heading the selection touches this kind. Returns whether
    /// anything changed.
    ///
    /// List items follow Tiptap's `setNode`, which the web's toolbar runs: with the caret
    /// or selection in one item, the item leaves every list it is in as this kind (and
    /// the lists split around it). An item with lists nested in it stays an item: at the
    /// top level nothing changes, and a nested one moves to the top level with what is
    /// nested in it, as the web does. Over several blocks, items are left alone and only
    /// the blocks outside lists change; over several items and nothing else, nothing
    /// changes. A heading inside an item (`<li><h1>`) is never made.
    ///
    /// A selection that ends just after a `\n` does not touch the paragraph after it:
    /// UIKit's paragraph selection (a triple tap) takes the `\n` with it, and the writer
    /// chose one paragraph.
    ///
    /// Alignment (171-4) follows Tiptap's `setNode`: within one block the block keeps its
    /// alignment; over several, every paragraph and heading the command sets loses it,
    /// one already of this kind included, as ProseMirror's `setBlockType` gives each the
    /// command's attributes alone.
    @discardableResult
    public func setTextBlock(_ kind: EditorBlockKind, for selection: NSRange) -> Bool {
        precondition(!kind.isListItem, "list commands are toggleList")
        let selected = selectedParagraphs(selection)
        if selected.count == 1, let path = blockKind(of: selected[0]).listPath {
            let item = selected[0]
            if blockAfterFirstParagraph(of: item) != nil {
                // A long item (171-4): the first paragraph leaves the list as this kind
                // and the paragraph after it starts the item. Only a paragraph can.
                storage.beginEditing()
                defer { storage.endEditing() }
                guard promoteBlockAfterFirstParagraph(of: item) else { return false }
                lift([item], to: kind)
                repairNesting()
                pending = nil
                return true
            }
            if hasNestedItems(item) {
                guard path.depth > 1 else { return false }
                storage.beginEditing()
                let end = subtreeEnd(of: item)
                var paragraph: EditorParagraph? = item
                while let current = paragraph, current.content.location <= end.content.location {
                    if let currentPath = treePath(of: current) {
                        setTreePath(currentPath.replacingLevels(Array(currentPath.levels[(path.depth - 1)...])), of: current)
                    }
                    paragraph = next(current)
                }
                repairNesting()
                storage.endEditing()
                pending = nil
                return true
            }
            storage.beginEditing()
            lift([item], to: kind)
            repairNesting()
            storage.endEditing()
            pending = nil
            return true
        }
        var changed = false
        storage.beginEditing()
        // From the last paragraph back: a code block becomes one paragraph, its lines
        // joined by hard breaks, which moves the paragraphs after it (171-3).
        var done: Int?
        let acrossBlocks = selected.count > 1 && !(selected.allSatisfy { blockKind(of: $0).isCode } && codeLines(of: selected[0]).last.content.location >= selected[selected.count - 1].content.location)
        for paragraph in selected.reversed() {
            if let done, paragraph.content.location >= done { continue }
            let current = blockKind(of: paragraph)
            guard !current.isListItem, !current.isRule else { continue }
            if current.leafKind == kind {
                if acrossBlocks, align(of: paragraph) != nil {
                    setBlock(kind, quotes: quotes(of: paragraph), align: nil, of: paragraph)
                    changed = true
                }
                continue
            }
            if current.isCode {
                let lines = codeLines(of: paragraph)
                codeToParagraph(lines.first, lines.last)
                setKind(kind, of: self.paragraph(at: lines.first.content.location))
                done = lines.first.content.location
            } else if acrossBlocks {
                setBlock(kind, quotes: quotes(of: paragraph), align: nil, of: paragraph)
            } else {
                setKind(kind, of: paragraph)
            }
            changed = true
        }
        if changed { repairNesting() }
        storage.endEditing()
        return changed
    }

    /// Ticks or unticks the box of the task item at `location`: a tap on the box (178-2).
    /// Only the item's kind changes, never its text, so the caret and the selection stay
    /// where they are and nothing else in the note moves. Returns false, changing
    /// nothing, when `location` is not in a task item.
    @discardableResult
    public func toggleTask(at location: Int) -> Bool {
        let item = paragraph(at: location)
        guard case .listItem(var path) = blockKind(of: item), path.isTaskItem else { return false }
        path.checked.toggle()
        storage.beginEditing()
        setKind(.listItem(path), of: item)
        storage.endEditing()
        return true
    }

    /// Gives a paragraph this kind; it stays in the quotes it is in, and keeps its
    /// alignment where the kind can hold one.
    func setKind(_ kind: EditorBlockKind, of paragraph: EditorParagraph) {
        setBlock(kind, quotes: quotes(of: paragraph), of: paragraph)
    }

    /// Gives a paragraph this kind in these quotes (171-3), keeping its alignment where
    /// the kind can hold one: Tiptap's `setNode`, `wrapIn` and `lift` keep a node's
    /// attributes (171-4). Code and rules drop it.
    func setBlock(_ kind: EditorBlockKind, quotes: [Int], of paragraph: EditorParagraph) {
        setBlock(kind, quotes: quotes, align: align(of: paragraph), of: paragraph)
    }

    /// Gives a paragraph this kind in these quotes, with this alignment. A block inside an
    /// item (171-4) given a paragraph, heading, code or rule kind stays inside its item;
    /// only a list kind takes it out (`setBlockOutsideItem` lifts it out whole).
    func setBlock(_ kind: EditorBlockKind, quotes: [Int], align: TextAlign?, of paragraph: EditorParagraph) {
        var kind = kind
        if !kind.isListItem, !kind.isInItem, case .inItem = blockKind(of: paragraph) {
            kind = blockKind(of: paragraph).withLeaf(kind)
        }
        setBlockOutsideItem(kind, quotes: quotes, align: align, of: paragraph)
    }

    /// Gives a paragraph exactly this kind, in these quotes, with this alignment.
    func setBlockOutsideItem(_ kind: EditorBlockKind, quotes: [Int], align: TextAlign?, of paragraph: EditorParagraph) {
        let align = kind.holdsAlignment ? align : nil
        if paragraph.terminator == nil {
            lastBlock = kind
            lastQuotes = quotes
            lastAlign = align
        }
        if paragraph.full.length > 0 {
            storage.addAttribute(.yidhanBlock, value: EditorText.blockValue(kind, quotes: quotes, align: align), range: paragraph.full)
        }
    }

    /// Whether the mark is on across the range, by Tiptap's `isMarkActive`: some of it has
    /// the mark, and every character of text in it either has the mark or is inline code
    /// (which excludes every other mark, so counts as having it). A hard break counts
    /// only when it carries a mark, as a mark-less hard break is skipped there; `\n`
    /// never counts.
    public func rangeHasMark(_ mark: EditableMarks, in range: NSRange) -> Bool {
        let string = self.string
        var counted = 0
        var matched = 0
        var excluded = 0
        let end = min(NSMaxRange(range), string.length)
        var index = range.location
        while index < end {
            let unit = string.character(at: index)
            if unit == EditorText.paragraphSeparator { index += 1; continue }
            // Code and rules hold no marks, so they do not count (171-3).
            if !blockKind(of: paragraph(at: index)).holdsMarks {
                index = NSMaxRange(paragraph(at: index).content)
                continue
            }
            let marks = EditorText.marks(at: index, in: storage)
            if unit == EditorText.hardBreak, marks.isEmpty { index += 1; continue }
            counted += 1
            if marks.contains(mark) {
                matched += 1
            } else if mark != .code, marks.contains(.code) {
                excluded += 1
            } else {
                // Off for this character, so off for the range. The toolbar asks this for
                // every mark on each selection change: stop here on a long selection.
                return false
            }
            index += 1
        }
        return counted > 0 && matched > 0 && matched + excluded >= counted
    }

    /// Toggles a mark, as Tiptap's `toggleMark` does. With a selection: removes it from
    /// the whole selection if it is on there (`rangeHasMark`), else adds it everywhere,
    /// hard breaks included and `\n` excluded. Adding code drops every other mark; adding
    /// anything to code changes nothing (`EditableMarks.adding`). With a caret: changes
    /// only what the next typed character takes (ProseMirror's stored marks), and the
    /// storage not at all.
    public func toggleMark(_ mark: EditableMarks, at selection: NSRange) {
        if selection.length == 0 {
            // A mark cannot go in code (171-3).
            guard blockKind(of: paragraph(at: selection.location)).holdsMarks else { return }
            var marks = typingState(at: selection).marks
            if marks.contains(mark) {
                marks.subtract(mark)
            } else {
                marks = marks.adding(mark)
            }
            pending = (selection.location, marks)
            return
        }
        let range = EditorText.graphemeAligned(selection, in: string)
        let remove = rangeHasMark(mark, in: range)
        storage.beginEditing()
        var index = range.location
        while index < NSMaxRange(range) {
            let holder = paragraph(at: index)
            if !blockKind(of: holder).holdsMarks {
                index = max(index + 1, NSMaxRange(holder.full))
                continue
            }
            var marks = EditorText.marks(at: index, in: storage)
            let piece = EditorText.markRun(at: index, in: storage, within: NSIntersectionRange(range, holder.full))
            if remove { marks.subtract(mark) } else { marks = marks.adding(mark) }
            EditorText.setMarks(marks, range: piece, in: storage)
            index = NSMaxRange(piece)
        }
        // `\n` never carries marks.
        normalize(range)
        storage.endEditing()
        pending = nil
    }

    /// A fresh number for a list made by a command or split off by one, so it never
    /// collides with a loaded list or another made since.
    public func newListNumber() -> Int {
        lastListNumber += 1
        return lastListNumber
    }

    // MARK: Snapshots, for undo of the edits made here

    /// An immutable copy of the storage, for the app's undo stack. `@unchecked
    /// Sendable` because `NSAttributedString` is not marked, but this copy is never
    /// mutated: UIKit's undo handler only needs to carry it.
    public struct Snapshot: @unchecked Sendable {
        public let text: NSAttributedString
        public let lastBlock: EditorBlockKind
        public var lastQuotes: [Int] = []
        public var lastAlign: TextAlign?
    }

    public func snapshot() -> Snapshot {
        Snapshot(text: NSAttributedString(attributedString: storage), lastBlock: lastBlock, lastQuotes: lastQuotes, lastAlign: lastAlign)
    }

    /// The storage as it was before an input method put marked text in it: the same
    /// storage without that range. UIKit does not ask the delegate before composing,
    /// so the app takes its undo snapshot this way.
    public func snapshot(excluding range: NSRange) -> Snapshot {
        let text = NSMutableAttributedString(attributedString: storage)
        if NSMaxRange(range) <= text.length { text.deleteCharacters(in: range) }
        return Snapshot(text: text, lastBlock: lastBlock, lastQuotes: lastQuotes, lastAlign: lastAlign)
    }

    /// `lastBlock` is set first: replacing the storage runs the app's storage delegate,
    /// which reads the last paragraph's kind from it.
    public func restore(_ snapshot: Snapshot) {
        lastBlock = snapshot.lastBlock
        lastQuotes = snapshot.lastQuotes
        lastAlign = snapshot.lastAlign
        pending = nil
        smartRuleUndo = nil
        storage.setAttributedString(snapshot.text)
    }

    /// Forgets marks chosen with a caret. The app calls this when the caret moves.
    public func clearPendingMarks(unlessAt location: Int) {
        if let pending, pending.location != location { self.pending = nil }
    }
}
