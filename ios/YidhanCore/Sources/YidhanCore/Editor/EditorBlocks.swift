import Foundation

// Quotes, code blocks and rules in the editor (171-3).
//
// The text view holds them as paragraphs: a quote is a `q N/` prefix on the `.yidhanBlock`
// value of each paragraph in it, a code block is one paragraph per line with kind
// `pre N`, and a rule is a paragraph holding only U+FFFC with kind `hr` (`EditorText`).
//
// The web's rules are Tiptap's Blockquote, CodeBlock and HorizontalRule with StarterKit's
// defaults (`exitOnTripleEnter`, `exitOnArrowDown`, no Tab indent), ProseMirror's
// `joinBackward` and `joinForward`, and the input rules each extension adds.
// `scripts/note-html-corpus.mjs` records each one on the web (`quoteEdit/`, `codeEdit/`,
// `ruleEdit/`), and `EditorListCorpusTests` replays them here.

/// A block input rule: text typed at the start of a paragraph that makes a block of it.
public enum BlockInputRule: Equatable, Sendable {
    /// `> `: the paragraph goes into a quote (Blockquote's `wrappingInputRule`).
    case quote
    /// Three backticks or tildes, an optional language, then a space or Return: the
    /// paragraph becomes a code block (CodeBlock's `textblockTypeInputRule`). The language
    /// is not kept: the sanitizer strips the class.
    case codeBlock
    /// `---`, `—-` (two dashes Smart typography made a dash, then one), `___ ` or `*** `:
    /// a rule goes in before the paragraph (HorizontalRule's `nodeInputRule`).
    case horizontalRule
}

extension EditorEngine {
    // MARK: Structure

    /// The first and last line of the code block a line is in.
    func codeLines(of line: EditorParagraph) -> (first: EditorParagraph, last: EditorParagraph) {
        let kind = blockKind(of: line)
        let quotes = self.quotes(of: line)
        guard kind.isCode else { return (line, line) }
        var first = line
        while let before = previous(first), blockKind(of: before) == kind, self.quotes(of: before) == quotes { first = before }
        var last = line
        while let after = next(last), blockKind(of: after) == kind, self.quotes(of: after) == quotes { last = after }
        return (first, last)
    }

    /// The paragraphs of the block a paragraph starts, at its own level: a code block's
    /// lines, or the paragraph itself.
    func blockSpan(of paragraph: EditorParagraph) -> (first: EditorParagraph, last: EditorParagraph) {
        blockKind(of: paragraph).isCode ? codeLines(of: paragraph) : (paragraph, paragraph)
    }

    /// Whether a code line is the first of its block.
    func isFirstCodeLine(_ line: EditorParagraph) -> Bool {
        codeLines(of: line).first == line
    }

    /// Whether a block is a code block with more than one line.
    func isMultilineCode(_ paragraph: EditorParagraph) -> Bool {
        let lines = codeLines(of: paragraph)
        return blockKind(of: paragraph).isCode && lines.first != lines.last
    }

    /// Gives every paragraph from `first` through `last` these quotes, each keeping its kind.
    func setQuotes(from first: EditorParagraph, through last: EditorParagraph, _ change: ([Int]) -> [Int]) {
        var paragraph: EditorParagraph? = first
        while let current = paragraph, current.content.location <= last.content.location {
            setBlock(blockKind(of: current), quotes: change(quotes(of: current)), of: current)
            paragraph = next(current)
        }
    }

    /// The paragraphs in a quote's run, from `first` on: those whose quotes go on with
    /// `prefix` (the quote's own number last).
    func endOfQuote(_ prefix: [Int], from first: EditorParagraph) -> EditorParagraph {
        var last = first
        while let after = next(last), quotes(of: after).starts(with: prefix) { last = after }
        return last
    }

    static func sharedPrefix(_ a: [Int], _ b: [Int]) -> Int {
        var count = 0
        while count < a.count, count < b.count, a[count] == b[count] { count += 1 }
        return count
    }

