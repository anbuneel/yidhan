import Foundation
@testable import YidhanCore

/// Drives an editor session the way the app routes UIKit's events (167-4): keys go to
/// `EditorEngine.press`, and when it answers `.system` this does what UIKit would do
/// (delete one grapheme, or the selected text inside one paragraph). Commands go to the
/// engine as the toolbar sends them.
final class EditorDriver {
    let session: EditorSession
    private(set) var selection = NSRange(location: 0, length: 0)

    var engine: EditorEngine { session.engine }

    init(_ session: EditorSession) { self.session = session }

    convenience init(_ html: String) throws { self.init(try EditorKit.session(html)) }

    // MARK: Places

    /// The web's textblocks in the storage: one paragraph each, except that a code
    /// block's lines are one textblock (the `\n` between them is its text) and a rule is
    /// none (171-3).
    var textblocks: [NSRange] {
        var result: [NSRange] = []
        var previousCode: (kind: EditorBlockKind, quotes: [Int])?
        for paragraph in EditorText.paragraphs(in: engine.string) {
            let kind = engine.blockKind(of: paragraph)
            let quotes = engine.quotes(of: paragraph)
            defer { previousCode = kind.isCode ? (kind, quotes) : nil }
            if kind.isRule { continue }
            if kind.isCode, let open = previousCode, open.kind == kind, open.quotes == quotes, let last = result.last {
                result[result.count - 1] = NSRange(location: last.location, length: NSMaxRange(paragraph.content) - last.location)
                continue
            }
            result.append(paragraph.content)
        }
        return result
    }

    /// [textblock index, offset] to a storage offset.
    func offset(_ point: [Int]) -> Int {
        let blocks = textblocks
        precondition(point[0] < blocks.count, "no textblock \(point[0])")
        return blocks[point[0]].location + point[1]
    }

    func point(_ offset: Int) -> [Int] {
        let blocks = textblocks
        for (index, block) in blocks.enumerated() where offset <= NSMaxRange(block) {
            return [index, max(0, offset - block.location)]
        }
        return [blocks.count - 1, offset - blocks[blocks.count - 1].location]
    }

    var caretPoint: [Int] { point(NSMaxRange(selection)) }

    // MARK: Steps

    func select(_ range: NSRange) {
        selection = EditorText.graphemeAligned(range, in: engine.string)
        engine.clearPendingMarks(unlessAt: selection.location)
        engine.forgetSmartTypography()
    }

    func at(_ location: Int) { select(NSRange(location: location, length: 0)) }

    @discardableResult
    func press(_ key: EditorKey) -> EditorKeyOutcome {
        let outcome = engine.press(key, at: selection)
        switch outcome {
        case .edited(let range), .moved(let range):
            select(range)
        case .unchanged:
            break
        case .system:
            systemDelete(forward: key == .deleteForward)
        }
        session.contentDidChange()
        return outcome
    }

    /// What UIKit does for Backspace or Delete inside one paragraph.
    private func systemDelete(forward: Bool) {
        let string = engine.string
        var range = selection
        if range.length == 0 {
            if forward {
                guard range.location < string.length else { return }
                range = string.rangeOfComposedCharacterSequence(at: range.location)
            } else {
                guard range.location > 0 else { return }
                range = string.rangeOfComposedCharacterSequence(at: range.location - 1)
            }
        }
        engine.keepMarksOfDeletedSelection(selection)
        engine.storage.deleteCharacters(in: range)
        engine.normalize(NSRange(location: range.location, length: 0))
        selection = NSRange(location: range.location, length: 0)
    }

    /// Typing: UIKit inside one paragraph, the engine across paragraphs (as the app's
    /// delegate routes it).
    func type(_ text: String) {
        selection = engine.typingRange(selection)
        if selection.length > 0, engine.string.substring(with: selection).contains("\n") {
            let marks = engine.typingMarks(replacing: selection)
            at(engine.type(text, over: selection, marks: marks))
        } else {
            let attributes = engine.typingAttributes(at: selection)
            engine.storage.replaceCharacters(in: selection, with: NSAttributedString(string: text, attributes: attributes))
            let inserted = NSRange(location: selection.location, length: (text as NSString).length)
            engine.normalize(inserted)
            engine.applyLinkRules(afterTyping: inserted)
            selection = NSRange(location: NSMaxRange(inserted), length: 0)
        }
        session.contentDidChange()
    }

    @discardableResult
    func command(_ name: String) -> Bool {
        let changed: Bool
        switch name {
        case "bulletList": changed = engine.toggleList(.bullet, for: selection)
        case "orderedList": changed = engine.toggleList(.ordered, for: selection)
        case "taskList": changed = engine.toggleList(.task, for: selection)
        case "paragraph": changed = engine.setTextBlock(.paragraph, for: selection)
        case "heading1": changed = engine.setTextBlock(.heading(.one), for: selection)
        case "heading2": changed = engine.setTextBlock(.heading(.two), for: selection)
        case "heading3": changed = engine.setTextBlock(.heading(.three), for: selection)
        case "blockquote": changed = engine.toggleBlockquote(for: selection)
        case "codeBlock": changed = engine.toggleCodeBlock(for: selection)
        case "horizontalRule":
            if let caret = engine.insertHorizontalRule(at: selection) { at(caret) }
            changed = true
        case "alignCenter": changed = engine.toggleCenter(for: selection)
        default: preconditionFailure("unknown command \(name)")
        }
        session.contentDidChange()
        return changed
    }

