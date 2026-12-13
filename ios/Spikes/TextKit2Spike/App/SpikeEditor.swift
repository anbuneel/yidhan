import SpikeModel
import UIKit

/// A UITextView that is built on TextKit 2 and stays there: nothing here touches
/// `layoutManager`, which would drop it to TextKit 1.
final class SpikeTextView: UITextView {
    weak var editor: SpikeEditor?

    init() {
        let contentStorage = NSTextContentStorage()
        let layoutManager = NSTextLayoutManager()
        contentStorage.addTextLayoutManager(layoutManager)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layoutManager.textContainer = container
        super.init(frame: .zero, textContainer: container)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var keyCommands: [UIKeyCommand]? {
        let shiftTab = UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(handleShiftTab))
        shiftTab.wantsPriorityOverSystemBehavior = true
        let shiftReturn = UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(handleShiftReturn))
        shiftReturn.wantsPriorityOverSystemBehavior = true
        let bold = UIKeyCommand(input: "b", modifierFlags: .command, action: #selector(handleBold))
        let italic = UIKeyCommand(input: "i", modifierFlags: .command, action: #selector(handleItalic))
        return [shiftTab, shiftReturn, bold, italic] + (super.keyCommands ?? [])
    }

    @objc func handleShiftTab() { editor?.shiftTab() }
    @objc func handleShiftReturn() { editor?.insertHardBreak() }
    @objc func handleBold() { editor?.toggleMark(.spikeBold) }
    @objc func handleItalic() { editor?.toggleMark(.spikeItalic) }

    override func deleteBackward() {
        // At the very start there is nothing to delete, so UIKit never asks the delegate.
        if selectedRange == NSRange(location: 0, length: 0), editor?.backspaceAtDocumentStart() == true { return }
        super.deleteBackward()
    }
}

/// The spike's editing logic. Semantic attributes (`.spikeBlock` and friends) are the
/// truth; the storage delegate derives fonts, colours and NSTextList paragraph styles
/// from them on every edit. List editing is written by hand: TextKit has none.
@MainActor
final class SpikeEditor: NSObject {
    let textView = SpikeTextView()
    private(set) var originalHTML = ""
    private(set) var emptyForm: AttributedBridge.EmptyForm = .oneEmptyParagraph
    private(set) var notEditableReason: String?
    var onChange: (() -> Void)?

    /// Experiment switch: re-touch every paragraph of an edited list so TextKit 2 redraws
    /// its markers. Tests turn it off to see whether renumbering goes stale without it.
    var refreshWholeList = true

    private var textLists: [Int: NSTextList] = [:]
    private var nextListID = 1
    private var pendingMarks: [NSAttributedString.Key: Bool] = [:]

    var storage: NSTextStorage { textView.textStorage }
    var string: NSString { storage.string as NSString }

    override init() {
        super.init()
        textView.editor = self
        textView.delegate = self
        storage.delegate = self
        textView.backgroundColor = Styling.uiColor(.clear)
        textView.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 32, right: 12)
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.accessibilityIdentifier = "editor"
    }

    // MARK: Load and read back

    func load(html: String) {
        originalHTML = html
        textLists = [:]
        switch RoundTrip.check(html) {
        case let .editable(doc):
            notEditableReason = nil
            emptyForm = AttributedBridge.emptyForm(of: doc)
            let attributed = AttributedBridge.attributedString(from: doc)
            var maxID = 0
            attributed.enumerateAttribute(.spikeListID, in: NSRange(location: 0, length: attributed.length)) { v, _, _ in
                maxID = max(maxID, v as? Int ?? 0)
            }
            nextListID = maxID + 1
            storage.setAttributedString(attributed)
            textView.isEditable = true
        case let .notEditable(reason):
            notEditableReason = reason
            storage.setAttributedString(NSAttributedString(string: html, attributes: [
                .font: UIFont.monospacedSystemFont(ofSize: 14, weight: .regular),
                .foregroundColor: Styling.bodyColor,
            ]))
            textView.isEditable = false
        }
        textView.selectedRange = NSRange(location: 0, length: 0)
        textView.undoManager?.removeAllActions()
        updateTypingAttributes()
        onChange?()
    }