    /// What typing over `selection` replaces: on a rule, the rule, which the web has
    /// selected there, so the typed text takes its place.
    public func typingRange(_ selection: NSRange) -> NSRange {
        let current = paragraph(at: selection.location)
        guard selection.length == 0, blockKind(of: current).isRule else { return selection }
        return current.content
    }

    // MARK: Lifting out of a quote

    /// A block leaves the quote it is directly in, as ProseMirror's `lift` takes it out
    /// one level. A block in the middle of a quote splits it in two. The caller is inside
    /// `beginEditing`.
    func liftOutOfQuote(_ paragraph: EditorParagraph) {
        let span = blockSpan(of: paragraph)
        setQuotes(from: span.first, through: span.last) { Array($0.dropLast()) }
        repairNesting()
    }

    /// The quote `after` starts at `level` joins the quote before it, numbered `number`,
    /// as ProseMirror joins two quotes when it deletes between them.
    func joinQuote(at level: Int, startingAt after: EditorParagraph, into number: Int) {
        let prefix = Array(quotes(of: after).prefix(level + 1))
        let last = endOfQuote(prefix, from: after)
        setQuotes(from: after, through: last) { quotes in
            var quotes = quotes
            quotes[level] = number
            return quotes
        }
        repairNesting()
    }

    // MARK: Rules

    /// Deletes a rule paragraph. What followed moves up to where it was.
    @discardableResult
    func deleteRule(_ rule: EditorParagraph) -> Int {
        storage.beginEditing()
        defer { storage.endEditing() }
        pending = nil
        if let after = next(rule) {
            storage.deleteCharacters(in: NSRange(location: rule.content.location, length: after.content.location - rule.content.location))
            normalize(NSRange(location: rule.content.location, length: 0))
            repairNesting()
            return rule.content.location
        }
        if blockKind(of: rule).isInItem, previous(rule) != nil {
            // The last block of the note, inside an item (171-4): the list is the note's
            // last block now, so the web's trailing paragraph takes the caret. The
            // rule's paragraph becomes that paragraph.
            storage.deleteCharacters(in: rule.content)
            lastBlock = .paragraph
            lastQuotes = []
            lastAlign = nil
            repairNesting()
            return rule.content.location
        }
        if let before = previous(rule), let terminator = before.terminator {
            lastAlign = align(of: before)
            lastBlock = blockKind(of: before)
            lastQuotes = quotes(of: before)
            storage.deleteCharacters(in: NSRange(location: terminator, length: storage.length - terminator))
            normalize(NSRange(location: before.content.location, length: 0))
            repairNesting()
            return terminator
        }
        lastBlock = .paragraph
        lastAlign = nil
        storage.deleteCharacters(in: NSRange(location: 0, length: storage.length))
        return 0
    }

    /// Inserts a rule paragraph before `paragraph`, in its quotes and in its item.
    /// Returns where `paragraph` starts now. Never before an item's first paragraph.
    func insertRule(before paragraph: EditorParagraph) -> Int {
        let value = EditorText.blockValue(kindBeside(paragraph, .horizontalRule), quotes: quotes(of: paragraph))
        storage.insert(NSAttributedString(string: EditorText.ruleString + "\n", attributes: [.yidhanBlock: value]), at: paragraph.content.location)
        return paragraph.content.location + 2
    }

    /// Inserts an empty paragraph after `paragraph`, in its quotes and in its item
    /// (171-4). Returns its start.
    func insertEmptyParagraph(after paragraph: EditorParagraph) -> Int {
        let quotes = self.quotes(of: paragraph)
        let kind = kindBeside(paragraph, .paragraph)
        let end = NSMaxRange(paragraph.content)
        if paragraph.terminator == nil {
            // The paragraph keeps its kind on the new `\n`; the new one is the last.
            storage.insert(NSAttributedString(string: "\n", attributes: [.yidhanBlock: blockValue(of: paragraph)]), at: end)
            lastBlock = kind
            lastQuotes = quotes
            lastAlign = nil
        } else {
            storage.insert(NSAttributedString(string: "\n", attributes: [.yidhanBlock: EditorText.blockValue(kind, quotes: quotes)]), at: end + 1)
        }
        return end + 1
    }

    // MARK: Joining blocks