    /// TextAlign's shortcuts (171-4): each sets one alignment.
    static func shortcutAlignment(named name: String) -> TextAlign? {
        switch name {
        case "Mod-Shift-l": .left
        case "Mod-Shift-e": .center
        case "Mod-Shift-r": .right
        case "Mod-Shift-j": .justify
        default: nil
        }
    }

    static func key(named name: String) -> EditorKey {
        switch name {
        case "Enter": .returnKey
        case "Backspace": .deleteBackward
        case "Delete": .deleteForward
        case "Tab": .tab
        case "Shift-Tab": .shiftTab
        default: preconditionFailure("unknown key \(name)")
        }
    }

    func run(_ step: WebNoteCorpus.EditStep) {
        switch step {
        case .at(let point): at(offset(point))
        case .select(let from, let to):
            let start = offset(from)
            select(NSRange(location: start, length: offset(to) - start))
        case .key(let name):
            if let mark = Self.shortcutMark(named: name) {
                toggleMark(mark)
            } else if name == "ArrowRight" {
                arrowRight()
            } else if name == "Shift-Enter" {
                hardBreak()
            } else if name == "Mod-Shift-b" {
                command("blockquote")
            } else if let align = Self.shortcutAlignment(named: name) {
                engine.setAlignment(align, for: selection)
                session.contentDidChange()
            } else {
                press(Self.key(named: name))
            }
        case .mark(let name): toggleMark(Self.mark(named: name))
        case .type(let text): type(text)
        case .command(let name): command(name)
        case .pasteHTML(let html): paste(.html(html))
        case .pasteText(let text): paste(.pasteText(text, marks: engine.pasteContextMarks(at: selection)))
        case .typeKeys(let text): typeKeys(text)
        case .check(let block): tick(block)
        case .link(let input): link(input)
        case .unlink: unlink()
        }
    }

    /// Shift-Return, or the Line break button: a hard break.
    func hardBreak() {
        at(engine.insertHardBreak(replacing: selection))
        session.contentDidChange()
    }

    /// The Link sheet's Save with what the writer typed. The corpus records only
    /// addresses the web accepts.
    func link(_ input: String) {
        guard let address = LinkAddress.parse(input) else { preconditionFailure("the sheet refuses \(input)") }
        let target = engine.linkTarget(for: selection)
        selection = engine.applyLink(address, at: target)
        session.contentDidChange()
    }

    /// The Link sheet's Remove. The sheet offers it only on a link.
    func unlink() {
        let target = engine.linkTarget(for: selection)
        precondition(target.href != nil, "no link to remove")
        selection = engine.removeLink(at: target)
        session.contentDidChange()
    }

    /// The web's mark shortcuts (`Mod-` is Command on iOS), as the app's key commands send them.
    static func shortcutMark(named name: String) -> EditableMarks? {
        switch name {
        case "Mod-b": .bold
        case "Mod-i": .italic
        case "Mod-u": .underline
        case "Mod-Shift-s": .strike
        case "Mod-e": .code
        case "Mod-Shift-h": .highlight
        default: nil
        }
    }

    static func mark(named name: String) -> EditableMarks {
        switch name {
        case "bold": .bold
        case "italic": .italic
        case "underline": .underline
        case "strike": .strike
        case "code": .code
        case "highlight": .highlight
        default: preconditionFailure("unknown mark \(name)")
        }
    }

    /// A mark button or shortcut, as the controller sends it: the engine toggles, and the
    /// selection stays.
    func toggleMark(_ mark: EditableMarks) {
        engine.toggleMark(mark, at: selection)
        session.contentDidChange()
    }

    /// ArrowRight, as the text view routes it: out of inline code or a link at a
    /// paragraph's end (`exitMark`), else a caret move. The corpus records it only at the end of a note,
    /// where a move goes nowhere.
    func arrowRight() {
        if let caret = engine.exitMark(at: selection) {
            at(caret)
            session.contentDidChange()
        } else if selection.length > 0 {
            at(NSMaxRange(selection))
        } else if selection.location < engine.string.length {
            at(NSMaxRange(engine.string.rangeOfComposedCharacterSequence(at: selection.location)))
        }
    }

    /// A tap on a task item's box, as the app sends it: the engine flips the tick and the
    /// selection stays where it was.
    @discardableResult
    func tick(_ block: Int) -> Bool {
        let paragraphs = EditorText.paragraphs(in: engine.string)
        precondition(block < paragraphs.count, "no paragraph \(block)")
        let changed = engine.toggleTask(at: paragraphs[block].content.location)
        if changed { session.contentDidChange() }
        return changed
    }

    /// A paste, as the app's `paste(_:)` sends it to the engine.
    func paste(_ slice: PasteSlice) {
        select(engine.pasteKeepingSelection(slice, replacing: selection))
        session.contentDidChange()
    }

    /// Typing on a keyboard with Smart typography on, one character at a time, as the
    /// app's text view delegate routes it: a character that sets off a rule goes to the
    /// engine, anything else is typed as UIKit types it.
    func typeKeys(_ text: String) {
        for character in text.unicodeScalars.map(String.init) {
            if engine.typingSetsOffRule(character, over: selection, smartTypography: true) {
                let marks = engine.typingMarks(replacing: selection)
                let caret = engine.typeWithSmartTypography(character, over: selection, marks: marks).caret
                selection = NSRange(location: caret, length: 0)
                session.contentDidChange()
            } else {
                type(character)
            }
        }
    }

    var saved: String { NoteHTMLSerializer.serializeForSave(session.document) }
}
