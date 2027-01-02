import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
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

    override func caretRect(for position: UITextPosition) -> CGRect {
        AppFonts.caretRect(super.caretRect(for: position), in: self, at: position)
    }

    /// The editor's own undo stack. UIKit clears its built-in one whenever the storage
    /// changes outside its typing (a Return or a hard break made by the editor), which
    /// left only the newest edit undoable. With this one, every edit, typing included,
    /// is undone by the controller's snapshots, and nothing else clears it.
    let editorUndoManager = UndoManager()
    override var undoManager: UndoManager? { editorUndoManager }

    /// "Start writing." in an empty note, set as the first line of text is.
    let placeholder: UILabel = {
        let label = UILabel()
        label.isAccessibilityElement = false
        label.isHidden = true
        return label
    }()

    override var keyCommands: [UIKeyCommand]? {
        let hardBreak = UIKeyCommand(title: "Line Break", action: #selector(insertLineBreak), input: "\r", modifierFlags: .shift)
        hardBreak.wantsPriorityOverSystemBehavior = true
        let bold = UIKeyCommand(title: "Bold", action: #selector(toggleBoldface(_:)), input: "b", modifierFlags: .command)
        let italic = UIKeyCommand(title: "Italic", action: #selector(toggleItalics(_:)), input: "i", modifierFlags: .command)
        // The web's shortcuts for the other marks (Tiptap's `addKeyboardShortcuts`).
        let underline = UIKeyCommand(title: "Underline", action: #selector(toggleUnderline(_:)), input: "u", modifierFlags: .command)
        let strike = UIKeyCommand(title: "Strikethrough", action: #selector(toggleStrike), input: "s", modifierFlags: [.command, .shift])
        strike.wantsPriorityOverSystemBehavior = true
        let code = UIKeyCommand(title: "Inline Code", action: #selector(toggleCode), input: "e", modifierFlags: .command)
        code.wantsPriorityOverSystemBehavior = true
        let highlight = UIKeyCommand(title: "Highlight", action: #selector(toggleHighlight), input: "h", modifierFlags: [.command, .shift])
        highlight.wantsPriorityOverSystemBehavior = true
        // The web's Mod-K opens its link popover (171-2).
        let link = UIKeyCommand(title: "Link", action: #selector(editLink), input: "k", modifierFlags: .command)
        link.wantsPriorityOverSystemBehavior = true
        // Tab is taken here so it neither types nor moves focus out of the note. In a list
        // it nests the item; anywhere else the engine does nothing (`EditorKey.tab`).
        // Shift-Tab takes list items a level out.
        let tab = UIKeyCommand(title: "Indent", action: #selector(pressTab), input: "\t", modifierFlags: [])
        tab.wantsPriorityOverSystemBehavior = true
        let shiftTab = UIKeyCommand(title: "Outdent", action: #selector(pressShiftTab), input: "\t", modifierFlags: .shift)
        shiftTab.wantsPriorityOverSystemBehavior = true
        // The web's block shortcuts (171-3): Blockquote's Mod-Shift-B, CodeBlock's Mod-Alt-C.
        let quote = UIKeyCommand(title: "Quote", action: #selector(toggleQuote), input: "b", modifierFlags: [.command, .shift])
        quote.wantsPriorityOverSystemBehavior = true
        let codeBlock = UIKeyCommand(title: "Code Block", action: #selector(toggleCodeBlock), input: "c", modifierFlags: [.command, .alternate])
        codeBlock.wantsPriorityOverSystemBehavior = true
        // TextAlign's shortcuts (171-4): Mod-Shift-L, E, R and J set left, center, right
        // and justify; none clears an alignment. Only Center has a button, as on the web.
        let aligns = [("l", "Align Left", #selector(alignLeft)), ("e", "Align Center", #selector(alignCenter)),
                      ("r", "Align Right", #selector(alignRight)), ("j", "Justify", #selector(alignJustify))].map { input, title, action in
            let command = UIKeyCommand(title: title, action: action, input: input, modifierFlags: [.command, .shift])
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
        return [hardBreak, bold, italic, underline, strike, code, highlight, link, quote, codeBlock, tab, shiftTab] + aligns + (super.keyCommands ?? [])
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        controller?.updateTrailingMarker()
        controller?.updateTrailingDecoration()
        controller?.updatePlaceholder()
    }

    @objc func insertLineBreak() { controller?.insertHardBreak() }
    @objc func pressTab() { controller?.press(.tab) }
    @objc func pressShiftTab() { controller?.press(.shiftTab) }
    @objc func toggleStrike() { controller?.toggleMark(.strike) }
    @objc func toggleCode() { controller?.toggleMark(.code) }
    @objc func toggleHighlight() { controller?.toggleMark(.highlight) }
    @objc func editLink() { controller?.beginLink() }
    @objc func toggleQuote() { controller?.toggleBlockquote() }
    @objc func toggleCodeBlock() { controller?.toggleCodeBlock() }
    @objc func alignLeft() { controller?.setAlignment(.left) }
    @objc func alignCenter() { controller?.setAlignment(.center) }
    @objc func alignRight() { controller?.setAlignment(.right) }
    @objc func alignJustify() { controller?.setAlignment(.justify) }

    /// The right arrow key, pressed at the very end of a paragraph that ends in inline
    /// code or a link, types a plain space after it, as the web's code and link marks do
    /// (`exitable`). Anywhere else the arrow moves the caret as usual.
    private var arrowTakenByEditor: Set<UIKeyboardHIDUsage> = []

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.count == 1, let key = presses.first?.key, key.keyCode == .keyboardRightArrow,
           key.modifierFlags.isDisjoint(with: [.shift, .control, .alternate, .command]),
           markedTextRange == nil, controller?.exitMark() == true {
            arrowTakenByEditor.insert(key.keyCode)
            return
        }
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let code = presses.first?.key?.keyCode, presses.count == 1, arrowTakenByEditor.remove(code) != nil { return }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if let code = presses.first?.key?.keyCode, presses.count == 1, arrowTakenByEditor.remove(code) != nil { return }
        super.pressesCancelled(presses, with: event)
    }

    /// At the very start of the note there is nothing to delete, so UIKit never asks the
    /// delegate; a first list item still has to leave its list (167-1 spike).
    override func deleteBackward() {
        if selectedRange == NSRange(location: 0, length: 0), markedTextRange == nil,
           controller?.press(.deleteBackward) == true {
            return
        }
        super.deleteBackward()
    }

    // The system's bold, italic and underline actions would set font traits and
    // attributes directly, which the model never reads. They go through the editor.
    override func toggleBoldface(_ sender: Any?) { controller?.toggleMark(.bold) }
    override func toggleItalics(_ sender: Any?) { controller?.toggleMark(.italic) }
    override func toggleUnderline(_ sender: Any?) { controller?.toggleMark(.underline) }

    /// Paste goes through the editor, which reads the pasteboard into the v1 subset
    /// (167-5). UIKit's own paste would insert the pasteboard's fonts, links and images.
    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        controller?.paste(from: .general, plainTextOnly: false)
    }

    override func pasteAndMatchStyle(_ sender: Any?) {
        guard isEditable else { return }
        controller?.paste(from: .general, plainTextOnly: true)
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(toggleBoldface(_:)) || action == #selector(toggleItalics(_:)) || action == #selector(toggleUnderline(_:))
            || action == #selector(toggleStrike) || action == #selector(toggleCode) || action == #selector(toggleHighlight)
            || action == #selector(editLink) {
            return isEditable
        }
        if action == #selector(paste(_:)) || action == #selector(pasteAndMatchStyle(_:)) {
            // These ask what kinds the pasteboard holds, not its contents, so they do
            // not show the paste banner.
            let pasteboard = UIPasteboard.general
            return isEditable && (pasteboard.hasStrings || pasteboard.hasURLs
                || pasteboard.contains(pasteboardTypes: NoteEditorController.richPasteTypes))
        }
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
    /// Nothing written: one empty paragraph. Shows "Start writing.".
    private(set) var isEmpty = false
    /// The ⋯ panel stands where the keyboard was.
    private(set) var showsMoreCommands = false
    /// The last keyboard's height, so the panel takes the same room.
    @ObservationIgnored private var keyboardHeight: CGFloat = 300
    /// Marks the toolbar shows as on: what the next typed text takes at a caret, or the
    /// marks every character of a selection has.
    private(set) var activeMarks: EditableMarks = []
    private(set) var canUndo = false
    private(set) var canRedo = false
    /// Whether Indent would nest the items at the selection (Tab on a keyboard).
    private(set) var canIndent = false
    /// Whether the Quote and Code block buttons are on, and whether Rule may be used
    /// (171-3). The buttons follow the caret, as on the web.
    private(set) var isInQuote = false
    private(set) var isInCodeBlock = false
    private(set) var canInsertRule = true
    /// Whether Align center is on, and whether it can act here (171-4).
    private(set) var isCentred = false
    private(set) var canAlign = true
    /// The Link sheet, while it is open (171-2).
    var linkRequest: LinkSheetRequest?
    /// Goes up on every change to the note's content, committed or not.
    private(set) var revision = 0
    /// An input method is composing a word in the body. SwiftUI cannot observe
    /// `markedTextRange`, so this follows it at each change of the text or the selection.
    private(set) var isComposing = false

    /// Called after each committed change: never for a caret move, a selection, a mark
    /// chosen with nothing typed, or text an input method has not committed yet. 167-6
    /// starts autosave from here.
    @ObservationIgnored var onEdit: (() -> Void)?

    /// Milliseconds the last whole-document layout took, for the debug screen.
    @ObservationIgnored private(set) var lastLayoutMilliseconds: Double = 0

    /// The marker of an empty last list item (see `updateTrailingMarker`).
    @ObservationIgnored let trailingMarker: MarkerView = {
        let view = MarkerView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.isHidden = true
        return view
    }()

    /// The quote bars and code box of an empty last paragraph (see
    /// `updateTrailingDecoration`), 171-3.
    @ObservationIgnored let trailingDecoration: BlockDecorationView = {
        let view = BlockDecorationView()
        view.isAccessibilityElement = false
        view.isHidden = true
        return view
    }()

    /// The label `trailingMarker` shows ("3.", or a task box's label), for the self-check.
    @ObservationIgnored private(set) var trailingMarkerLabel: String?

    @ObservationIgnored private var adjustingSelection = false
    /// Where the caret last was, to tell which way it moved onto a rule (171-3).
    @ObservationIgnored private var lastCaret: Int?
    /// A run of typing is one undo step, as in UIKit: it ends when the caret moves for
    /// another reason or the editor makes an edit of its own.
    @ObservationIgnored private var typingRunOpen = false
    /// True from `shouldChangeTextIn` to `textViewDidChange`, so selection changes that
    /// typing causes do not end the run.
    @ObservationIgnored private var inTextChange = false
    /// Where UIKit is typing text, from `shouldChangeTextIn` until the storage takes it,
    /// so the web's link rules run over it once it is in (171-2).
    @ObservationIgnored private var typedRange: NSRange?
    /// Whether the keyboard was up when the Link sheet opened.
    @ObservationIgnored private var wasEditingBeforeLink = false

    /// The web's Smart typography (`src/editor/SmartTypography.ts`), on by default as on
    /// the web. iOS's own smart quotes and dashes are off, so the two never both run.
    /// 172-4 owns the setting that turns this off.
    @ObservationIgnored var smartTypography = true

    init(note: EditableNote) {
        session = EditorSession(note: note, storage: textView.textStorage)
        super.init()
        textView.controller = self
        textView.delegate = self
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 20, bottom: 24, right: 20)
        textView.textContainer.lineFragmentPadding = 0
        textView.alwaysBounceVertical = true
        textView.keyboardDismissMode = .interactive
        textView.allowsEditingTextAttributes = false
        // Links draw as the reader draws them (`EditorStyle`), not in UIKit's link style,
        // and a tap on one only places the caret (171-2).
        textView.linkTextAttributes = [:]
        // The web's rules replace these (`smartTypography`). Autocorrect, spell check and
        // dictation stay as the system sets them.
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        // A drop arrives through the paste delegate, as plain text.
        textView.pasteDelegate = self
        textView.accessibilityIdentifier = "note-editor"
        textView.accessibilityLabel = "Note"
        textView.tintColor = EditorStyle.uiColor(Theme.accent)
        textView.textLayoutManager?.delegate = self
        textView.insertSubview(trailingDecoration, at: 0)
        textView.addSubview(trailingMarker)
        textView.addSubview(textView.placeholder)
        let checkboxTap = UITapGestureRecognizer(target: self, action: #selector(tapCheckbox(_:)))
        checkboxTap.delegate = self
        textView.addGestureRecognizer(checkboxTap)
        restyleAll()
        textView.textStorage.delegate = self
        textView.selectedRange = NSRange(location: 0, length: 0)
        updateTypingAttributes()
        refreshState()
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardDidShow(_:)), name: UIResponder.keyboardDidShowNotification, object: nil)
        textView.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: NoteTextView, _) in
            view.controller?.restyleAll()
            view.controller?.updateTypingAttributes()
        }
    }

    @objc private func keyboardDidShow(_ notification: Notification) {
        guard !showsMoreCommands, let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
        // A hardware keyboard shows only a short bar.
        if frame.height > 200 { keyboardHeight = frame.height }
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

    /// The bullet list and numbered list buttons.
    func toggleList(_ kind: EditorListKind) {
        perform("List") {
            let selection = textView.selectedRange
            return engine.toggleList(kind, for: selection) ? selection : nil
        }
    }

    /// The Quote button: Tiptap's `toggleBlockquote` (171-3).
    func toggleBlockquote() {
        perform("Quote") {
            let selection = textView.selectedRange
            return engine.toggleBlockquote(for: selection) ? selection : nil
        }
    }

    /// The Code block button: Tiptap's `toggleCodeBlock` (171-3).
    func toggleCodeBlock() {
        perform("Code Block") {
            let selection = textView.selectedRange
            guard engine.toggleCodeBlock(for: selection) else { return nil }
            return NSRange(location: min(selection.location, engine.string.length), length: 0)
        }
    }

    /// The Align center button (171-4): centres the blocks the selection touches, or
    /// clears their alignment when the selection is centred, as the web's command does.
    func toggleCenter() {
        perform("Alignment") {
            let selection = textView.selectedRange
            return engine.toggleCenter(for: selection) ? selection : nil
        }
    }

    /// A hardware keyboard's alignment shortcut (171-4): sets this alignment.
    func setAlignment(_ align: TextAlign) {
        perform("Alignment") {
            let selection = textView.selectedRange
            return engine.setAlignment(align, for: selection) ? selection : nil
        }
    }

    /// The Rule button: Tiptap's `setHorizontalRule` (171-3). In a list item the rule goes
    /// inside the item, as on the web (171-4).
    func insertHorizontalRule() {
        perform("Rule") {
            let selection = textView.selectedRange
            guard engine.canInsertRule(at: selection), let caret = engine.insertHorizontalRule(at: selection) else { return nil }
            return NSRange(location: caret, length: 0)
        }
    }

    /// Runs a key through the engine at the current selection. Returns false when the
    /// engine leaves it to UIKit (an ordinary delete inside a paragraph).
    @discardableResult
    func press(_ key: EditorKey) -> Bool {
        press(key, at: textView.selectedRange)
    }

    @discardableResult
    private func press(_ key: EditorKey, at selection: NSRange) -> Bool {
        if textView.markedTextRange != nil { textView.unmarkText() }
        var outcome = EditorKeyOutcome.unchanged
        perform(Self.undoName(for: key)) {
            outcome = engine.press(key, at: selection)
            if case .edited(let range) = outcome { return range }
            return nil
        }
        if case .moved(let range) = outcome {
            typingRunOpen = false
            setSelection(range)
            scrollCaretIntoView()
        }
        return outcome != .system
    }

    private static func undoName(for key: EditorKey) -> String {
        switch key {
        case .returnKey: "Return"
        case .deleteBackward, .deleteForward: "Delete"
        case .tab: "Indent"
        case .shiftTab: "Outdent"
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
        let before = Self.marks(of: engine.storage)
        perform(Self.undoName(for: mark)) {
            engine.toggleMark(mark, at: selection)
            // Bold over code alone changes nothing (code takes no other mark): no undo
            // step for it. Only the marks are compared: a restyle makes new colour
            // objects, which never compare equal.
            return Self.marks(of: engine.storage) == before ? nil : selection
        }
    }

    /// Each run of marks in the storage, links included, for telling whether a toggle
    /// changed anything.
    private static func marks(of storage: NSAttributedString) -> [NSRange: EditableMarks] {
        var runs: [NSRange: EditableMarks] = [:]
        let whole = NSRange(location: 0, length: storage.length)
        var index = 0
        while index < storage.length {
            let run = EditorText.markRun(at: index, in: storage, within: whole)
            let marks = EditorText.marks(at: index, in: storage)
            if !marks.isEmpty { runs[run] = marks }
            index = NSMaxRange(run)
        }
        return runs
    }

    // MARK: Links (171-2)

    /// The Link button and Command-K: opens the sheet on the link at the selection, or
    /// on the selection, or on the caret, where Save puts the address in as linked text.
    func beginLink() {
        guard textView.isEditable else { return }
        if textView.markedTextRange != nil { textView.unmarkText() }
        wasEditingBeforeLink = textView.isFirstResponder
        linkRequest = LinkSheetRequest(target: engine.linkTarget(for: textView.selectedRange))
    }

    /// The sheet has gone: the keyboard comes back if it was up before, as the web puts
    /// the focus back in the note.
    func linkSheetDismissed() {
        linkRequest = nil
        if wasEditingBeforeLink, textView.isEditable { textView.becomeFirstResponder() }
        wasEditingBeforeLink = false
    }

    /// Save in the sheet. Returns the web's refusal when the address is not one the web
    /// would store, and changes nothing then. One undo step.
    func saveLink(_ input: String, for request: LinkSheetRequest) -> String? {
        guard let address = LinkAddress.parse(input) else { return LinkAddress.refusal }
        linkRequest = nil
        guard textView.isEditable else { return nil }
        if request.target.selection.length == 0, request.target.href != nil {
            // A link chosen for the next typed text only: the note is not touched.
            setSelection(engine.applyLink(address, at: request.target))
            return nil
        }
        let before = Self.marks(of: engine.storage)
        let length = engine.string.length
        perform("Link") {
            let selection = engine.applyLink(address, at: request.target)
            // Linking only inline code changes nothing: no undo step for it.
            return engine.string.length == length && Self.marks(of: engine.storage) == before ? nil : selection
        }
        return nil
    }

    /// Remove in the sheet: the link goes, every character stays. One undo step.
    func removeLink(_ request: LinkSheetRequest) {
        linkRequest = nil
        guard textView.isEditable else { return }
        if request.target.selection.length == 0 {
            setSelection(engine.removeLink(at: request.target))
            return
        }
        perform("Remove Link") {
            engine.removeLink(at: request.target)
        }
    }

    /// Open in the sheet. The system opens it, outside the app, and only when the
    /// reader's policy allows the target.
    func openLink(_ url: URL) {
        guard LinkPolicy.isOpenable(url) else { return }
        UIApplication.shared.open(url)
    }

    /// ArrowRight at the end of a paragraph that ends in inline code or a link: a plain
    /// space after it (`EditorEngine.exitMark`), as one typing step. False anywhere else,
    /// with nothing touched: an open typing run stays open.
    func exitMark() -> Bool {
        guard textView.isEditable, engine.canExitMark(at: textView.selectedRange) else { return false }
        let selection = textView.selectedRange
        var exited = false
        perform("Typing") {
            guard let caret = engine.exitMark(at: selection) else { return nil }
            exited = true
            return NSRange(location: caret, length: 0)
        }
        return exited
    }

    static func undoName(for mark: EditableMarks) -> String {
        switch mark {
        case .bold: "Bold"
        case .italic: "Italic"
        case .underline: "Underline"
        case .strike: "Strikethrough"
        case .code: "Inline Code"
        default: "Highlight"
        }
    }

    /// Ticks or unticks the task item at `location`, as a tap on its box does. One undo
    /// step; the caret, the selection and the scroll position stay where they are. Does
    /// nothing outside a task item or in a view that is not editable.
    func toggleTask(at location: Int) {
        guard textView.isEditable else { return }
        if textView.markedTextRange != nil { textView.unmarkText() }
        typingRunOpen = false
        let before = engine.snapshot()
        let selection = textView.selectedRange
        guard engine.toggleTask(at: location) else { return }
        registerUndo(before, selection: selection, name: "Check")
        contentChanged()
        updateTypingAttributes()
    }

    func insertHardBreak() {
        perform("Line Break") {
            let caret = engine.insertHardBreak(replacing: textView.selectedRange)
            return NSRange(location: caret, length: 0)
        }
    }

    // MARK: Paste, drop and outside replacement (167-5)

    /// Pasteboard types read as rich text, best first. HTML is what a browser puts there;
    /// RTF and RTFD are what Notes, Pages and Mail put there. Images and files alone are
    /// not pasted.
    static let richPasteTypes = [UTType.html.identifier, UTType.rtfd.identifier, UTType.flatRTFD.identifier, UTType.rtf.identifier]

    /// Pastes what the pasteboard holds, read into the v1 subset. One paste is one undo
    /// step. With `plainTextOnly` (Paste and Match Style) only the text is read.
    func paste(from pasteboard: UIPasteboard, plainTextOnly: Bool) {
        guard textView.isEditable else { return }
        let selection = textView.selectedRange
        let marks = engine.pasteContextMarks(at: selection)
        guard let slice = Self.slice(from: pasteboard, plainTextOnly: plainTextOnly, marks: marks) else { return }
        paste(slice, name: "Paste")
    }

    /// Pastes a slice already read. The debug self-check calls this directly.
    func paste(_ slice: PasteSlice, name: String = "Paste") {
        guard textView.isEditable, !slice.isEmpty else { return }
        perform(name) {
            let selection = textView.selectedRange
            return engine.pasteKeepingSelection(slice, replacing: selection)
        }
    }

    static func slice(from pasteboard: UIPasteboard, plainTextOnly: Bool, marks: EditableMarks) -> PasteSlice? {
        if !plainTextOnly {
            if let data = pasteboard.data(forPasteboardType: UTType.html.identifier) {
                // Blank HTML falls through to the text, as the web's
                // `getData('text/html').trim()` check does; so does HTML nested too deep
                // to read. iOS makes RTF from any HTML put on a pasteboard, so that RTF is
                // skipped too: it is the same HTML.
                if let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16),
                   !PasteSlice.isBlankHTML(html), let slice = PasteSlice.htmlIfReadable(html) {
                    return slice
                }
            } else {
                for (type, documentType) in [(UTType.rtfd, NSAttributedString.DocumentType.rtfd), (.flatRTFD, .rtfd), (.rtf, .rtf)] {
                    if let data = pasteboard.data(forPasteboardType: type.identifier),
                       let text = try? NSAttributedString(data: data, options: [.documentType: documentType], documentAttributes: nil) {
                        return .attributed(text)
                    }
                }
            }
        }
        if let string = pasteboard.string { return .pasteText(string, marks: marks) }
        if let url = pasteboard.url { return .pasteText(url.absoluteString, marks: marks) }
        return nil
    }

    /// Replaces the whole document with one from outside the editor (a newer copy from
    /// sync, a restore). Undo history is cleared, so Undo cannot bring the replaced text
    /// back, and the new note is the baseline: nothing is saved until the next edit.
    /// The autosaver needs its own matching call (168-4); this one does not save.
    func replaceDocument(with note: EditableNote) {
        if textView.markedTextRange != nil { textView.unmarkText() }
        typingRunOpen = false
        session.replaceDocument(with: note)
        textView.undoManager?.removeAllActions()
        restyleAll()
        setSelection(NSRange(location: 0, length: 0))
        revision += 1
        refreshState()
    }

    /// Puts a kept draft's body in the editor as unsaved words (issue 353), on the
    /// reader's Restore. Unlike `replaceDocument`, the stored note stays the baseline, so
    /// the autosaver sees the change and saves it. Undo history is cleared.
    func restoreUnsaved(_ note: EditableNote) {
        if textView.markedTextRange != nil { textView.unmarkText() }
        typingRunOpen = false
        session.loadUnsaved(note)
        textView.undoManager?.removeAllActions()
        restyleAll()
        setSelection(NSRange(location: 0, length: 0))
        revision += 1
        onEdit?()
        refreshState()
    }

    /// Commits text an input method is still composing, and records it as an edit now,
    /// not when UIKit next calls the delegate, so a save straight after sees it.
    func commitComposition() {
        let wasComposing = textView.markedTextRange != nil || session.markedRange != nil
        guard wasComposing else { return }
        if textView.markedTextRange != nil { textView.unmarkText() }
        contentChanged()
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
        if isComposing != (textView.markedTextRange != nil) { isComposing.toggle() }
        let selection = textView.selectedRange
        let state = engine.typingState(at: selection)
        currentBlock = state.block
        canIndent = Self.inList(state.block) && engine.canSinkListItems(for: selection)
        isInQuote = engine.isInQuote(selection)
        isInCodeBlock = engine.isInCodeBlock(selection)
        canInsertRule = engine.canInsertRule(at: selection)
        canAlign = engine.canSetAlignment(for: selection)
        isCentred = canAlign && engine.isAlignmentActive(.center, for: selection)
        if selection.length == 0 {
            activeMarks = state.marks
        } else {
            var marks: EditableMarks = []
            for mark in EditableMarks.schemaOrder where engine.rangeHasMark(mark, in: selection) {
                marks.insert(mark)
            }
            if engine.rangeHasLink(in: selection) { marks = marks.withLink(engine.linkTarget(for: selection).href) }
            activeMarks = marks
        }
        updateCheckAction(for: state.block, at: selection.location)
        let empty = textView.textStorage.length == 0 && state.block == .paragraph && !isInQuote
        if isEmpty != empty { isEmpty = empty }
        canUndo = textView.undoManager?.canUndo ?? false
        canRedo = textView.undoManager?.canRedo ?? false
        // A list command on the empty last paragraph changes only `lastBlock`, which the
        // storage never sees, so the trailing marker is placed again on the next layout.
        textView.setNeedsLayout()
    }

    // MARK: Task boxes

    /// VoiceOver cannot reach a box drawn in the margin, so the note offers Check or
    /// Uncheck as an action while the caret is in a task item.
    private func updateCheckAction(for block: EditorBlockKind, at location: Int) {
        guard block.listKind == .task, textView.isEditable else {
            if textView.accessibilityCustomActions?.isEmpty == false { textView.accessibilityCustomActions = nil }
            return
        }
        let name = block.isChecked ? "Uncheck" : "Check"
        if textView.accessibilityCustomActions?.first?.name == name { return }
        textView.accessibilityCustomActions = [UIAccessibilityCustomAction(name: name) { [weak self] _ in
            guard let self else { return false }
            toggleTask(at: textView.selectedRange.location)
            return true
        }]
    }

    @objc private func tapCheckbox(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let location = checkboxLocation(at: recognizer.location(in: textView)) else { return }
        toggleTask(at: location)
    }

    /// The task item whose box is at `point`, in the text view's coordinates, or nil.
    /// The target reaches a little past the box, but never onto the item's text, so a
    /// tap on the text places the caret as it does anywhere else.
    func checkboxLocation(at point: CGPoint) -> Int? {
        guard textView.isEditable else { return nil }
        let style = self.style
        func target(_ box: CGRect) -> CGRect {
            let gap = ListMetrics.checkboxGap(em: style.em) / 2
            return CGRect(x: box.minX - 12, y: box.minY - 6, width: box.width + 12 + gap, height: box.height + 12)
        }
        if !trailingMarker.isHidden, let label = trailingMarkerLabel, EditorStyle.isCheckbox(label),
           target(trailingMarker.frame).contains(point) {
            return engine.string.length
        }
        guard let layout = textView.textLayoutManager, let content = layout.textContentManager else { return nil }
        let inset = textView.textContainerInset
        let local = CGPoint(x: point.x - inset.left, y: point.y - inset.top)
        let start = layout.textViewportLayoutController.viewportRange?.location ?? layout.documentRange.location
        var found: Int?
        layout.enumerateTextLayoutFragments(from: start, options: []) { fragment in
            if fragment.layoutFragmentFrame.minY > local.y + 22 { return false }
            guard let item = fragment as? ListItemLayoutFragment, item.isCheckbox, let box = item.markerFrame,
                  target(box).contains(local), let range = item.textElement?.elementRange else { return true }
            found = content.offset(from: layout.documentRange.location, to: range.location)
            return false
        }
        return found
    }

    // MARK: The empty note

    /// Places "Start writing." on the first line's baseline.
    func updatePlaceholder() {
        let label = textView.placeholder
        label.isHidden = !isEmpty
        guard isEmpty else { return }
        let font = style.font(for: .paragraph, marks: [])
        label.text = NoteTitleRule.bodyPlaceholder
        label.font = font
        label.textColor = EditorStyle.uiColor(Theme.textPlaceholder)
        // The serif's line is cut from above (`AppFonts.serifLineMultiple`); a label keeps
        // the font's own line, so it moves up by the cut.
        let inset = textView.textContainerInset
        label.frame = CGRect(
            x: inset.left,
            y: inset.top - font.lineHeight * (1 - AppFonts.serifLineMultiple),
            width: textView.bounds.width - inset.left - inset.right,
            height: font.lineHeight
        )
    }

    // MARK: The ⋯ panel

    /// Shows the ⋯ panel in the keyboard's place, or brings the keyboard back. The caret
    /// and the selection stay.
    func showMoreCommands(_ shown: Bool) {
        guard shown != showsMoreCommands else { return }
        showsMoreCommands = shown
        textView.inputView = shown ? EditorMorePanel.inputView(for: self, height: keyboardHeight) : nil
        if textView.isFirstResponder {
            textView.reloadInputViews()
        } else if shown {
            textView.becomeFirstResponder()
        }
    }

    /// The link sheet, the title or a dismissed keyboard took the caret: the next tap in
    /// the text gets the keyboard, not the panel.
    func textViewDidEndEditing(_ textView: UITextView) { showMoreCommands(false) }

    // MARK: Styling

    func updateTypingAttributes() {
        guard textView.markedTextRange == nil else { return }
        let selection = textView.selectedRange
        let state = engine.typingState(at: selection)
        let paragraph = engine.paragraph(at: selection.location)
        let previousParagraph = paragraph.content.location > 0 ? engine.paragraph(at: paragraph.content.location - 1) : nil
        let previous = previousParagraph.map(engine.blockKind(of:))
        let quotes = engine.quotes(of: paragraph)
        var attributes = engine.typingAttributes(at: selection)
        let style = self.style
        // The colour and strike of a ticked item come with the restyle after the typing.
        let quoted = !quotes.isEmpty
        let marks = style.markAttributes(engine.typingMarks(replacing: selection), kind: state.block, quoted: quoted, color: style.color(for: state.block, quoted: quoted), fadeLevels: 0, struckBlock: false)
        attributes.merge(marks) { _, new in new }
        attributes[.paragraphStyle] = style.paragraphStyle(
            for: state.block,
            quotes: quotes,
            align: engine.align(of: paragraph),
            after: previous,
            previousQuotes: previousParagraph.map(engine.quotes(of:)) ?? [],
            listIndent: Self.itemPath(state.block).map { style.listIndent(path: $0, itemCounts: listLayout(around: paragraph).itemCounts, quoted: quoted) } ?? 0
        )
        textView.typingAttributes = attributes
    }

    func restyleAll() {
        let storage = textView.textStorage
        storage.beginEditing()
        restyle(NSRange(location: 0, length: storage.length))
        storage.endEditing()
    }

    /// Derives fonts, colours, paragraph styles and list markers for the paragraphs a
    /// range touches, the paragraph after them (its gap depends on the one before), and
    /// every item of the run of list items they are in (a list's numbers and marker
    /// width depend on its items, and a nested item's indent on the lists around it).
    /// Paragraphs outside the range are written only where something changed, so typing
    /// in a long list does not lay out every item again.
    private func restyle(_ range: NSRange) {
        let storage = textView.textStorage
        let string = engine.string
        var paragraphs = EditorText.paragraphs(touching: range, in: string)
        guard var first = paragraphs.first, var last = paragraphs.last else { return }
        let touchedStart = first.content.location
        let touchedEnd = NSMaxRange(last.full)
        // Back one paragraph: its quote bars and code box join the touched one's
        // (171-3).
        if first.content.location > 0 { first = engine.paragraph(at: first.content.location - 1) }
        // Back to the start of a run of list items, and the blocks inside them (171-4).
        while first.content.location > 0 {
            let previous = engine.paragraph(at: first.content.location - 1)
            guard Self.inList(engine.blockKind(of: first)), Self.inList(engine.blockKind(of: previous)) else { break }
            first = previous
        }
        // On past the next paragraph, and to the end of a run of list items.
        var extendedOnce = false
        while let terminator = last.terminator {
            let next = engine.paragraph(at: terminator + 1)
            if extendedOnce, !(Self.inList(engine.blockKind(of: last)) && Self.inList(engine.blockKind(of: next))) { break }
            last = next
            extendedOnce = true
        }
        paragraphs = EditorText.paragraphs(touching: NSRange(location: first.content.location, length: NSMaxRange(last.full) - first.content.location), in: string)

        let kinds = paragraphs.map(engine.blockKind(of:))
        let allQuotes = paragraphs.map(engine.quotes(of:))
        let layout = Self.listLayout(kinds)
        let before = first.content.location > 0 ? engine.paragraph(at: first.content.location - 1) : nil
        let after = paragraphs.last?.terminator.map { engine.paragraph(at: $0 + 1) }
        var previous: EditorBlockKind? = before.map(engine.blockKind(of:))
        var previousQuotes: [Int] = before.map(engine.quotes(of:)) ?? []
        let style = self.style
        // Keyed by levels, not path: a ticked item's path differs from its blocks' (171-4).
        var indents: [[EditorListLevel]: CGFloat] = [:]
        // How many quotes each item is in, for the blocks inside it (171-4). The run
        // starts at a top-level item, so an item is always met before its blocks.
        var itemQuotes: [[EditorListLevel]: Int] = [:]
        let tickedAncestors = EditorBlockKind.tickedAncestors(kinds)
        for (position, paragraph) in paragraphs.enumerated() {
            let kind = kinds[position]
            let quotes = allQuotes[position]
            let quoted = !quotes.isEmpty
            defer {
                previous = kind
                previousQuotes = quotes
            }
            let above = position > 0 ? (kinds[position - 1], allQuotes[position - 1]) : before.map { (engine.blockKind(of: $0), engine.quotes(of: $0)) }
            let below = position + 1 < paragraphs.count ? (kinds[position + 1], allQuotes[position + 1]) : after.map { (engine.blockKind(of: $0), engine.quotes(of: $0)) }
            let joins = (quoted || kind.isCode) ? BlockJoins(kind: kind, quotes: quotes, above: above, below: below).attributeValue : nil
            let ancestors = tickedAncestors[position]
            let struck = ancestors > 0 || kind.isChecked
            guard paragraph.full.length > 0 else { continue }
            if let path = kind.listPath { itemQuotes[path.levels] = quotes.count }
            var listIndent: CGFloat = 0
            if let path = Self.itemPath(kind) {
                if let known = indents[path.levels] {
                    listIndent = known
                } else {
                    // Measured in the quotes the list is in, not those of a block inside
                    // an item (171-4), so the block lines up with its item.
                    let listQuoted = kind.itemLevels.map { (itemQuotes[$0] ?? engine.outerQuoteCount(of: paragraph)) > 0 } ?? quoted
                    listIndent = style.listIndent(path: path, itemCounts: layout.itemCounts, quoted: listQuoted)
                    indents[path.levels] = listIndent
                }
            }
            let inset = kind.itemLevels.map { levels in
                let outer = min(itemQuotes[levels] ?? engine.outerQuoteCount(of: paragraph), quotes.count)
                return ItemInset(outerQuotes: outer, indent: listIndent).attributeValue
            }
            let paragraphStyle = style.paragraphStyle(for: kind, quotes: quotes, align: engine.align(of: paragraph), after: previous, previousQuotes: previousQuotes, listIndent: listIndent)
            let marker = kind.isListItem ? EditorStyle.markerLabel(kind: kind, ordinal: layout.ordinals[position]) : nil
            let touched = paragraph.full.location < touchedEnd && NSMaxRange(paragraph.full) > touchedStart
            if !touched,
               (storage.attribute(.paragraphStyle, at: paragraph.full.location, effectiveRange: nil) as? NSParagraphStyle) == paragraphStyle,
               storage.attribute(.yidhanListMarker, at: paragraph.full.location, effectiveRange: nil) as? String == marker,
               storage.attribute(.yidhanBlockJoins, at: paragraph.full.location, effectiveRange: nil) as? String == joins,
               storage.attribute(.yidhanItemInset, at: paragraph.full.location, effectiveRange: nil) as? String == inset,
               // The `\n` carries no marks, so its strike is the item's tick alone. The
               // last paragraph has none, and its first character stands in.
               (storage.attribute(.strikethroughStyle, at: paragraph.terminator ?? paragraph.full.location, effectiveRange: nil) != nil) == struck,
               (storage.attribute(.yidhanMarkerFaded, at: paragraph.full.location, effectiveRange: nil) as? Int ?? 0) == ancestors {
                continue
            }
            // The item's own tick fades its text once more, but not its box.
            let textFade = ancestors + (kind.isChecked ? 1 : 0)
            let color = EditorStyle.faded(style.color(for: kind, quoted: quoted), levels: textFade)
            storage.addAttribute(.paragraphStyle, value: paragraphStyle, range: paragraph.full)
            if let joins {
                storage.addAttribute(.yidhanBlockJoins, value: joins, range: paragraph.full)
            } else {
                storage.removeAttribute(.yidhanBlockJoins, range: paragraph.full)
            }
            if let inset {
                storage.addAttribute(.yidhanItemInset, value: inset, range: paragraph.full)
            } else {
                storage.removeAttribute(.yidhanItemInset, range: paragraph.full)
            }
            Self.setAccessibility(kind: kind, quoted: quoted, in: storage, range: paragraph.full)
            if let marker {
                storage.addAttribute(.yidhanListMarker, value: marker, range: paragraph.full)
            } else {
                storage.removeAttribute(.yidhanListMarker, range: paragraph.full)
            }
            if ancestors > 0 {
                storage.addAttribute(.yidhanMarkerFaded, value: ancestors, range: paragraph.full)
            } else {
                storage.removeAttribute(.yidhanMarkerFaded, range: paragraph.full)
            }
            var index = paragraph.full.location
            while index < NSMaxRange(paragraph.full) {
                let run = EditorText.markRun(at: index, in: storage, within: paragraph.full)
                let marks = EditorText.marks(at: index, in: storage)
                style.apply(marks, kind: kind, quoted: quoted, color: color, fadeLevels: textFade, struckBlock: struck, to: storage, range: run)
                index = NSMaxRange(run)
            }
        }
    }

    /// What VoiceOver is told about a quote, a code block or a rule, where UIKit lets the
    /// text say it: code is read as source code, and each block carries its name as a
    /// custom text attribute (171-3).
    static func setAccessibility(kind: EditorBlockKind, quoted: Bool, in storage: NSTextStorage, range: NSRange) {
        if kind.isCode {
            storage.addAttribute(.UIAccessibilityTextAttributeContext, value: UIAccessibilityTextualContext.sourceCode, range: range)
        } else {
            storage.removeAttribute(.UIAccessibilityTextAttributeContext, range: range)
        }
        var names: [String] = []
        if quoted { names.append("Quote") }
        if kind.isCode { names.append("Code block") }
        if kind.isRule { names.append("Divider") }
        if names.isEmpty {
            storage.removeAttribute(.accessibilityTextCustom, range: range)
        } else {
            storage.addAttribute(.accessibilityTextCustom, value: names, range: range)
        }
    }

    /// Whether a paragraph is part of a list: an item, or a block inside one (171-4).
    static func inList(_ kind: EditorBlockKind) -> Bool { kind.isListItem || kind.isInItem }

    /// The path that sets a paragraph's list indent: an item's own, or for a block inside
    /// an item, the item's (171-4).
    static func itemPath(_ kind: EditorBlockKind) -> EditorListPath? {
        kind.listPath ?? kind.itemLevels.map { EditorListPath($0) }
    }

    /// Each item's number in its own list (from 1), and how many items each list has.
    /// Items of lists nested in between do not count. Lists never share a number, so
    /// counting by `EditorListLevel` keeps every list apart.
    static func listLayout(_ kinds: [EditorBlockKind]) -> (ordinals: [Int], itemCounts: [EditorListLevel: Int]) {
        var counts: [EditorListLevel: Int] = [:]
        var ordinals: [Int] = []
        for kind in kinds {
            guard let path = kind.listPath else { ordinals.append(0); continue }
            let ordinal = (counts[path.list] ?? 0) + 1
            counts[path.list] = ordinal
            ordinals.append(ordinal)
        }
        return (ordinals, counts)
    }

    /// The list layout of the run of list items around a paragraph.
    private func listLayout(around paragraph: EditorParagraph) -> (ordinal: Int, itemCounts: [EditorListLevel: Int], tickedAncestors: Int) {
        var first = paragraph
        while first.content.location > 0 {
            let previous = engine.paragraph(at: first.content.location - 1)
            guard Self.inList(engine.blockKind(of: previous)) else { break }
            first = previous
        }
        var kinds: [EditorBlockKind] = []
        var index = 0
        var current: EditorParagraph? = first
        while let item = current, Self.inList(engine.blockKind(of: item)) || item == paragraph {
            if item == paragraph { index = kinds.count }
            kinds.append(engine.blockKind(of: item))
            current = item.terminator.map { engine.paragraph(at: $0 + 1) }
        }
        let layout = Self.listLayout(kinds)
        return (layout.ordinals[index], layout.itemCounts, EditorBlockKind.tickedAncestors(kinds)[index])
    }

    /// Places the marker of an empty last list item. That paragraph has no characters (its
    /// kind is `engine.lastBlock`), so TextKit makes no layout fragment for it and
    /// `ListItemLayoutFragment` cannot draw its marker. A label in the text view does,
    /// on the caret's line at the end of the note, on the list's right edge.
    func updateTrailingMarker() {
        let length = engine.string.length
        let last = engine.paragraph(at: length)
        let kind = engine.blockKind(of: last)
        guard last.content.length == 0, kind.isListItem, textView.markedTextRange == nil,
              let end = textView.position(from: textView.beginningOfDocument, offset: length) else {
            trailingMarker.isHidden = true
            trailingMarkerLabel = nil
            return
        }
        let layout = listLayout(around: last)
        let ordinal = layout.ordinal
        let style = self.style
        let label = EditorStyle.markerLabel(kind: kind, ordinal: ordinal)
        trailingMarkerLabel = label
        // Drawn as `ListItemLayoutFragment` draws the markers of the items with text, and
        // faded the same inside a ticked item.
        let quotes = engine.quotes(of: last)
        let drawing = style.markerDrawing(label, kind: kind, quoted: !quotes.isEmpty, fadeLevels: layout.tickedAncestors)
        trailingMarker.drawing = drawing
        trailingMarker.sizeToFit()
        // The caret spans the line's ascender to descender, so its bottom less the
        // descender is the baseline. The drawing's baseline sits `ascent` below its top.
        let caret = textView.caretRect(for: end)
        let baseline = caret.maxY + style.font(for: kind, quoted: !quotes.isEmpty, marks: []).descender
        let indent = CGFloat(quotes.count) * EditorStyle.quoteIndent + (kind.listPath.map { style.listIndent(path: $0, itemCounts: layout.itemCounts, quoted: !quotes.isEmpty) } ?? 0)
        let trailingEdge = textView.textContainerInset.left + style.markerTrailingEdge(listIndent: indent, kind: kind)
        trailingMarker.frame.origin = CGPoint(x: trailingEdge - trailingMarker.bounds.width, y: baseline - drawing.ascent)
        trailingMarker.isHidden = false
    }

    /// Draws the quote bars and code box of an empty last paragraph, which has no layout
    /// fragment (171-3): typing "> " or three backticks on the last line makes one.
    func updateTrailingDecoration() {
        let length = engine.string.length
        let last = engine.paragraph(at: length)
        let kind = engine.blockKind(of: last)
        let quotes = engine.quotes(of: last)
        guard last.content.length == 0, !quotes.isEmpty || kind.isCode, textView.markedTextRange == nil,
              let end = textView.position(from: textView.beginningOfDocument, offset: length) else {
            trailingDecoration.isHidden = true
            return
        }
        let above = length > 0 ? engine.paragraph(at: length - 1) : nil
        let joins = BlockJoins(kind: kind, quotes: quotes, above: above.map { (engine.blockKind(of: $0), engine.quotes(of: $0)) }, below: nil)
        let caret = textView.caretRect(for: end)
        // The space above the line is the paragraph's own: its spacing before and line
        // spacing, as its paragraph style sets them.
        let style = self.style
        let spacing = style.spacingBefore(kind, quotes: quotes, after: above.map(engine.blockKind(of:)), previousQuotes: above.map(engine.quotes(of:)) ?? [])
            + style.lineSpacing(for: kind, quoted: !quotes.isEmpty)
        let inset = textView.textContainerInset
        let width = textView.textContainer.size.width
        let top = caret.minY - spacing
        let bottom = caret.maxY + (kind.isCode ? EditorStyle.codePaddingY : 0)
        trailingDecoration.frame = CGRect(x: inset.left, y: top, width: width, height: bottom - top)
        trailingDecoration.textTop = caret.minY - top
        trailingDecoration.textBottom = caret.maxY - top
        var decoration = BlockDecoration(quoteDepth: quotes.count, joins: joins, isCode: kind.isCode, isRule: false, width: width)
        if let path = Self.itemPath(kind), kind.isInItem {
            decoration.outerQuotes = engine.outerQuoteCount(of: last)
            decoration.itemIndent = style.listIndent(path: path, itemCounts: listLayout(around: last).itemCounts, quoted: !quotes.isEmpty)
        }
        trailingDecoration.decoration = decoration
        trailingDecoration.isHidden = false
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
    /// A tap on a link places the caret and opens nothing: opening is the Link sheet's
    /// Open, a separate step (171-2). The text view is never handed a link action.
    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        nil
    }

    /// No link preview or menu on a long press either: no web view, ever.
    func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
        nil
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText rawText: String) -> Bool {
        // An input method composing its text edits the storage itself. It is typing.
        // No Smart typography rule runs on composing text.
        if textView.markedTextRange != nil {
            openTypingRun()
            inTextChange = true
            return true
        }
        // Line breaks as the note stores them, before any rule looks at the text.
        let text = Self.normalizedLineBreaks(rawText)
        if text == "\n" {
            press(.returnKey, at: range)
            return false
        }
        // Backspace straight after a Smart typography rule puts back what was typed, as
        // on the web.
        // Only Backspace: its range ends at the caret. Forward delete's starts there.
        if text.isEmpty, NSMaxRange(range) == textView.selectedRange.location,
           engine.canUndoSmartTypography(at: textView.selectedRange) {
            press(.deleteBackward, at: textView.selectedRange)
            return false
        }
        // A typed . - " or ' that completes a rule. The typing and the rule are one undo
        // step, apart from the typing before it.
        // Text with a line break in it (dictation) never runs a rule.
        // The web's input rules for blocks ("> ", three backticks, "---") run the same
        // way, with Smart typography on or off (171-3).
        if !text.contains("\n"), engine.typingSetsOffRule(text, over: range, smartTypography: smartTypography) {
            let marks = engine.typingMarks(replacing: range)
            let smart = smartTypography
            perform("Typing") {
                NSRange(location: engine.typeWithSmartTypography(text, over: range, marks: marks, smartTypography: smart).caret, length: 0)
            }
            return false
        }
        // Typing with the caret on a rule replaces the rule, as typing over the web's
        // selected rule does (171-3).
        if !text.isEmpty, engine.typingRange(range) != range {
            let target = engine.typingRange(range)
            perform("Typing") {
                NSRange(location: engine.type(text, over: target, marks: []), length: 0)
            }
            return false
        }
        // A tab character would be a space on save: Tab nests a list item or does nothing.
        if text == "\t" {
            press(.tab, at: range)
            return false
        }
        let lineBreaks = text.contains("\n")
        let crossesParagraphs = range.length > 0 && engine.string.substring(with: range).contains("\n")
        if text.isEmpty, crossesParagraphs {
            // Backspace or forward delete across a paragraph boundary, or over a selection
            // that crosses one. With a caret, UIKit's range is the character it would
            // delete: after the caret for forward delete, before it for Backspace.
            let selection = textView.selectedRange
            if selection.length == 0 {
                return !press(selection.location == range.location ? .deleteForward : .deleteBackward, at: selection)
            }
            return !press(.deleteBackward, at: range)
        }
        if lineBreaks || crossesParagraphs {
            // Dictation, autocorrect or a delete across a paragraph boundary. Paste does
            // not come here (`paste(from:)`); whatever arrives keeps the structure valid.
            let marks = engine.typingMarks(replacing: range)
            perform("Typing") {
                NSRange(location: engine.type(text, over: range, marks: marks), length: 0)
            }
            return false
        }
        // Deleting a selection inside one paragraph: the next typed text keeps the marks
        // of its first character, as on the web.
        if text.isEmpty, range == textView.selectedRange { engine.keepMarksOfDeletedSelection(range) }
        // Text still being composed is not typed yet: the rules wait for a later key.
        typedRange = text.isEmpty || textView.markedTextRange != nil ? nil : NSRange(location: range.location, length: (text as NSString).length)
        openTypingRun()
        inTextChange = true
        return true
    }

    /// CR LF, CR and U+2029 become the note's paragraph break.
    static func normalizedLineBreaks(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
    }

    private func openTypingRun() {
        guard !typingRunOpen else { return }
        typingRunOpen = true
        registerUndo(engine.snapshot(), selection: textView.selectedRange, name: "Typing")
    }

    func textViewDidChange(_ textView: UITextView) {
        inTextChange = false
        typedRange = nil
        if !typingRunOpen, let marked = markedRange() {
            // Composition began without asking the delegate. The state before it is the
            // storage without the marked text.
            typingRunOpen = true
            registerUndo(engine.snapshot(excluding: marked), selection: NSRange(location: marked.location, length: 0), name: "Typing")
        }
        contentChanged()
        if textView.markedTextRange == nil { scrollCaretIntoView() }
    }

    /// Where a caret that lands on a rule goes instead: after the rule when it came from
    /// above, before it when it came from below. Nil when it is not on a rule.
    private func caretPastRule(_ location: Int) -> Int? {
        let paragraph = engine.paragraph(at: location)
        guard engine.blockKind(of: paragraph).isRule else { return nil }
        let movingUp = (lastCaret ?? 0) > location
        if movingUp, paragraph.content.location > 0 { return paragraph.content.location - 1 }
        if let terminator = paragraph.terminator { return terminator + 1 }
        return paragraph.content.location > 0 ? paragraph.content.location - 1 : nil
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard !adjustingSelection else { return }
        if !inTextChange, textView.markedTextRange == nil {
            typingRunOpen = false
            // A caret move ends the chance to undo a rule with Backspace, as on the web.
            engine.forgetSmartTypography()
        }
        let selection = textView.selectedRange
        if textView.markedTextRange == nil {
            let aligned = EditorText.graphemeAligned(selection, in: engine.string)
            if aligned != selection {
                setSelection(aligned)
                return
            }
            // A rule is an atom: a tap or an arrow moves the caret past it, the way it
            // was going (171-3). Only the editor's own Backspace parks the caret on one,
            // through `setSelection`, which does not come here.
            if selection.length == 0, let past = caretPastRule(selection.location) {
                lastCaret = past
                setSelection(NSRange(location: past, length: 0))
                return
            }
            if selection.length == 0 { lastCaret = selection.location }
        }
        engine.clearPendingMarks(unlessAt: selection.location)
        updateTypingAttributes()
        refreshState()
    }
}

// MARK: - NSTextLayoutManagerDelegate

extension NoteEditorController: @preconcurrency NSTextLayoutManagerDelegate {
    /// List items get a fragment that draws their marker; every other paragraph the
    /// default one. TextKit calls this on the main thread, as it lays out for the view.
    func textLayoutManager(
        _ textLayoutManager: NSTextLayoutManager,
        textLayoutFragmentFor location: any NSTextLocation,
        in textElement: NSTextElement
    ) -> NSTextLayoutFragment {
        guard let paragraph = textElement as? NSTextParagraph,
              paragraph.attributedString.length > 0,
              let kindValue = paragraph.attributedString.attribute(.yidhanBlock, at: 0, effectiveRange: nil) as? String,
              let kind = EditorBlockKind(attributeValue: kindValue) else {
            return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
        }
        let label = paragraph.attributedString.attribute(.yidhanListMarker, at: 0, effectiveRange: nil) as? String
        let quoteDepth = EditorText.splitBlockValue(kindValue).quotes.count
        guard label != nil || quoteDepth > 0 || kind.isCode || kind.isRule else {
            return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
        }
        let style = self.style
        let fragment = ListItemLayoutFragment(textElement: textElement, range: textElement.elementRange)
        if let label {
            let indent = (paragraph.attributedString.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? 0
            let fadeLevels = paragraph.attributedString.attribute(.yidhanMarkerFaded, at: 0, effectiveRange: nil) as? Int ?? 0
            fragment.marker = ListItemLayoutFragment.Marker(
                label: label,
                drawing: style.markerDrawing(label, kind: kind, quoted: quoteDepth > 0, fadeLevels: fadeLevels),
                font: style.markerFont(for: kind, quoted: quoteDepth > 0),
                color: EditorStyle.faded(EditorStyle.marker, levels: fadeLevels),
                trailingEdge: style.markerTrailingEdge(listIndent: indent, kind: kind)
            )
        }
        let joins = (paragraph.attributedString.attribute(.yidhanBlockJoins, at: 0, effectiveRange: nil) as? String).flatMap(BlockJoins.init(attributeValue:)) ?? BlockJoins()
        let inset = (paragraph.attributedString.attribute(.yidhanItemInset, at: 0, effectiveRange: nil) as? String).flatMap(ItemInset.init(attributeValue:))
        fragment.decoration = BlockDecoration(
            quoteDepth: quoteDepth,
            outerQuotes: inset?.outerQuotes ?? 0,
            itemIndent: inset?.indent ?? 0,
            joins: joins,
            isCode: kind.isCode,
            isRule: kind.isRule,
            width: textLayoutManager.textContainer?.size.width ?? textView.textContainer.size.width
        )
        return fragment
    }
}

// MARK: - UIGestureRecognizerDelegate

/// The box tap begins only on a box; the text view's own taps wait for it to fail, so a
/// tap on a box neither moves the caret nor brings up the keyboard.
extension NoteEditorController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        checkboxLocation(at: recognizer.location(in: textView)) != nil
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is UITapGestureRecognizer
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
            // The web's link rules after typing (171-2): a space typed at a link's end
            // leaves it, and a space after an address can make it a link. Marks only, in
            // the paragraph typed in; the caret stays.
            if let typed = typedRange, editedMask.contains(.editedCharacters), typed.location == editedRange.location,
               textView.markedTextRange == nil,
               NSMaxRange(typed) <= engine.string.length {
                typedRange = nil
                engine.applyLinkRules(afterTyping: typed)
            }
            restyle(touched)
        }
    }
}

// MARK: - UITextPasteDelegate

/// Drops arrive here. A drop is plain text only: its text is read and pasted as a
/// plain-text paste would be; an image or a file dropped alone inserts nothing. Paste
/// itself goes through `NoteTextView.paste(_:)`, not here.
extension NoteEditorController: UITextPasteDelegate {
    func textPasteConfigurationSupporting(_ textPasteConfigurationSupporting: any UITextPasteConfigurationSupporting, transform item: any UITextPasteItem) {
        guard textView.isEditable, item.itemProvider.canLoadObject(ofClass: NSString.self) else {
            item.setNoResult()
            return
        }
        _ = item.itemProvider.loadObject(ofClass: NSString.self) { value, _ in
            if let text = value as? String {
                item.setResult(string: text)
            } else {
                item.setNoResult()
            }
        }
    }

    func textPasteConfigurationSupporting(_ textPasteConfigurationSupporting: any UITextPasteConfigurationSupporting, performPasteOf attributedString: NSAttributedString, to textRange: UITextRange) -> UITextRange {
        let start = textView.offset(from: textView.beginningOfDocument, to: textRange.start)
        let end = textView.offset(from: textView.beginningOfDocument, to: textRange.end)
        let range = NSRange(location: start, length: end - start)
        guard textView.isEditable, !attributedString.string.isEmpty else { return textRange }
        setSelection(range)
        paste(.plainText(attributedString.string, marks: engine.pasteContextMarks(at: range)), name: "Drop")
        return textView.selectedTextRange ?? textRange
    }

    func textPasteConfigurationSupporting(_ textPasteConfigurationSupporting: any UITextPasteConfigurationSupporting, shouldAnimatePasteOf attributedString: NSAttributedString, to textRange: UITextRange) -> Bool {
        false
    }
}