    /// Joins `second`'s block to the end of `first`, as ProseMirror's `joinMaybeClear`
    /// does, and returns the caret, at the join. The joined paragraph keeps `first`'s
    /// kind. A code block joined to text brings its lines as hard breaks; text joined to
    /// a code block loses its marks and links, and its hard breaks become lines; code
    /// joined to code keeps its lines.
    func joinBlocks(_ first: EditorParagraph, _ second: EditorParagraph) -> Int {
        guard let terminator = first.terminator else { return first.content.location }
        let firstKind = blockKind(of: first)
        let secondKind = blockKind(of: second)
        storage.beginEditing()
        defer { storage.endEditing() }
        if secondKind.isCode {
            let lines = codeLines(of: second)
            if firstKind.isCode {
                setKind(firstKind, from: second, through: lines.last)
                setQuotes(from: second, through: lines.last) { _ in self.quotes(of: first) }
            } else {
                var line = lines.last
                while line.content.location > second.content.location, let before = previous(line) {
                    let separator = NSRange(location: NSMaxRange(before.content), length: 1)
                    storage.replaceCharacters(in: separator, with: NSAttributedString(string: EditorText.hardBreakString, attributes: [.yidhanBlock: blockValue(of: before)]))
                    line = before
                }
            }
        }
        let caret = replace(NSRange(location: terminator, length: 1), with: "", marks: [])
        if firstKind.isCode { settleCode(in: paragraph(at: caret)) }
        repairNesting()
        pending = nil
        return caret
    }

    /// Makes a code line hold what code holds: no marks, and a line for each hard break.
    func settleCode(in line: EditorParagraph) {
        guard line.content.length > 0 else { return }
        EditorText.setMarks([], range: line.content, in: storage)
        let value = blockValue(of: line)
        let string = self.string
        var index = NSMaxRange(line.content) - 1
        while index >= line.content.location {
            if string.character(at: index) == EditorText.hardBreak {
                storage.replaceCharacters(in: NSRange(location: index, length: 1), with: NSAttributedString(string: "\n", attributes: [.yidhanBlock: value]))
            }
            index -= 1
        }
    }

    // MARK: Return

    /// Return in a code line: a new line in the same block. At the end of the block, after
    /// two empty lines, the two go and a paragraph follows the block instead (Tiptap's
    /// `exitOnTripleEnter`). Returns the caret.
    func codeReturn(at caret: Int, in line: EditorParagraph) -> Int {
        let lines = codeLines(of: line)
        if line == lines.last, caret == NSMaxRange(line.content), line.content.length == 0,
           let before = previous(line), before.content.length == 0, before != lines.first {
            storage.deleteCharacters(in: before.full)
            let exit = paragraph(at: before.content.location)
            setKind(.paragraph, of: exit)
            normalize(exit.full)
            return exit.content.location
        }
        return replace(NSRange(location: caret, length: 0), with: "\n", marks: [])
    }

    /// Return in an empty paragraph or heading in a quote, as ProseMirror's
    /// `liftEmptyBlock`: as the quote's first or last block it leaves the quote; in the
    /// middle it splits the quote, and starts the second half.
    func liftEmptyBlock(_ paragraph: EditorParagraph) -> Int {
        let quotes = self.quotes(of: paragraph)
        let isFirst = previous(paragraph).map { !self.quotes(of: $0).starts(with: quotes) } ?? true
        let isLast = next(paragraph).map { !self.quotes(of: $0).starts(with: quotes) } ?? true
        if isFirst || isLast {
            liftOutOfQuote(paragraph)
        } else {
            let level = quotes.count - 1
            let fresh = newListNumber()
            let last = endOfQuote(quotes, from: paragraph)
            setQuotes(from: paragraph, through: last) { quotes in
                var quotes = quotes
                quotes[level] = fresh
                return quotes
            }
            repairNesting()
        }
        pending = nil
        return paragraph.content.location
    }

    /// Shift-Return in a code block: a new empty paragraph after the block, in the same
    /// quotes, and the code stays as it is (Tiptap's `exitCode`, which `setHardBreak`
    /// tries first). A selection is not deleted. Returns the caret.
    func exitCode(from line: EditorParagraph) -> Int {
        let last = codeLines(of: line).last
        storage.beginEditing()
        defer { storage.endEditing() }
        let caret = insertEmptyParagraph(after: last)
        normalize(NSRange(location: caret, length: 0))
        pending = nil
        return caret
    }