    var document: SpikeDocument {
        AttributedBridge.document(from: storage, emptyForm: emptyForm)
    }

    var currentHTML: String {
        notEditableReason == nil ? StoredHTMLSerializer.serialize(document) : originalHTML
    }

    /// Byte comparison, never String equality.
    var isChanged: Bool {
        Array(currentHTML.utf8) != Array(originalHTML.utf8)
    }

    var usesTextKit2: Bool { textView.textLayoutManager != nil }

    // MARK: Paragraph helpers

    struct Paragraph {
        var content: NSRange
        /// Index of the "\n" that ends it; nil for the last paragraph.
        var terminator: Int?
        var full: NSRange { NSRange(location: content.location, length: content.length + (terminator == nil ? 0 : 1)) }
    }

    func paragraph(at location: Int) -> Paragraph {
        let s = string
        let loc = min(max(location, 0), s.length)
        let before = s.range(of: "\n", options: .backwards, range: NSRange(location: 0, length: loc))
        let start = before.location == NSNotFound ? 0 : before.location + 1
        let after = s.range(of: "\n", range: NSRange(location: loc, length: s.length - loc))
        if after.location == NSNotFound {
            return Paragraph(content: NSRange(location: start, length: s.length - start), terminator: nil)
        }
        return Paragraph(content: NSRange(location: start, length: after.location - start), terminator: after.location)
    }

    func paragraphs(in range: NSRange) -> [Paragraph] {
        var out: [Paragraph] = []
        var loc = range.location
        repeat {
            let p = paragraph(at: loc)
            out.append(p)
            guard let t = p.terminator else { break }
            loc = t + 1
        } while loc <= NSMaxRange(range) && loc <= string.length
        return out
    }

    /// Block attributes of a paragraph: from its terminator, else its first character.
    func blockAttributes(of p: Paragraph) -> (block: String, listID: Int?) {
        let index = p.terminator ?? (p.content.length > 0 ? p.content.location : nil)
        guard let index else {
            // An empty last paragraph: whatever the caret will type with.
            let block = textView.typingAttributes[.spikeBlock] as? String ?? "p"
            return (block, textView.typingAttributes[.spikeListID] as? Int)
        }
        let block = storage.attribute(.spikeBlock, at: index, effectiveRange: nil) as? String ?? "p"
        let id = storage.attribute(.spikeListID, at: index, effectiveRange: nil) as? Int
        return (block, isList(block) ? id : nil)
    }

    func isList(_ block: String) -> Bool { block == "ul" || block == "ol" }

    func blockAttributeDictionary(block: String, listID: Int?) -> [NSAttributedString.Key: Any] {
        var attrs: [NSAttributedString.Key: Any] = [.spikeBlock: block]
        if isList(block), let listID { attrs[.spikeListID] = listID }
        return attrs
    }

    private func newListID() -> Int {
        defer { nextListID += 1 }
        return nextListID
    }

    private func textList(for id: Int, block: String) -> NSTextList {
        if let list = textLists[id], list.isOrdered == (block == "ol") { return list }
        let list = NSTextList(markerFormat: block == "ol" ? NSTextList.MarkerFormat("{decimal}.") : .disc, options: [], startingItemNumber: 1)
        textLists[id] = list
        return list
    }

    // MARK: Styling, on every edit

