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
        emptyIsNoBlocks = content.emptyIsNoBlocks
        lastListNumber = content.lastListNumber
        storage.setAttributedString(content.text)
    }

    /// Replaces the whole note with another stored version of it, as opening it would.
    /// For a change made elsewhere (168-4). `lastBlock` is set first, as in `restore`.
    func load(_ note: EditableNote) {
        let content = EditorText.content(for: note.document)
        lastBlock = content.lastBlock
        emptyIsNoBlocks = content.emptyIsNoBlocks
        lastListNumber = max(lastListNumber, content.lastListNumber)
        pending = nil
        smartRuleUndo = nil
        storage.setAttributedString(content.text)
    }

    public var string: NSString { storage.string as NSString }

    /// The model for what the text view holds now.
    public var document: EditableDocument {
        EditorText.document(from: storage, lastBlock: lastBlock, emptyIsNoBlocks: emptyIsNoBlocks)
    }

    public func paragraph(at location: Int) -> EditorParagraph {
        EditorText.paragraph(at: location, in: string)
    }

    public func blockKind(of paragraph: EditorParagraph) -> EditorBlockKind {
        EditorText.blockKind(of: paragraph, in: storage, lastBlock: lastBlock)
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
            let kind = blockKind(of: paragraph).attributeValue
            var uniform = true
            storage.enumerateAttribute(.yidhanBlock, in: paragraph.full, options: []) { value, _, stop in
                if value as? String != kind { uniform = false; stop.pointee = true }
            }
            if !uniform { storage.addAttribute(.yidhanBlock, value: kind, range: paragraph.full) }
            if let terminator = paragraph.terminator,
               storage.attribute(.yidhanMarks, at: terminator, effectiveRange: nil) != nil {
                storage.removeAttribute(.yidhanMarks, range: NSRange(location: terminator, length: 1))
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
        return EditorText.attributes(block: state.block.attributeValue, marks: typingMarks(replacing: selection))
    }

    // MARK: Edits

    /// Replaces a range with text in the given marks. Each `\n` in the text starts a new
    /// paragraph; U+2028 is a hard break. When the range crosses paragraphs, everything
    /// it joins takes the kind of the paragraph where it starts, as ProseMirror joins
    /// blocks. Returns the caret after the inserted text.
    @discardableResult
    public func replace(_ range: NSRange, with text: String, marks: EditableMarks) -> Int {
        let range = EditorText.graphemeAligned(range, in: string)
        let kind = blockKind(of: paragraph(at: range.location))
        let endParagraph = paragraph(at: NSMaxRange(range))
        let endKind = blockKind(of: endParagraph)
        let endsInLastParagraph = endParagraph.terminator == nil
        let crossesParagraphs = endParagraph.content.location != paragraph(at: range.location).content.location
        let inserted = NSMutableAttributedString()
        for (index, line) in text.components(separatedBy: "\n").enumerated() {
            if index > 0 { inserted.append(NSAttributedString(string: "\n", attributes: [.yidhanBlock: kind.attributeValue])) }
            inserted.append(NSAttributedString(string: line, attributes: EditorText.attributes(block: kind.attributeValue, marks: marks)))
        }
        storage.beginEditing()
        storage.replaceCharacters(in: range, with: inserted)
        let caret = range.location + inserted.length
        // The paragraph the edit ends in kept the `\n` of the paragraph the range ended
        // in. It is joined to the start paragraph now, so it takes that kind.
        let joined = paragraph(at: caret)
        if let terminator = joined.terminator {
            storage.addAttribute(.yidhanBlock, value: kind.attributeValue, range: NSRange(location: terminator, length: 1))
        } else if endsInLastParagraph {
            lastBlock = kind
        }
        normalize(NSRange(location: range.location, length: inserted.length))
        // Across two lists at the same depth, the rest of the second list joins the
        // first, as ProseMirror joins the two list nodes when it deletes between them. A
        // checklist and a bullet or numbered list hold different item types and never
        // join (178-2).
        if let path = kind.listPath, let endPath = endKind.listPath, endPath.levels != path.levels,
           endPath.depth == path.depth, endPath.isTaskItem == path.isTaskItem,
           let next = self.next(joined), blockKind(of: next).listPath?.levels == endPath.levels {
            let end = endOfList(from: next)
            var paragraph: EditorParagraph? = next
            while let current = paragraph, current.content.location <= end.content.location {
                if let currentPath = blockKind(of: current).listPath {
                    let moved = path.levels + currentPath.levels[path.depth...]
                    setKind(.listItem(currentPath.replacingLevels(Array(moved))), of: current)
                }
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
        let marks = typingState(at: range).marks
        let range = EditorText.graphemeAligned(range, in: string)
        storage.beginEditing()
        defer { storage.endEditing() }
        let start = range.length > 0 ? deleteSelection(range) : range.location
        let original = paragraph(at: start)
        let kind = blockKind(of: original)
        if kind.isListItem, original.content.length == 0, !hasNestedItems(original) {
            return liftEmptyItem(original)
        }
        let atEnd = start >= NSMaxRange(original.content)
        let atStart = start == original.content.location
        let caret = replace(NSRange(location: start, length: 0), with: "\n", marks: [])
        if case .heading = kind, atEnd {
            setKind(.paragraph, of: paragraph(at: caret))
        }
        if kind.isChecked {
            let fresh = atStart ? paragraph(at: start) : paragraph(at: caret)
            setKind(kind.unchecked, of: fresh)
        }
        if !marks.isEmpty { pending = (caret, marks) }
        return caret
    }

    /// A hard break (`<br>`), in the marks the next typed character would take.
    @discardableResult
    public func insertHardBreak(replacing range: NSRange) -> Int {
        let marks = typingState(at: range).marks
        return replace(range, with: EditorText.hardBreakString, marks: marks)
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
    @discardableResult
    public func setTextBlock(_ kind: EditorBlockKind, for selection: NSRange) -> Bool {
        precondition(!kind.isListItem, "list commands are toggleList")
        let selected = selectedParagraphs(selection)
        if selected.count == 1, let path = blockKind(of: selected[0]).listPath {
            let item = selected[0]
            if hasNestedItems(item) {
                guard path.depth > 1 else { return false }
                storage.beginEditing()
                let end = subtreeEnd(of: item)
                var paragraph: EditorParagraph? = item
                while let current = paragraph, current.content.location <= end.content.location {
                    if let currentPath = blockKind(of: current).listPath {
                        setKind(.listItem(currentPath.replacingLevels(Array(currentPath.levels[(path.depth - 1)...]))), of: current)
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
        for paragraph in selected {
            let current = blockKind(of: paragraph)
            guard !current.isListItem, current != kind else { continue }
            setKind(kind, of: paragraph)
            changed = true
        }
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

    func setKind(_ kind: EditorBlockKind, of paragraph: EditorParagraph) {
        if paragraph.terminator == nil { lastBlock = kind }
        if paragraph.full.length > 0 {
            storage.addAttribute(.yidhanBlock, value: kind.attributeValue, range: paragraph.full)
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
            var run = NSRange()
            var marks = EditorText.marks(at: index, in: storage)
            _ = storage.attribute(.yidhanMarks, at: index, longestEffectiveRange: &run, in: range)
            let piece = NSIntersectionRange(run, range)
            if remove { marks.subtract(mark) } else { marks = marks.adding(mark) }
            if marks.isEmpty {
                storage.removeAttribute(.yidhanMarks, range: piece)
            } else {
                storage.addAttribute(.yidhanMarks, value: NSNumber(value: marks.rawValue), range: piece)
            }
            index = NSMaxRange(piece)
        }
        // `\n` never carries marks.
        normalize(range)
        storage.endEditing()
        pending = nil
    }

    /// ArrowRight at the very end of a paragraph whose text ends in inline code: Tiptap's
    /// `exitable` code mark (`Mark.handleExit`) types a space with the code mark taken
    /// off, so what comes next is plain. Returns the caret after the space, or nil when
    /// this is not that place and the arrow should move the caret as usual.
    public func exitCode(at selection: NSRange) -> Int? {
        guard canExitCode(at: selection) else { return nil }
        let marks = typingState(at: selection).marks.subtracting(.code)
        return replace(selection, with: " ", marks: marks)
    }

    /// Whether `exitCode` would type its space here.
    public func canExitCode(at selection: NSRange) -> Bool {
        guard selection.length == 0 else { return false }
        let paragraph = self.paragraph(at: selection.location)
        return selection.location == NSMaxRange(paragraph.content) && paragraph.content.length > 0
            && EditorText.marks(at: selection.location - 1, in: storage).contains(.code)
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
    }

    public func snapshot() -> Snapshot {
        Snapshot(text: NSAttributedString(attributedString: storage), lastBlock: lastBlock)
    }

    /// The storage as it was before an input method put marked text in it: the same
    /// storage without that range. UIKit does not ask the delegate before composing,
    /// so the app takes its undo snapshot this way.
    public func snapshot(excluding range: NSRange) -> Snapshot {
        let text = NSMutableAttributedString(attributedString: storage)
        if NSMaxRange(range) <= text.length { text.deleteCharacters(in: range) }
        return Snapshot(text: text, lastBlock: lastBlock)
    }

    /// `lastBlock` is set first: replacing the storage runs the app's storage delegate,
    /// which reads the last paragraph's kind from it.
    public func restore(_ snapshot: Snapshot) {
        lastBlock = snapshot.lastBlock
        pending = nil
        smartRuleUndo = nil
        storage.setAttributedString(snapshot.text)
    }

    /// Forgets marks chosen with a caret. The app calls this when the caret moves.
    public func clearPendingMarks(unlessAt location: Int) {
        if let pending, pending.location != location { self.pending = nil }
    }
}