    // MARK: Commands

    /// Whether the Quote button is on: every paragraph the selection touches is in a
    /// quote, as Tiptap's `isActive('blockquote')`.
    public func isInQuote(_ selection: NSRange) -> Bool {
        let selected = selectedParagraphs(selection)
        return !selected.isEmpty && selected.allSatisfy { !quotes(of: $0).isEmpty }
    }

    /// Whether the Code block button is on: every paragraph the selection touches is code.
    public func isInCodeBlock(_ selection: NSRange) -> Bool {
        let selected = selectedParagraphs(selection).filter { !blockKind(of: $0).isRule }
        return !selected.isEmpty && selected.allSatisfy { blockKind(of: $0).isCode }
    }

    /// The Quote button: Tiptap's `toggleBlockquote`. Returns whether anything changed.
    ///
    /// - On (`isInQuote`): the selected blocks leave the innermost quote they share, as
    ///   `lift` does; a block in the middle splits the quote. In a list in a quote, the
    ///   items go one level out of their list instead, as `lift` lifts the innermost
    ///   thing. Blocks in two different quotes: nothing changes.
    /// - Off: the selected blocks, widened to whole blocks at the level they share (a
    ///   whole list, a whole code block, a whole quote), go into a new quote. With only
    ///   list items selected, nothing changes: an item cannot start with a quote.
    @discardableResult
    public func toggleBlockquote(for selection: NSRange) -> Bool {
        let selected = selectedParagraphs(selection)
        guard let firstSelected = selected.first, let lastSelected = selected.last else { return false }
        let allQuotes = selected.map(quotes(of:))
        let shared = allQuotes.dropFirst().reduce(allQuotes[0].count) { min($0, Self.sharedPrefix(allQuotes[0], $1)) }
        let common = Array(allQuotes[0].prefix(shared))
        // Blocks inside an item (171-4) take a quote of their own inside it, and leave
        // only the quotes inside it.
        let inItem = selected.contains { blockKind(of: $0).isInItem }
        if inItem, isInQuote(selection), selected.contains(where: { blockKind(of: $0).isInItem && ownQuotes(of: $0).isEmpty }) {
            return false
        }
        let inItems = !inItem && itemRange(selected) != nil && allQuotes.allSatisfy { $0 == allQuotes[0] }
        storage.beginEditing()
        defer { storage.endEditing() }
        pending = nil
        if isInQuote(selection) {
            if inItems {
                liftOneLevel(itemRange(selected) ?? [])
                repairNesting()
                return true
            }
            guard !common.isEmpty else { return false }
            let (first, last) = widened(firstSelected, lastSelected, toLevel: common.count)
            setQuotes(from: first, through: last) { quotes in
                var quotes = quotes
                quotes.remove(at: common.count - 1)
                return quotes
            }
            repairNesting()
            return true
        }
        if inItems { return false }
        // From a block inside an item to a block outside that item, the web wraps at the
        // level both share: the whole list goes into the quote (171-4).
        let holders = Set(selected.map { blockKind(of: $0).isInItem ? holderItem(of: $0)?.content.location : nil })
        let wholeLists = inItem && (holders.count > 1 || holders.contains(nil))
        // All in one list, the level both ends share is the list itself, where a quote
        // cannot go: nothing changes, as on the web.
        if wholeLists, Set(selected.map { treePath(of: $0)?.levels.first?.number }).count == 1,
           treePath(of: firstSelected) != nil {
            return false
        }
        let (first, last) = widened(firstSelected, lastSelected, toLevel: common.count, wholeLists: wholeLists)
        let fresh = newListNumber()
        setQuotes(from: first, through: last) { quotes in
            var quotes = quotes
            quotes.insert(fresh, at: common.count)
            return quotes
        }
        repairNesting()
        return true
    }