    /// Called from the storage delegate. Makes each touched paragraph uniform and derives
    /// its visual attributes.
    fileprivate func normalize(_ editedRange: NSRange) {
        guard notEditableReason == nil else { return }
        var range = editedRange
        if refreshWholeList { range = expandToLists(range) }
        for p in paragraphs(in: range) {
            let (block, listID) = blockAttributes(of: p)
            let list = isList(block) ? textList(for: listID ?? 0, block: block) : nil
            let style = Styling.paragraphStyle(block: block, textList: list)
            let full = p.full
            guard full.length > 0 else { continue }
            storage.removeAttribute(.spikeListID, range: full)
            storage.addAttributes(blockAttributeDictionary(block: block, listID: listID), range: full)
            storage.addAttributes([.paragraphStyle: style, .foregroundColor: Styling.color(block: block)], range: full)
            if let t = p.terminator {
                storage.removeAttribute(.spikeBold, range: NSRange(location: t, length: 1))
                storage.removeAttribute(.spikeItalic, range: NSRange(location: t, length: 1))
            }
            storage.enumerateAttributes(in: full) { attrs, run, _ in
                let font = Styling.font(block: block, bold: attrs[.spikeBold] as? Bool == true, italic: attrs[.spikeItalic] as? Bool == true)
                storage.addAttribute(.font, value: font, range: run)
            }
        }
    }

    private func expandToLists(_ range: NSRange) -> NSRange {
        var lo = paragraph(at: range.location)
        var hi = paragraph(at: NSMaxRange(range))
        if isList(blockAttributes(of: lo).block) || (lo.content.location > 0 && isList(blockAttributes(of: paragraph(at: lo.content.location - 1)).block)) {
            while lo.content.location > 0 {
                let prev = paragraph(at: lo.content.location - 1)
                guard isList(blockAttributes(of: prev).block) else { break }
                lo = prev
            }
        }
        while let t = hi.terminator {
            let next = paragraph(at: t + 1)
            guard isList(blockAttributes(of: next).block) || isList(blockAttributes(of: hi).block) else { break }
            hi = next
            if !isList(blockAttributes(of: next).block) { break }
        }
        return NSRange(location: lo.content.location, length: NSMaxRange(hi.full) - lo.content.location)
    }

    /// Typing attributes follow the paragraph the caret is in, not the character before
    /// it (which, at a paragraph start, belongs to the previous paragraph).
    func updateTypingAttributes() {
        guard notEditableReason == nil else { return }
        let sel = textView.selectedRange
        let p = paragraph(at: sel.location)
        var (block, listID) = (p.terminator == nil && p.content.length == 0) ? ("p", nil) : blockAttributes(of: p)
        if p.terminator == nil && p.content.length == 0, let pending = pendingBlock {
            (block, listID) = pending
        }
        var attrs = blockAttributeDictionary(block: block, listID: listID)
        var bold = false, italic = false
        if sel.location > p.content.location {
            bold = storage.attribute(.spikeBold, at: sel.location - 1, effectiveRange: nil) as? Bool == true
            italic = storage.attribute(.spikeItalic, at: sel.location - 1, effectiveRange: nil) as? Bool == true
        }
        if let b = pendingMarks[.spikeBold] { bold = b }
        if let i = pendingMarks[.spikeItalic] { italic = i }
        if bold { attrs[.spikeBold] = true }
        if italic { attrs[.spikeItalic] = true }
        let list = isList(block) ? textList(for: listID ?? 0, block: block) : nil
        attrs[.font] = Styling.font(block: block, bold: bold, italic: italic)
        attrs[.paragraphStyle] = Styling.paragraphStyle(block: block, textList: list)
        attrs[.foregroundColor] = Styling.color(block: block)
        textView.typingAttributes = attrs
    }

    /// Block for an empty last paragraph, which has no character to hold it.
    private var pendingBlock: (String, Int?)?

    // MARK: Structural edits, with snapshot undo

    private struct Snapshot: @unchecked Sendable {
        let text: NSAttributedString
        let selection: NSRange
        let pendingBlock: (String, Int?)?
    }

    private func snapshot() -> Snapshot {
        Snapshot(text: NSAttributedString(attributedString: storage), selection: textView.selectedRange, pendingBlock: pendingBlock)
    }

    private func restore(_ s: Snapshot) {
        storage.setAttributedString(s.text)
        pendingBlock = s.pendingBlock
        textView.selectedRange = s.selection
        updateTypingAttributes()
        onChange?()
    }

