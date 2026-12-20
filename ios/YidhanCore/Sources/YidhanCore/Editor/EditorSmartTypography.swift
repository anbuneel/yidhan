import Foundation

/// The web's Smart typography setting (`src/editor/SmartTypography.ts`), on by default
/// (`loadSmartTypographyPreference`). Its six input rules, in order; the first that
/// matches the text before the caret, with the typed text at its end, wins:
///
/// | Typed after   | Becomes |
/// |---------------|---------|
/// | `..` then `.` | `…`     |
/// | `-` then `-`  | `—`     |
/// | `"` at the start, or after whitespace, `(`, `[` or `{` | `“` |
/// | `"` anywhere else | `”` |
/// | `'` at the start, or after whitespace, `(`, `[` or `{` | `‘` |
/// | `'` anywhere else | `’` |
///
/// How Tiptap runs them (`inputRulesPlugin` in `@tiptap/core`), which this follows:
/// - Only for typed text, never for a paste, a drop or text already in the note, and not
///   while an input method composes. Never right after inline code, or at the start of a
///   paragraph that starts with it (171-1).
/// - The text before the caret is the paragraph's, up to 500 characters, with a hard
///   break read as "\n". The part of a match that is already in the note must equal the
///   note's text there, where a hard break reads as nothing. So `"` right after a hard
///   break is `”`: the opening rule matches "\n\"", fails that check, and the closing rule
///   matches.
/// - Backspace straight after a rule (nothing typed, no caret move) undoes it and leaves
///   what was typed (`undoInputRule`).
///
/// iOS's own smart quotes, smart dashes and smart insert are turned off in the text view,
/// so these rules are the only ones. Autocorrect, spell check and dictation still work.
public enum SmartTypography {
    struct Rule {
        let pattern: NSRegularExpression
        let replacement: String
    }

    private static let space = PasteText.jsWhitespace