    /// The paragraphs from `first` to `last`, widened to whole blocks at quote depth
    /// `level`: a paragraph deeper in a quote takes that whole quote, a list item its
    /// whole list, a code line its whole block.
    private func widened(_ first: EditorParagraph, _ last: EditorParagraph, toLevel level: Int, wholeLists: Bool = false) -> (EditorParagraph, EditorParagraph) {
        /// The item that stands for a paragraph: itself, or with `wholeLists`, the item a
        /// block inside an item is in.
        func item(_ paragraph: EditorParagraph) -> EditorParagraph? {
            let kind = blockKind(of: paragraph)
            if kind.isListItem { return paragraph }
            if wholeLists, kind.isInItem { return holderItem(of: paragraph) }
            return nil
        }
        func start(of paragraph: EditorParagraph) -> EditorParagraph {
            let quotes = self.quotes(of: paragraph)
            if quotes.count > level {
                let prefix = Array(quotes.prefix(level + 1))
                var first = paragraph
                while let before = previous(first), self.quotes(of: before).starts(with: prefix) { first = before }
                return first
            }
            if let item = item(paragraph) { return startOfList(from: topLevelItem(item)) }
            return blockSpan(of: paragraph).first
        }
        func end(of paragraph: EditorParagraph) -> EditorParagraph {
            let quotes = self.quotes(of: paragraph)
            if quotes.count > level { return endOfQuote(Array(quotes.prefix(level + 1)), from: paragraph) }
            if let item = item(paragraph) { return endOfList(from: topLevelItem(item)) }
            return blockSpan(of: paragraph).last
        }
        return (start(of: first), end(of: last))
    }

    private func topLevelItem(_ item: EditorParagraph) -> EditorParagraph {
        var current = item
        // On the tree path, so a block inside an item (171-4) does not stop the walk.
        while let path = treePath(of: current), path.depth > 1, let before = previous(current) { current = before }
        return current
    }

    /// The Code block button: Tiptap's `toggleCodeBlock` (`toggleNode` to a paragraph).
    /// Returns whether anything changed.
    ///
    /// - On (`isInCodeBlock`): each selected code block becomes one paragraph, its lines
    ///   joined by hard breaks, in the quotes it was in.
    /// - Off: each selected paragraph or heading becomes a code block of its own, without
    ///   its marks, its hard breaks made lines. Selected code blocks stay as they are. List
    ///   items are left alone when anything else is selected; with only items selected,
    ///   they leave every list and quote first (`clearNodes`), then become code.
    @discardableResult
    public func toggleCodeBlock(for selection: NSRange) -> Bool {
        let selected = selectedParagraphs(selection).filter { !blockKind(of: $0).isRule }
        guard !selected.isEmpty else { return false }
        storage.beginEditing()
        defer { storage.endEditing() }
        pending = nil
        if isInCodeBlock(selection) {
            // From the last block back, so earlier ranges stay put.
            var blocks: [(first: EditorParagraph, last: EditorParagraph)] = []
            for paragraph in selected where blocks.last.map({ paragraph.content.location > $0.last.content.location }) ?? true {
                blocks.append(codeLines(of: paragraph))
            }
            for block in blocks.reversed() { codeToParagraph(block.first, block.last) }
            repairNesting()
            return true
        }
        let onlyItems = selected.allSatisfy { blockKind(of: $0).isListItem }
        var changed = false
        // From the last paragraph back, so earlier ranges stay put when hard breaks become lines.
        for paragraph in selected.reversed() {
            let kind = blockKind(of: paragraph)
            if kind.isCode { continue }
            if kind.isListItem && !onlyItems { continue }
            if kind.isListItem, blockAfterFirstParagraph(of: paragraph) != nil {
                // A long item (171-4): the paragraph after the first starts the item.
                guard promoteBlockAfterFirstParagraph(of: paragraph) else { continue }
            }
            let quotes = onlyItems ? [] : self.quotes(of: paragraph)
            setBlock(.codeBlock(newListNumber()), quotes: quotes, of: paragraph)
            settleCode(in: paragraph)
            changed = true
        }
        if changed { repairNesting() }
        return changed
    }

