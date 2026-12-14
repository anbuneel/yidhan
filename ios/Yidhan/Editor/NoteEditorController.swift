import Observation
import SwiftUI
import UIKit
import YidhanCore

/// A `UITextView` that is built on TextKit 2 and stays there: nothing here touches
/// `layoutManager`, which would drop it to TextKit 1.
final class NoteTextView: UITextView {
    weak var controller: NoteEditorController?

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
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The editor's own undo stack. UIKit clears its built-in one whenever the storage
    /// changes outside its typing (a Return or a hard break made by the editor), which
    /// left only the newest edit undoable. With this one, every edit, typing included,
    /// is undone by the controller's snapshots, and nothing else clears it.
    let editorUndoManager = UndoManager()
    override var undoManager: UndoManager? { editorUndoManager }

    override var keyCommands: [UIKeyCommand]? {
        let hardBreak = UIKeyCommand(title: "Line Break", action: #selector(insertLineBreak), input: "\r", modifierFlags: .shift)
        hardBreak.wantsPriorityOverSystemBehavior = true
        let bold = UIKeyCommand(title: "Bold", action: #selector(toggleBoldface(_:)), input: "b", modifierFlags: .command)
        let italic = UIKeyCommand(title: "Italic", action: #selector(toggleItalics(_:)), input: "i", modifierFlags: .command)
        return [hardBreak, bold, italic] + (super.keyCommands ?? [])
    }

    @objc func insertLineBreak() { controller?.insertHardBreak() }

    // The system's bold and italic actions would set font traits directly, which the
    // model never reads. They go through the editor instead.
    override func toggleBoldface(_ sender: Any?) { controller?.toggleMark(.bold) }
    override func toggleItalics(_ sender: Any?) { controller?.toggleMark(.italic) }
    override func toggleUnderline(_ sender: Any?) {}

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(toggleUnderline(_:)) { return false }
        if action == #selector(toggleBoldface(_:)) || action == #selector(toggleItalics(_:)) { return isEditable }
        return super.canPerformAction(action, withSender: sender)
    }
}

/// The editor for one note: the text view, its delegates, undo for the editor's own
/// edits, and the state the toolbar shows. The rules live in `YidhanCore`
/// (`EditorEngine`, `EditorSession`); this class connects them to UIKit.
///
/// It takes an `EditableNote`, which only `FidelityGate.open` makes, so a read-only note
/// cannot be opened here.
@MainActor
@Observable
final class NoteEditorController: NSObject {
    @ObservationIgnored let textView = NoteTextView()
    @ObservationIgnored let session: EditorSession
    @ObservationIgnored var engine: EditorEngine { session.engine }

    /// The block the caret is in, for the toolbar.
    private(set) var currentBlock: EditorBlockKind = .paragraph
    /// Marks the toolbar shows as on: what the next typed text takes at a caret, or the
    /// marks every character of a selection has.
    private(set) var activeMarks: EditableMarks = []
    private(set) var canUndo = false
    private(set) var canRedo = false
    /// Goes up on every change to the note's content, committed or not.
    private(set) var revision = 0

    /// Called after each committed change: never for a caret move, a selection, a mark
    /// chosen with nothing typed, or text an input method has not committed yet. 167-6
    /// starts autosave from here.
    @ObservationIgnored var onEdit: (() -> Void)?

    /// Milliseconds the last whole-document layout took, for the debug screen.
    @ObservationIgnored private(set) var lastLayoutMilliseconds: Double = 0

    @ObservationIgnored private var textLists: [String: NSTextList] = [:]
    @ObservationIgnored private var adjustingSelection = false
    /// A run of typing is one undo step, as in UIKit: it ends when the caret moves for
    /// another reason or the editor makes an edit of its own.
    @ObservationIgnored private var typingRunOpen = false
    /// True from `shouldChangeTextIn` to `textViewDidChange`, so selection changes that
    /// typing causes do not end the run.
    @ObservationIgnored private var inTextChange = false

    init(note: EditableNote) {
        session = EditorSession(note: note, storage: textView.textStorage)
        super.init()
        textView.controller = self
        textView.delegate = self
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: 24, left: 20, bottom: 24, right: 20)
        textView.textContainer.lineFragmentPadding = 0
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.allowsEditingTextAttributes = false
        textView.accessibilityIdentifier = "note-editor"
        textView.accessibilityLabel = "Note"
        textView.tintColor = EditorStyle.uiColor(Theme.accent)
        restyleAll()
        textView.textStorage.delegate = self
        textView.selectedRange = NSRange(location: 0, length: 0)
        updateTypingAttributes()
        refreshState()
        textView.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: NoteTextView, _) in
            view.controller?.restyleAll()
            view.controller?.updateTypingAttributes()
        }
    }

    /// True while the view is on TextKit 2. Checked by the debug self-check.
    var usesTextKit2: Bool { textView.textLayoutManager != nil }

    var style: EditorStyle { EditorStyle(traits: textView.traitCollection) }

    // MARK: Commands (toolbar and keys)

    func setBlock(_ kind: EditorBlockKind) {
        perform("Format") {
            let selection = textView.selectedRange
            return engine.setTextBlock(kind, for: selection) ? selection : nil
        }
    }

    func toggleMark(_ mark: EditableMarks) {
        let selection = textView.selectedRange
        if selection.length == 0 {
            // Changes only what the next typed text takes. The note is not touched.
            engine.toggleMark(mark, at: selection)
            updateTypingAttributes()
            refreshState()
            return
        }
        perform(mark == .bold ? "Bold" : "Italic") {
            engine.toggleMark(mark, at: selection)
            return selection
        }
    }

    func insertHardBreak() {
        perform("Line Break") {
            let caret = engine.insertHardBreak(replacing: textView.selectedRange)
            return NSRange(location: caret, length: 0)
        }
    }

    func undo() { textView.undoManager?.undo(); refreshState() }
    func redo() { textView.undoManager?.redo(); refreshState() }

    /// Puts the caret at the end of the note, focused, and scrolls to it.
    func placeCaretAtEnd() {
        textView.becomeFirstResponder()
        setSelection(NSRange(location: engine.string.length, length: 0))
        scrollCaretIntoView()
    }

    // MARK: Edits made here, with snapshot undo

    /// Runs an edit through the engine. `body` returns the selection to set after it,
    /// or nil when it changed nothing. Composition is committed first, so marked text
    /// never ends up inside an edit made here.
    private func perform(_ name: String, _ body: () -> NSRange?) {
        if textView.markedTextRange != nil { textView.unmarkText() }
        typingRunOpen = false
        let before = engine.snapshot()
        let beforeSelection = textView.selectedRange
        guard let selection = body() else { return }
        registerUndo(before, selection: beforeSelection, name: name)
        setSelection(selection)
        contentChanged()
        updateTypingAttributes()
        scrollCaretIntoView()
    }

    private func registerUndo(_ snapshot: EditorEngine.Snapshot, selection: NSRange, name: String) {
        guard let undoManager = textView.undoManager else { return }
        undoManager.registerUndo(withTarget: self) { target in
            MainActor.assumeIsolated {
                target.typingRunOpen = false
                let redo = target.engine.snapshot()
                let redoSelection = target.textView.selectedRange
                target.engine.restore(snapshot)
                target.registerUndo(redo, selection: redoSelection, name: name)
                target.setSelection(selection)
                target.contentChanged()
                target.updateTypingAttributes()
            }
        }
        undoManager.setActionName(name)
    }

    /// Sets the selection, snapped out of any grapheme (167-1 RESULTS.md, finding 2).
    func setSelection(_ range: NSRange) {
        let aligned = EditorText.graphemeAligned(range, in: engine.string)
        adjustingSelection = true
        textView.selectedRange = aligned
        adjustingSelection = false
        engine.clearPendingMarks(unlessAt: aligned.location)
        updateTypingAttributes()
        refreshState()
    }

    // MARK: Change tracking

    private func contentChanged() {
        session.markedRange = markedRange()
        session.contentDidChange()
        revision += 1
        if session.markedRange == nil { onEdit?() }
        refreshState()
    }

    private func markedRange() -> NSRange? {
        guard let marked = textView.markedTextRange else { return nil }
        let start = textView.offset(from: textView.beginningOfDocument, to: marked.start)
        let end = textView.offset(from: textView.beginningOfDocument, to: marked.end)
        return NSRange(location: start, length: end - start)
    }

    private func refreshState() {
        let selection = textView.selectedRange
        let state = engine.typingState(at: selection)
        currentBlock = state.block
        if selection.length == 0 {
            activeMarks = state.marks
        } else {
            var marks: EditableMarks = []
            for mark in [EditableMarks.bold, .italic] where engine.rangeHasMark(mark, in: selection) {
                marks.insert(mark)
            }
            activeMarks = marks
        }
        canUndo = textView.undoManager?.canUndo ?? false
        canRedo = textView.undoManager?.canRedo ?? false
    }

    // MARK: Styling

    func updateTypingAttributes() {
        guard textView.markedTextRange == nil else { return }
        let selection = textView.selectedRange
        let state = engine.typingState(at: selection)
        let paragraph = engine.paragraph(at: selection.location)
        let previous = paragraph.content.location > 0 ? engine.blockKind(of: engine.paragraph(at: paragraph.content.location - 1)) : nil
        var attributes = engine.typingAttributes(at: selection)
        let style = self.style
        attributes[.font] = style.font(for: state.block, marks: state.marks)
        attributes[.foregroundColor] = style.color(for: state.block)
        attributes[.paragraphStyle] = style.paragraphStyle(
            for: state.block,
            after: previous,
            textList: textList(for: state.block),
            listIndent: style.listIndent(kind: state.block, itemCount: 1),
            markerWidth: style.markerWidth(kind: state.block, itemCount: 1)
        )
        textView.typingAttributes = attributes
    }

    func restyleAll() {
        let storage = textView.textStorage
        storage.beginEditing()
        restyle(NSRange(location: 0, length: storage.length))
        storage.endEditing()
    }

    private func textList(for kind: EditorBlockKind) -> NSTextList? {
        switch kind {
        case .bulletItem, .orderedItem:
            if let list = textLists[kind.attributeValue] { return list }
            let format: NSTextList.MarkerFormat = if case .orderedItem = kind { NSTextList.MarkerFormat("{decimal}.") } else { .disc }
            let list = NSTextList(markerFormat: format, options: 0)
            textLists[kind.attributeValue] = list
            return list
        case .paragraph, .heading:
            return nil
        }
    }

    /// Derives fonts, colours and paragraph styles for the paragraphs a range touches,
    /// the paragraph after them (its gap depends on the one before), and every item of
    /// any list they are in (a list's marker width depends on its length).
    private func restyle(_ range: NSRange) {
        let storage = textView.textStorage
        let string = engine.string
        var paragraphs = EditorText.paragraphs(touching: range, in: string)
        guard var first = paragraphs.first, var last = paragraphs.last else { return }
        // Back to the start of a list.
        while first.content.location > 0 {
            let previous = engine.paragraph(at: first.content.location - 1)
            let kind = engine.blockKind(of: first)
            guard kind.isListItem, engine.blockKind(of: previous) == kind else { break }
            first = previous
        }
        // On past the next paragraph, and to the end of a list.
        var extendedOnce = false
        while let terminator = last.terminator {
            let next = engine.paragraph(at: terminator + 1)
            let kind = engine.blockKind(of: last)
            if extendedOnce, !(kind.isListItem && engine.blockKind(of: next) == kind) { break }
            last = next
            extendedOnce = true
        }
        paragraphs = EditorText.paragraphs(touching: NSRange(location: first.content.location, length: NSMaxRange(last.full) - first.content.location), in: string)

        let kinds = paragraphs.map(engine.blockKind(of:))
        var previous: EditorBlockKind? = first.content.location > 0 ? engine.blockKind(of: engine.paragraph(at: first.content.location - 1)) : nil
        let style = self.style
        var index = 0
        while index < paragraphs.count {
            // One run of paragraphs of the same kind: a list, or a single block.
            let kind = kinds[index]
            var end = index + 1
            if kind.isListItem {
                while end < paragraphs.count, kinds[end] == kind { end += 1 }
            }
            let itemCount = kind.isListItem ? listLength(from: paragraphs[index], kind: kind) : 0
            let listIndent = kind.isListItem ? style.listIndent(kind: kind, itemCount: itemCount) : 0
            let markerWidth = kind.isListItem ? style.markerWidth(kind: kind, itemCount: itemCount) : 0
            for position in index..<end {
                let paragraph = paragraphs[position]
                defer { previous = kind }
                guard paragraph.full.length > 0 else { continue }
                let paragraphStyle = style.paragraphStyle(for: kind, after: previous, textList: textList(for: kind), listIndent: listIndent, markerWidth: markerWidth)
                storage.addAttributes([.paragraphStyle: paragraphStyle, .foregroundColor: style.color(for: kind)], range: paragraph.full)
                storage.enumerateAttribute(.yidhanMarks, in: paragraph.full, options: []) { value, run, _ in
                    let marks = (value as? NSNumber).map { EditableMarks(rawValue: $0.uint8Value) } ?? []
                    storage.addAttribute(.font, value: style.font(for: kind, marks: marks), range: run)
                }
            }
            index = end
        }
    }

    /// The number of items in the list that starts at or contains this paragraph.
    private func listLength(from paragraph: EditorParagraph, kind: EditorBlockKind) -> Int {
        var count = 1
        var current = paragraph
        while let terminator = current.terminator {
            let next = engine.paragraph(at: terminator + 1)
            guard engine.blockKind(of: next) == kind else { break }
            count += 1
            current = next
        }
        return count
    }

    // MARK: Keeping the caret visible

    /// 167-1 RESULTS.md, workaround 1. On a long note TextKit 2's `contentSize` is an
    /// estimate that lags real layout, and `scrollRangeToVisible` will not scroll past
    /// it, so the caret stays off screen. Lay out the whole document, then set the
    /// offset directly. Laying out only up to the caret was not reliable in the spike.
    func scrollCaretIntoView() {
        guard let layoutManager = textView.textLayoutManager, let range = textView.selectedTextRange else { return }
        let started = CFAbsoluteTimeGetCurrent()
        layoutManager.ensureLayout(for: layoutManager.documentRange)
        lastLayoutMilliseconds = (CFAbsoluteTimeGetCurrent() - started) * 1000
        textView.layoutIfNeeded()
        let rect = textView.caretRect(for: range.end)
        guard rect.origin.y.isFinite, rect.size.height.isFinite else { return }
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

    /// Whether the caret is inside the visible part of the text view.
    var caretIsVisible: Bool {
        guard let range = textView.selectedTextRange else { return false }
        let rect = textView.caretRect(for: range.end)
        let visible = CGRect(origin: textView.contentOffset, size: textView.bounds.size).inset(by: textView.adjustedContentInset)
        return rect.origin.y.isFinite && visible.contains(CGPoint(x: max(rect.midX, visible.minX), y: rect.midY))
    }
}