    private func registerUndo(_ s: Snapshot, name: String) {
        guard let undo = textView.undoManager else { return }
        undo.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                let redo = target.snapshot()
                target.restore(s)
                target.registerUndo(redo, name: name)
            }
        }
        undo.setActionName(name)
    }

    private func structural(_ name: String, _ body: () -> Void) {
        let before = snapshot()
        storage.beginEditing()
        body()
        enforceTrailingParagraph()
        storage.endEditing()
        registerUndo(before, name: name)
        updateTypingAttributes()
        scrollCaretIntoView()
        onChange?()
    }

    /// Workaround for TextKit 2's estimated layout. On a long document UITextView's
    /// `contentSize` is an estimate that lags real layout until the next run-loop turn
    /// (observed: 7229 pt estimated, 8849 pt real), and `scrollRangeToVisible` /
    /// `scrollRectToVisible` will not scroll past it, so they stop short. Lay out up to
    /// the caret, then set `contentOffset` directly; the content size catches up after.
    var layoutFromDocumentStart = true
    private(set) var lastLayoutMilliseconds: Double = 0

    func scrollCaretIntoView() {
        guard let tlm = textView.textLayoutManager, let tcm = tlm.textContentManager,
              let range = textView.selectedTextRange else { return }
        let docStart = tcm.documentRange.location
        let caret = tcm.location(docStart, offsetBy: textView.selectedRange.location)
        if layoutFromDocumentStart {
            // Laying out start..caret, or enumerating fragments with .ensuresLayout, still
            // left the caret at an estimated y that moved ~800 pt on the next pass (observed
            // on iOS 27.2). Only a whole-document layout gave a y that stayed put.
            let started = CFAbsoluteTimeGetCurrent()
            tlm.ensureLayout(for: tlm.documentRange)
            lastLayoutMilliseconds = (CFAbsoluteTimeGetCurrent() - started) * 1000
        } else if let caret, let r = NSTextRange(location: caret, end: caret) {
            tlm.ensureLayout(for: r)
        }
        textView.layoutIfNeeded()
        let rect = textView.caretRect(for: range.end)
        guard rect.origin.y.isFinite else { return }
        let margin: CGFloat = 12
        let inset = textView.adjustedContentInset
        let top = textView.contentOffset.y + inset.top
        let bottom = textView.contentOffset.y + textView.bounds.height - inset.bottom
        var y = textView.contentOffset.y
        if rect.maxY + margin > bottom {
            y = rect.maxY + margin - textView.bounds.height + inset.bottom
        } else if rect.minY - margin < top {
            y = rect.minY - margin - inset.top
        } else {
            return
        }
        textView.setContentOffset(CGPoint(x: textView.contentOffset.x, y: max(-inset.top, y)), animated: false)
    }

    /// StarterKit's TrailingNode: after an edit, a document never ends in a list or a
    /// heading. It also gives an empty last list item a "\n" to hold its list attributes,
    /// so TextKit 2 has a real paragraph to draw its marker on. Never run on load: an
    /// unedited note must keep its bytes.
    private func enforceTrailingParagraph() {
        guard notEditableReason == nil else { return }
        let last = paragraph(at: string.length)
        let attrs: (String, Int?)
        if last.content.length == 0 {
            guard let pending = pendingBlock, pending.0 != "p" else { return }
            attrs = pending
            pendingBlock = nil
        } else {
            attrs = blockAttributes(of: last)
            guard attrs.0 != "p" else { return }
        }
        let sel = textView.selectedRange
        storage.replaceCharacters(
            in: NSRange(location: string.length, length: 0),
            with: NSAttributedString(string: "\n", attributes: blockAttributeDictionary(block: attrs.0, listID: attrs.1))
        )
        textView.selectedRange = sel
    }

    fileprivate func afterTyping() {
        storage.beginEditing()
        enforceTrailingParagraph()
        storage.endEditing()
        pendingBlock = nil
    }

    /// Set the block of one paragraph. A list split by this gets a new id for its tail.
    private func setBlock(_ p: Paragraph, block: String, listID: Int?) {
        let old = blockAttributes(of: p)
        if p.full.length == 0 {
            pendingBlock = (block, listID)
        } else {
            storage.addAttributes(blockAttributeDictionary(block: block, listID: listID), range: p.full)
            if !isList(block) { storage.removeAttribute(.spikeListID, range: p.full) }
        }
        if isList(old.block), old.listID != listID, let oldID = old.listID {
            splitListTail(after: p, oldID: oldID)
        }
    }

    private func splitListTail(after p: Paragraph, oldID: Int) {
        guard var t = p.terminator else { return }
        var tailID: Int?
        while t + 1 <= string.length {
            let next = paragraph(at: t + 1)
            let attrs = blockAttributes(of: next)
            guard isList(attrs.block), attrs.listID == oldID, next.full.length > 0 else { break }
            if tailID == nil { tailID = newListID() }
            storage.addAttribute(.spikeListID, value: tailID!, range: next.full)
            guard let nt = next.terminator else { break }
            t = nt
        }
    }

    func handleReturn(in range: NSRange) {
        structural("Return") {
            if range.length > 0 { replace(range, with: "") }
            let loc = range.location
            let p = paragraph(at: loc)
            let (block, listID) = blockAttributes(of: p)
            if isList(block) && p.content.length == 0 {
                // Return on an empty item leaves the list.
                setBlock(p, block: "p", listID: nil)
                return
            }
            let attrs = blockAttributeDictionary(block: block, listID: listID)
            storage.replaceCharacters(in: NSRange(location: loc, length: 0), with: NSAttributedString(string: "\n", attributes: attrs))
            let atEnd = loc == NSMaxRange(p.content)
            if block.hasPrefix("h") && atEnd {
                // Return at the end of a heading starts a paragraph, as ProseMirror does.
                let second = paragraph(at: loc + 1)
                setBlock(second, block: "p", listID: nil)
            } else if paragraph(at: loc + 1).full.length == 0 {
                pendingBlock = (block, listID)
            }
            textView.selectedRange = NSRange(location: loc + 1, length: 0)
        }
    }

    func insertHardBreak() {
        guard notEditableReason == nil else { return }
        let range = textView.selectedRange
        structural("Line Break") {
            var attrs = textView.typingAttributes
            attrs[.paragraphStyle] = nil
            replace(range, with: "\u{2028}", attributes: attrs)
            textView.selectedRange = NSRange(location: range.location + 1, length: 0)
        }
    }

    /// Backspace with a caret at the start of a paragraph.
    func backspaceAtParagraphStart(_ p: Paragraph) {
        structural("Delete") {
            let (block, _) = blockAttributes(of: p)
            if isList(block) {
                setBlock(p, block: "p", listID: nil)
                return
            }
            // Join into the previous paragraph, which keeps its block.
            let prev = paragraph(at: p.content.location - 1)
            let (prevBlock, prevID) = blockAttributes(of: prev)
            let joinAt = p.content.location - 1
            storage.replaceCharacters(in: NSRange(location: joinAt, length: 1), with: "")
            let merged = paragraph(at: joinAt)
            if merged.full.length > 0 {
                storage.addAttributes(blockAttributeDictionary(block: prevBlock, listID: prevID), range: merged.full)
                if !isList(prevBlock) { storage.removeAttribute(.spikeListID, range: merged.full) }
            } else {
                pendingBlock = (prevBlock, prevID)
            }
            textView.selectedRange = NSRange(location: joinAt, length: 0)
        }
    }

    func backspaceAtDocumentStart() -> Bool {
        guard notEditableReason == nil else { return false }
        let p = paragraph(at: 0)
        let block = blockAttributes(of: p).block
        guard block != "p" else { return false }
        structural("Delete") { setBlock(p, block: "p", listID: nil) }
        return true
    }

    func shiftTab() {
        guard notEditableReason == nil else { return }
        let p = paragraph(at: textView.selectedRange.location)
        guard isList(blockAttributes(of: p).block) else { return }
        structural("Outdent") { setBlock(p, block: "p", listID: nil) }
    }

    /// Toolbar: set the block of every paragraph in the selection.
    func setBlockType(_ block: String) {
        guard notEditableReason == nil else { return }
        let sel = textView.selectedRange
        structural("Format") {
            var listID: Int?
            if isList(block) {
                let first = paragraph(at: sel.location)
                if first.content.location > 0 {
                    let prev = blockAttributes(of: paragraph(at: first.content.location - 1))
                    if prev.block == block { listID = prev.listID }
                }
                if listID == nil { listID = newListID() }
            }
            for p in paragraphs(in: sel) { setBlock(p, block: block, listID: listID) }
            textView.selectedRange = sel
        }
    }

    func toggleMark(_ key: NSAttributedString.Key) {
        guard notEditableReason == nil else { return }
        let sel = textView.selectedRange
        if sel.length == 0 {
            let current = textView.typingAttributes[key] as? Bool == true
            pendingMarks[key] = !current
            updateTypingAttributes()
            return
        }
        var all = true
        storage.enumerateAttribute(key, in: sel) { v, _, stop in
            if v as? Bool != true { all = false; stop.pointee = true }
        }
        structural(key == .spikeBold ? "Bold" : "Italic") {
            if all {
                storage.removeAttribute(key, range: sel)
            } else {
                storage.addAttribute(key, value: true, range: sel)
            }
            textView.selectedRange = sel
        }
    }

    /// Replace text; a replacement that removes paragraph breaks keeps the block of the
    /// paragraph where it starts, as ProseMirror does.
    private func replace(_ range: NSRange, with text: String, attributes: [NSAttributedString.Key: Any]? = nil) {
        let first = paragraph(at: range.location)
        let (block, listID) = blockAttributes(of: first)
        let crossesParagraphs = string.substring(with: range).contains("\n")
        storage.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: attributes ?? textView.typingAttributes))
        if crossesParagraphs {
            let merged = paragraph(at: range.location)
            if merged.full.length > 0 {
                storage.removeAttribute(.spikeListID, range: merged.full)
                storage.addAttributes(blockAttributeDictionary(block: block, listID: listID), range: merged.full)
            }
        }
    }

    fileprivate func replaceAcrossParagraphs(_ range: NSRange, with text: String) {
        structural("Typing") {
            replace(range, with: text)
            textView.selectedRange = NSRange(location: range.location + (text as NSString).length, length: 0)
        }
    }
}