    /// A code block becomes one paragraph, its lines joined by hard breaks.
    func codeToParagraph(_ first: EditorParagraph, _ last: EditorParagraph) {
        var line = last
        while line.content.location > first.content.location, let before = previous(line) {
            storage.replaceCharacters(in: NSRange(location: NSMaxRange(before.content), length: 1), with: NSAttributedString(string: EditorText.hardBreakString, attributes: [.yidhanBlock: blockValue(of: before)]))
            line = before
        }
        setKind(.paragraph, of: paragraph(at: first.content.location))
        normalize(NSRange(location: first.content.location, length: 0))
    }

    /// Whether the Rule button can insert a rule here: anywhere. In a list item the rule
    /// goes inside the item, after its first paragraph (171-4).
    public func canInsertRule(at selection: NSRange) -> Bool {
        true
    }

    /// The Rule button: Tiptap's `setHorizontalRule`. A selection is deleted first. The
    /// rule goes in at the caret: an empty paragraph or heading becomes the rule; at the
    /// start of a block the rule goes before it, at the end after it, and in the middle
    /// it splits it (a code block into two). The caret goes to the start of the block
    /// after the rule; when the rule ends its quote or the note, a new empty paragraph
    /// follows it for the caret. Returns the caret, or nil when nothing changed.
    @discardableResult
    public func insertHorizontalRule(at selection: NSRange) -> Int? {
        guard canInsertRule(at: selection) else { return nil }
        storage.beginEditing()
        defer { storage.endEditing() }
        pending = nil
        smartRuleUndo = nil
        let caret = selection.length > 0 ? deleteSelection(selection) : selection.location
        let current = paragraph(at: caret)
        let kind = blockKind(of: current)
        // In a list item the rule goes inside the item (171-4). An item starts with a
        // paragraph, so at its start or in an empty one the paragraph stays, before it.
        let isItem = kind.isListItem
        let quotes = self.quotes(of: current)
        let ruleValue = EditorText.blockValue(kindBeside(current, .horizontalRule), quotes: quotes)
        let rule: Int
        if kind.isRule {
            rule = current.content.location
        } else if isItem, current.content.length == 0 {
            storage.insert(NSAttributedString(string: "\n", attributes: [.yidhanBlock: blockValue(of: current)]), at: caret)
            storage.insert(NSAttributedString(string: EditorText.ruleString, attributes: [.yidhanBlock: ruleValue]), at: caret + 1)
            rule = caret + 1
            if let terminator = paragraph(at: rule).terminator {
                storage.addAttribute(.yidhanBlock, value: ruleValue, range: NSRange(location: terminator, length: 1))
            } else {
                lastBlock = kindBeside(current, .horizontalRule)
                lastQuotes = quotes
                lastAlign = nil
            }
        } else if current.content.length == 0 && !isMultilineCode(current) {
            storage.replaceCharacters(in: current.content, with: NSAttributedString(string: EditorText.ruleString, attributes: [.yidhanBlock: ruleValue]))
            setBlock(.horizontalRule, quotes: quotes, of: paragraph(at: current.content.location))
            rule = current.content.location
        } else if caret == current.content.location, !isItem {
            insertRule(before: current)
            rule = current.content.location
        } else {
            // In the middle the block splits; at its end the rule follows it. A code block
            // split in two gets a fresh number for its second half (`repairBlocks`).
            let atEnd = caret == NSMaxRange(current.content)
            let insertion = NSMutableAttributedString(string: "\n", attributes: [.yidhanBlock: blockValue(of: current)])
            insertion.append(NSAttributedString(string: EditorText.ruleString, attributes: [.yidhanBlock: ruleValue]))
            if !atEnd { insertion.append(NSAttributedString(string: "\n", attributes: [.yidhanBlock: ruleValue])) }
            storage.insert(insertion, at: caret)
            rule = caret + 1
            if let terminator = paragraph(at: rule).terminator {
                storage.addAttribute(.yidhanBlock, value: ruleValue, range: NSRange(location: terminator, length: 1))
            } else {
                lastBlock = kindBeside(current, .horizontalRule)
                lastQuotes = quotes
                lastAlign = nil
            }
            // The rest of an item's first paragraph stays in the item, after the rule.
            if isItem, !atEnd, let rest = next(paragraph(at: rule)) {
                setKind(kindBeside(current, .paragraph), of: rest)
            }
        }
        normalize(NSRange(location: current.content.location, length: rule - current.content.location + 1))
        repairNesting()
        let ruleParagraph = paragraph(at: rule)
        // The caret goes to the block after the rule when it is in the same quote and,
        // inside an item, in the same item.
        let ruleLevels = blockKind(of: ruleParagraph).itemLevels
        if let after = next(ruleParagraph), self.quotes(of: after).starts(with: quotes),
           ruleLevels.map({ levels in treePath(of: after).map { $0.depth > levels.count && $0.levels.starts(with: levels) } ?? false }) ?? true {
            return after.content.location
        }
        let fresh = insertEmptyParagraph(after: ruleParagraph)
        normalize(NSRange(location: fresh, length: 0))
        return fresh
    }