// MARK: - UITextViewDelegate

extension NoteEditorController: UITextViewDelegate {
    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        // An input method composing its text edits the storage itself. It is typing.
        if textView.markedTextRange != nil {
            openTypingRun()
            inTextChange = true
            return true
        }
        if text == "\n" {
            perform("Return") {
                NSRange(location: engine.insertParagraphBreak(replacing: range), length: 0)
            }
            return false
        }
        // Tab would nest a list (167-4); a tab character would be a space on save.
        if text == "\t" { return false }
        let lineBreaks = text.contains("\n") || text.contains("\r") || text.contains("\u{2029}")
        let crossesParagraphs = range.length > 0 && engine.string.substring(with: range).contains("\n")
        if lineBreaks || crossesParagraphs {
            // Dictation, autocorrect or a delete across a paragraph boundary. Paste is
            // 167-5; whatever arrives here keeps the document's structure valid.
            let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{2029}", with: "\n")
            let marks = engine.typingState(at: range).marks
            perform(text.isEmpty ? "Delete" : "Typing") {
                NSRange(location: engine.replace(range, with: normalized, marks: marks), length: 0)
            }
            return false
        }
        openTypingRun()
        inTextChange = true
        return true
    }

    private func openTypingRun() {
        guard !typingRunOpen else { return }
        typingRunOpen = true
        registerUndo(engine.snapshot(), selection: textView.selectedRange, name: "Typing")
    }

    func textViewDidChange(_ textView: UITextView) {
        inTextChange = false
        if !typingRunOpen, let marked = markedRange() {
            // Composition began without asking the delegate. The state before it is the
            // storage without the marked text.
            typingRunOpen = true
            registerUndo(engine.snapshot(excluding: marked), selection: NSRange(location: marked.location, length: 0), name: "Typing")
        }
        contentChanged()
        if textView.markedTextRange == nil { scrollCaretIntoView() }
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !adjustingSelection else { return }
        if !inTextChange, textView.markedTextRange == nil { typingRunOpen = false }
        let selection = textView.selectedRange
        if textView.markedTextRange == nil {
            let aligned = EditorText.graphemeAligned(selection, in: engine.string)
            if aligned != selection {
                setSelection(aligned)
                return
            }
        }
        engine.clearPendingMarks(unlessAt: selection.location)
        updateTypingAttributes()
        refreshState()
    }
}

// MARK: - NSTextStorageDelegate

extension NoteEditorController: NSTextStorageDelegate {
    nonisolated func textStorage(
        _ textStorage: NSTextStorage,
        willProcessEditing editedMask: NSTextStorage.EditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        MainActor.assumeIsolated {
            let touched = engine.normalize(editedRange)
            restyle(touched)
        }
    }
}