    static let rules: [Rule] = [
        Rule(pattern: regex(#"\.\.\.\z"#), replacement: "…"),
        Rule(pattern: regex(#"--\z"#), replacement: "—"),
        Rule(pattern: regex("(^|[\(space)(\\[{])\"\\z"), replacement: "“"),
        Rule(pattern: regex("\"\\z"), replacement: "”"),
        Rule(pattern: regex("(^|[\(space)(\\[{])'\\z"), replacement: "‘"),
        Rule(pattern: regex("'\\z"), replacement: "’"),
    ]

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }

    /// The characters a rule can end on. Typing anything else never runs a rule.
    static let triggers: Set<unichar> = [0x2E, 0x2D, 0x22, 0x27]

    /// What a rule does: replace `range` (in the storage, after the typed text went in)
    /// with `text`.
    public struct Match: Equatable, Sendable {
        public let range: NSRange
        public let text: String
    }
}

extension EditorEngine {
    /// The rule that typing `text` over `selection` sets off, or nil. The storage is not
    /// changed. The match's range is in the storage as it will be once `text` is in.
    public func smartTypographyMatch(typing text: String, over selection: NSRange) -> SmartTypography.Match? {
        let typed = text as NSString
        guard typed.length > 0, SmartTypography.triggers.contains(typed.character(at: typed.length - 1)) else { return nil }
        let string = self.string
        let paragraph = self.paragraph(at: selection.location)
        // No input rule runs in a code block (171-3).
        guard blockKind(of: paragraph).holdsMarks else { return nil }
        let offset = selection.location - paragraph.content.location
        // Tiptap runs no input rule beside inline code: when the node before the caret, or
        // at a paragraph's start the node after it, has a mark with `code` in its spec.
        // The marks the typed text takes do not matter (171-1).
        if offset > 0 {
            if EditorText.marks(at: selection.location - 1, in: storage).contains(.code) { return nil }
        } else if paragraph.content.length > 0, EditorText.marks(at: selection.location, in: storage).contains(.code) {
            return nil
        }
        let windowStart = max(0, offset - 500)
        let before = string.substring(with: NSRange(location: paragraph.content.location + windowStart, length: offset - windowStart))
        // Tiptap's text before the caret reads a hard break as "\n" (its `renderText`).
        let textBefore = (before.replacingOccurrences(of: EditorText.hardBreakString, with: "\n") + text) as NSString

        for rule in SmartTypography.rules {
            guard let match = rule.pattern.firstMatch(in: textBefore as String, range: NSRange(location: 0, length: textBefore.length)) else { continue }
            let matchedInNote = match.range.length - typed.length
            if matchedInNote > 0 {
                // `matchesDocument`: the note's own text, where a hard break reads as
                // nothing, must be the matched text.
                let start = offset - matchedInNote
                guard start >= 0 else { continue }
                let noteText = string.substring(with: NSRange(location: paragraph.content.location + start, length: matchedInNote))
                    .replacingOccurrences(of: EditorText.hardBreakString, with: "")
                let matched = textBefore.substring(with: NSRange(location: match.range.location, length: matchedInNote))
                guard noteText.utf16.elementsEqual(matched.utf16) else { continue }
            }
            var prefix = ""
            if match.numberOfRanges > 1, match.range(at: 1).location != NSNotFound {
                prefix = textBefore.substring(with: match.range(at: 1))
            }
            let from = selection.location - matchedInNote
            return SmartTypography.Match(
                range: NSRange(location: from, length: matchedInNote + typed.length),
                text: prefix + rule.replacement
            )
        }
        return nil
    }

    /// Typing `text` over `selection` with Smart typography on: the text goes in as typed,
    /// then a rule, if one matches, replaces its match. Returns the caret, and whether a
    /// rule ran. The app records each half as its own undo step, as Tiptap does.
    ///
    /// `afterTyping` runs between the two halves, with the caret after the typed text.
    ///
    /// The block input rules (`> `, three backticks, `---`) run the same way, whether or
    /// not Smart typography is on (171-3). A Smart typography rule that matches goes first.
    @discardableResult
    public func typeWithSmartTypography(_ text: String, over selection: NSRange, marks: EditableMarks, smartTypography: Bool = true, afterTyping: (Int) -> Void = { _ in }) -> (caret: Int, ruleRan: Bool) {
        let match = smartTypography ? smartTypographyMatch(typing: text, over: selection) : nil
        let blockMatch = match == nil ? blockInputRuleMatch(typing: text, over: selection) : nil
        let start = EditorText.graphemeAligned(selection, in: string).location
        let typedCaret = replace(selection, with: text, marks: marks)
        if let blockMatch {
            afterTyping(typedCaret)
            let before = snapshot()
            let caret = applyBlockInputRule(blockMatch.rule, range: blockMatch.range)
            smartRuleUndo = SmartRuleUndo(snapshot: before, caretBefore: typedCaret, caretAfter: caret)
            return (caret, true)
        }
        guard let match else {
            applyLinkRules(inserted: NSRange(location: start, length: typedCaret - start), changed: NSRange(location: start, length: typedCaret - start))
            return (typedCaret, false)
        }
        afterTyping(typedCaret)
        let before = snapshot()
        let caret = replace(match.range, with: match.text, marks: marks)
        // The web runs the rule in the same transaction as the typing, so its link rules
        // see the replacement only (171-2).
        let replaced = NSRange(location: match.range.location, length: caret - match.range.location)
        applyLinkRules(inserted: replaced, changed: replaced)
        smartRuleUndo = SmartRuleUndo(snapshot: before, caretBefore: typedCaret, caretAfter: caret)
        return (caret, true)
    }

    /// Whether typing `text` over `selection` sets off a rule: a Smart typography rule
    /// when it is on, or a block input rule.
    public func typingSetsOffRule(_ text: String, over selection: NSRange, smartTypography: Bool) -> Bool {
        (smartTypography && smartTypographyMatch(typing: text, over: selection) != nil)
            || blockInputRuleMatch(typing: text, over: selection) != nil
    }

    /// Whether Backspace with this caret undoes the rule that just ran.
    public func canUndoSmartTypography(at caret: NSRange) -> Bool {
        guard let undo = smartRuleUndo else { return false }
        return caret.length == 0 && caret.location == undo.caretAfter
    }

    /// Backspace straight after a rule: puts back what was typed. Returns the caret, or
    /// nil when there is nothing to undo here.
    public func undoSmartTypography(at caret: NSRange) -> Int? {
        guard canUndoSmartTypography(at: caret), let undo = smartRuleUndo else { return nil }
        restore(undo.snapshot)
        smartRuleUndo = nil
        return undo.caretBefore
    }

    /// Forgets the last rule, so Backspace deletes as usual. Any other edit or a caret
    /// move does this (Tiptap clears its undoable rule on any change of selection or text).
    public func forgetSmartTypography() {
        smartRuleUndo = nil
    }
}

/// The state Backspace needs to undo the last rule.
struct SmartRuleUndo {
    let snapshot: EditorEngine.Snapshot
    let caretBefore: Int
    let caretAfter: Int
}