    // MARK: Input rules

    private static let quoteRule = try! NSRegularExpression(pattern: #"^\s*>\s$"#)
    private static let codeRule = try! NSRegularExpression(pattern: #"^(?:```|~~~)([a-z]+)?[\s\n]$"#)
    private static let horizontalRuleRule = try! NSRegularExpression(pattern: #"^(?:---|—-|___\s|\*\*\*\s)$"#)

    /// The block rule typing `text` over `selection` sets off, and the range it replaces
    /// once `text` is in; nil when none does. Not in a list item, a code block or a rule,
    /// not beside inline code (as no Tiptap input rule runs there), and never mid-line:
    /// each pattern starts at the start of the paragraph.
    public func blockInputRuleMatch(typing text: String, over selection: NSRange) -> (rule: BlockInputRule, range: NSRange)? {
        let typed = text as NSString
        guard typed.length > 0 else { return nil }
        let paragraph = self.paragraph(at: selection.location)
        let kind = blockKind(of: paragraph)
        // Inside an item past its first paragraph, as anywhere (171-4); in an item's
        // first paragraph only the rule, which goes after it, inside the item.
        let leaf = kind.isListItem ? .paragraph : kind.leafKind
        guard leaf == .paragraph || { if case .heading = leaf { return true } else { return false } }() else { return nil }
        let offset = selection.location - paragraph.content.location
        guard offset <= 64 else { return nil }
        if offset > 0, EditorText.marks(at: selection.location - 1, in: storage).contains(.code) { return nil }
        if offset == 0, paragraph.content.length > 0, EditorText.marks(at: selection.location, in: storage).contains(.code) { return nil }
        let before = string.substring(with: NSRange(location: paragraph.content.location, length: offset))
        guard !before.contains(EditorText.hardBreakString) else { return nil }
        let candidate = before + text
        let whole = NSRange(location: 0, length: (candidate as NSString).length)
        let rule: BlockInputRule
        if Self.quoteRule.firstMatch(in: candidate, range: whole) != nil {
            rule = .quote
        } else if Self.codeRule.firstMatch(in: candidate, range: whole) != nil {
            rule = .codeBlock
        } else if Self.horizontalRuleRule.firstMatch(in: candidate, range: whole) != nil {
            rule = .horizontalRule
        } else {
            return nil
        }
        if kind.isListItem, rule != .horizontalRule { return nil }
        return (rule, NSRange(location: paragraph.content.location, length: offset + typed.length))
    }

    /// Runs a block rule whose matched text (`range`) is in the note: the text goes, and
    /// the paragraph becomes the block. Returns the caret, at the start of the paragraph.
    func applyBlockInputRule(_ rule: BlockInputRule, range: NSRange) -> Int {
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.deleteCharacters(in: range)
        let current = paragraph(at: range.location)
        let quotes = self.quotes(of: current)
        switch rule {
        case .quote:
            // A quote right before joins it, as `wrappingInputRule` joins the wrapper.
            var number = newListNumber()
            if let before = previous(current) {
                let beforeQuotes = self.quotes(of: before)
                if beforeQuotes.count > quotes.count, beforeQuotes.starts(with: quotes) { number = beforeQuotes[quotes.count] }
            }
            setBlock(blockKind(of: current), quotes: quotes + [number], of: current)
            normalize(NSRange(location: current.content.location, length: 0))
            repairNesting()
            pending = nil
            return current.content.location
        case .codeBlock:
            setBlock(.codeBlock(newListNumber()), quotes: quotes, of: current)
            settleCode(in: current)
            normalize(NSRange(location: current.content.location, length: 0))
            repairNesting()
            pending = nil
            return current.content.location
        case .horizontalRule:
            if blockKind(of: current).isListItem {
                // After the item's first paragraph, inside the item (171-4).
                return insertHorizontalRule(at: NSRange(location: current.content.location, length: 0)) ?? current.content.location
            }
            let caret = insertRule(before: current)
            normalize(NSRange(location: current.content.location, length: 2))
            repairNesting()
            pending = nil
            return caret
        }
    }

    // MARK: Repair

    /// Keeps quotes and code blocks whole after an edit: a quote or code block whose run
    /// an edit broke in two gets a fresh number for its second half, so the halves stay
    /// two blocks if they meet again, as they do on the web. Code lines lose any mark. A
    /// rule paragraph holding anything but its rule becomes a paragraph. Running it twice
    /// changes nothing. `repairNesting` runs it first.
    func repairBlocks() {
        var openOriginal: [Int] = []
        var openRepaired: [Int] = []
        var seenQuotes: Set<Int> = []
        var code: (original: Int, repaired: Int, quotes: [Int])?
        var seenCode: Set<Int> = []
        var paragraph: EditorParagraph? = self.paragraph(at: 0)
        while let current = paragraph {
            let kind = blockKind(of: current)
            let original = quotes(of: current)
            var shared = 0
            while shared < original.count, shared < openOriginal.count, openOriginal[shared] == original[shared] { shared += 1 }
            var repaired = Array(openRepaired.prefix(shared))
            for number in original[shared...] {
                if seenQuotes.contains(number) {
                    repaired.append(newListNumber())
                } else {
                    repaired.append(number)
                }
                seenQuotes.insert(repaired[repaired.count - 1])
                seenQuotes.insert(number)
            }
            openOriginal = original
            openRepaired = repaired
            var repairedKind = kind
            if let number = kind.codeNumber {
                if let open = code, open.original == number, open.quotes == repaired {
                    repairedKind = kind.withLeaf(.codeBlock(open.repaired))
                } else {
                    let fresh = seenCode.contains(number) ? newListNumber() : number
                    seenCode.insert(number)
                    seenCode.insert(fresh)
                    code = (number, fresh, repaired)
                    repairedKind = kind.withLeaf(.codeBlock(fresh))
                }
                if current.content.length > 0, hasMarks(in: current.content) { EditorText.setMarks([], range: current.content, in: storage) }
            } else {
                code = nil
            }
            if kind.isRule, string.substring(with: current.content) != EditorText.ruleString {
                repairedKind = kind.withLeaf(.paragraph)
            }
            if repairedKind != kind || repaired != original {
                setBlock(repairedKind, quotes: repaired, of: current)
            }
            if kind.isRule, !repairedKind.isRule { removeRuleCharacters(in: current) }
            paragraph = next(self.paragraph(at: current.content.location))
        }
    }

    /// Whether any character in the range has a mark or a link.
    func hasMarks(in range: NSRange) -> Bool {
        var found = false
        for key in [NSAttributedString.Key.yidhanMarks, .yidhanLink] {
            storage.enumerateAttribute(key, in: range, options: []) { value, _, stop in
                if let number = value as? NSNumber, number.uint8Value == 0 { return }
                if value != nil { found = true; stop.pointee = true }
            }
        }
        return found
    }

    /// Strips U+FFFC from a paragraph that is no longer a rule.
    private func removeRuleCharacters(in paragraph: EditorParagraph) {
        let string = self.string
        var index = NSMaxRange(paragraph.content) - 1
        while index >= paragraph.content.location {
            if string.character(at: index) == EditorText.ruleCharacter {
                storage.deleteCharacters(in: NSRange(location: index, length: 1))
            }
            index -= 1
        }
    }
}