// MARK: - Delegates

extension SpikeEditor: UITextViewDelegate {
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        guard notEditableReason == nil else { return false }
        if text == "\n" {
            handleReturn(in: range)
            return false
        }
        if text == "\t" {
            // Tab would nest a list, which v1 does not edit; a tab character would be
            // collapsed by ProseMirror. So Tab does nothing.
            return false
        }
        if text.isEmpty, range.length == 1, string.character(at: range.location) == 0x0A,
           textView.selectedRange.length == 0, textView.selectedRange.location == range.location + 1 {
            backspaceAtParagraphStart(paragraph(at: range.location + 1))
            return false
        }
        if text.contains("\n") || text.contains("\r") || text.contains("\u{2029}") {
            // Paste and dictation are 167-5. Keep the spike honest: refuse.
            return false
        }
        if range.length > 0, string.substring(with: range).contains("\n") {
            replaceAcrossParagraphs(range, with: text)
            return false
        }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        afterTyping()
        onChange?()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        pendingMarks = [:]
        updateTypingAttributes()
        onChange?()
    }
}

extension SpikeEditor: @preconcurrency NSTextStorageDelegate {
    func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorage.EditActions, range editedRange: NSRange, changeInLength delta: Int) {
        guard notEditableReason == nil else { return }
        normalize(editedRange)
    }
}
