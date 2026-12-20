import Foundation

// Links in the editor (171-2).
//
// The web's rules are Tiptap's Link extension, configured in `RichTextEditor.tsx` with
// `openOnClick: false` and its defaults otherwise: the mark is inclusive (text typed at
// its end joins it), Enter and a hard break do not carry it (`keepOnSplit: false`), and
// ArrowRight at the end of a paragraph steps out of it (`exitable`). Two of its plugins
// run after an edit that inserts text: `unlinkTrailingWhitespace` and `autolink`. The
// popover's Save and Remove are `applyLink` and `removeLink` in `src/editor/linkAddress.ts`.
// `scripts/note-html-corpus.mjs` records each of these on the web (`linkEdit/`,
// `autolink/`, `linkPaste/`), and `EditorListCorpusTests` replays them here.
//
// iOS never writes a link its own gate would not open again: a target that fails
// `LinkHref.isKeptByWeb` is not made into a link here, where the web might.

/// The link the Link sheet works on: the selection, widened to the whole link it starts
/// in, and that link's target. The web's popover does the same (`extendMarkRange`).
public struct EditorLinkTarget: Equatable, Sendable {
    public let selection: NSRange
    /// The link there, when the sheet should offer Change, Remove and Open.
    public let href: String?
}

extension EditorEngine {
    // MARK: The link at the selection

    /// Tiptap's `getMarkRange`: the link on the character after `location`, or else on
    /// the one before it, and the whole run of that link around it in the paragraph.
    public func linkRange(at location: Int) -> (range: NSRange, href: String)? {
        let content = paragraph(at: location).content
        var seed: Int?
        if location < NSMaxRange(content), EditorText.marks(at: location, in: storage).link != nil {
            seed = location
        } else if location > content.location, EditorText.marks(at: location - 1, in: storage).link != nil {
            seed = location - 1
        }
        guard let seed, let href = EditorText.marks(at: seed, in: storage).link else { return nil }
        var start = seed
        while start > content.location, EditorText.marks(at: start - 1, in: storage).link == href { start -= 1 }
        var end = seed + 1
        while end < NSMaxRange(content), EditorText.marks(at: end, in: storage).link == href { end += 1 }
        return (NSRange(location: start, length: end - start), href)
    }

    /// What the Link button works on. A caret or selection inside one link becomes that
    /// whole link (`extendMarkRange('link')`); the link counts when Tiptap's `isActive`
    /// would say so.
    public func linkTarget(for selection: NSRange) -> EditorLinkTarget {
        var selection = EditorText.graphemeAligned(selection, in: string)
        if let found = linkRange(at: selection.location),
           found.range.location <= selection.location, NSMaxRange(found.range) >= NSMaxRange(selection) {
            selection = found.range
        }
        if selection.length == 0 {
            return EditorLinkTarget(selection: selection, href: typingState(at: selection).marks.link)
        }
        guard rangeHasLink(in: selection) else { return EditorLinkTarget(selection: selection, href: nil) }
        var href: String?
        for index in selection.location..<NSMaxRange(selection) {
            if let link = EditorText.marks(at: index, in: storage).link { href = link; break }
        }
        return EditorLinkTarget(selection: selection, href: href)
    }

    /// Tiptap's `isMarkActive` for the link: every character of text in the range is
    /// linked or is inline code (which excludes links), and some of it is linked.
    public func rangeHasLink(in range: NSRange) -> Bool {
        let string = self.string
        var counted = 0
        var matched = 0
        var excluded = 0
        var index = range.location
        let end = min(NSMaxRange(range), string.length)
        while index < end {
            let unit = string.character(at: index)
            let marks = EditorText.marks(at: index, in: storage)
            if unit == EditorText.paragraphSeparator || (unit == EditorText.hardBreak && marks.isEmpty) {
                index += 1
                continue
            }
            counted += 1
            if marks.link != nil {
                matched += 1
            } else if marks.contains(.code) {
                excluded += 1
            } else {
                return false
            }
            index += 1
        }
        return counted > 0 && matched > 0
    }

    // MARK: Save and Remove

    /// Save in the Link sheet, with an address `LinkAddress.parse` returned. With a caret
    /// and no link, the address goes in as linked text and the caret after it. Otherwise
    /// every character of the selection takes the link, hard breaks included and inline
    /// code left out, and the selection stays. Returns the new selection.
    @discardableResult
    public func applyLink(_ address: String, at target: EditorLinkTarget) -> NSRange {
        guard LinkHref.isKeptByWeb(address) else { return target.selection }
        let selection = target.selection
        if selection.length == 0 {
            if target.href != nil {
                // A link chosen for the next typed text only (Tiptap's `setMark` with a caret).
                pending = (selection.location, typingState(at: selection).marks.withLink(address))
                return selection
            }
            let caret = replace(selection, with: address, marks: .link(address))
            return NSRange(location: caret, length: 0)
        }
        setLink(address, over: selection)
        return selection
    }

    /// Remove in the Link sheet: the selection loses its link, and no character changes.
    /// Returns the selection, which stays.
    @discardableResult
    public func removeLink(at target: EditorLinkTarget) -> NSRange {
        let selection = target.selection
        if selection.length == 0 {
            if let pending, pending.location == selection.location {
                self.pending = (selection.location, pending.marks.withoutLink)
            } else if typingState(at: selection).marks.link != nil {
                pending = (selection.location, typingState(at: selection).marks.withoutLink)
            }
            return selection
        }
        setLink(nil, over: selection)
        return selection
    }

    /// Sets or clears the link on every character of the range but `\n`. Code keeps no
    /// link (`EditableMarks.adding`).
    func setLink(_ href: String?, over range: NSRange) {
        let range = EditorText.graphemeAligned(range, in: string)
        guard range.length > 0 else { return }
        storage.beginEditing()
        var index = range.location
        while index < NSMaxRange(range) {
            // Code holds no link (171-3).
            let holder = paragraph(at: index)
            if !blockKind(of: holder).holdsMarks {
                index = max(index + 1, NSMaxRange(holder.full))
                continue
            }
            let piece = EditorText.markRun(at: index, in: storage, within: NSIntersectionRange(range, holder.full))
            let marks = EditorText.marks(at: index, in: storage)
            let changed = href.map { marks.adding(.link($0)) } ?? marks.withoutLink
            if changed != marks { EditorText.setMarks(changed, range: piece, in: storage) }
            index = NSMaxRange(piece)
        }
        normalize(range)
        storage.endEditing()
        pending = nil
    }

    // MARK: The rules after inserted text

    /// Text typed through UIKit has gone in at `inserted`: run the link rules the web runs
    /// after typing. They change marks only, never a character, so the caret stays.
    public func applyLinkRules(afterTyping inserted: NSRange) {
        applyLinkRules(inserted: inserted, changed: inserted)
    }

    /// Typing that the engine does itself (text across paragraphs, dictation with a line
    /// break): `replace`, then the link rules. Returns the caret.
    @discardableResult
    public func type(_ text: String, over range: NSRange, marks: EditableMarks) -> Int {
        let start = EditorText.graphemeAligned(range, in: string).location
        let caret = replace(range, with: text, marks: marks)
        applyLinkRules(inserted: NSRange(location: start, length: caret - start), changed: NSRange(location: start, length: caret - start))
        return caret
    }

    /// Tiptap's Link plugins after an edit that inserted text at `inserted`, changing
    /// `changed`: first `unlinkTrailingWhitespace`, then `autolink`.
    func applyLinkRules(inserted: NSRange?, changed: NSRange) {
        let length = string.length
        guard changed.location <= length, NSMaxRange(changed) <= length else { return }
        storage.beginEditing()
        defer { storage.endEditing() }
        if let inserted, inserted.length > 0 { unlinkTrailingWhitespace(inserted) }
        autolink(changed)
    }

    /// `unlinkTrailingWhitespace`: whitespace typed or pasted at the end of a link does
    /// not join it, unless the link goes on after it.
    private func unlinkTrailingWhitespace(_ range: NSRange) {
        let string = self.string
        let end = NSMaxRange(range)
        let content = paragraph(at: end).content
        // The node before the end must be text: not the start of a paragraph, not a hard break.
        guard end > content.location, string.character(at: end - 1) != EditorText.hardBreak else { return }
        var from = end
        while from > range.location {
            let unit = string.character(at: from - 1)
            guard unit != EditorText.hardBreak, unit != EditorText.paragraphSeparator, Self.isLinkWhitespace(unit) else { break }
            from -= 1
        }
        guard from < end else { return }
        let links = Set((from..<end).compactMap { EditorText.marks(at: $0, in: storage).link })
        guard !links.isEmpty else { return }
        if end < NSMaxRange(content), let after = EditorText.marks(at: end, in: storage).link, links.contains(after) { return }
        for index in from..<end {
            let marks = EditorText.marks(at: index, in: storage)
            if marks.link != nil { EditorText.setMarks(marks.withoutLink, range: NSRange(location: index, length: 1), in: storage) }
        }
    }

    /// `autolink`: when an edit ends in whitespace, or splits a paragraph, the last word
    /// before it becomes a link if linkify reads it as one.
    private func autolink(_ changed: NSRange) {
        let string = self.string
        let first = paragraph(at: changed.location)
        let last = paragraph(at: NSMaxRange(changed))
        let textEnd: Int
        if first.content.location != last.content.location {
            // More than one paragraph changed (Enter, a paste of paragraphs): the whole
            // first one.
            textEnd = NSMaxRange(first.content)
        } else {
            guard changed.length > 0 else { return }
            let unit = string.character(at: NSMaxRange(changed) - 1)
            guard unit == EditorText.hardBreak || unit == EditorText.paragraphSeparator || Self.isLinkWhitespace(unit) else { return }
            textEnd = NSMaxRange(changed)
        }
        let start = first.content.location
        guard textEnd > start, blockKind(of: first).holdsMarks else { return }
        // A hard break reads as a space.
        let units = (start..<textEnd).map { index -> unichar in
            let unit = string.character(at: index)
            return unit == EditorText.hardBreak ? 0x20 : unit
        }
        guard let wordEnd = units.lastIndex(where: { !Self.isLinkWhitespace($0) }).map({ $0 + 1 }) else { return }
        var wordStart = wordEnd - 1
        while wordStart > 0, !Self.isLinkWhitespace(units[wordStart - 1]) { wordStart -= 1 }
        let word = String(utf16CodeUnits: Array(units[wordStart..<wordEnd]), count: wordEnd - wordStart)
        let tokens = Linkify.tokenize(word)
        guard Autolink.isValidLinkStructure(tokens) else { return }
        for token in tokens where token.isLink {
            let range = NSRange(location: start + wordStart + token.start, length: token.end - token.start)
            guard range.length > 0, NSMaxRange(range) <= string.length else { continue }
            let marks = (range.location..<NSMaxRange(range)).map { EditorText.marks(at: $0, in: storage) }
            guard !marks.contains(where: { $0.contains(.code) }),
                  LinkHref.tiptapAllows(token.value), Autolink.shouldAutoLink(token.value),
                  !marks.contains(where: { $0.link != nil }),
                  LinkHref.isKeptByWeb(token.href) else { continue }
            for index in range.location..<NSMaxRange(range) {
                let current = EditorText.marks(at: index, in: storage)
                EditorText.setMarks(current.adding(.link(token.href)), range: NSRange(location: index, length: 1), in: storage)
            }
        }
    }

    static func isLinkWhitespace(_ unit: unichar) -> Bool {
        Unicode.Scalar(unit).map(LinkHref.isLinkWhitespace) ?? false
    }

    // MARK: Leaving a mark at the end of a paragraph

    /// ArrowRight at the very end of a paragraph whose text ends in inline code or a link:
    /// Tiptap's `exitable` marks (`Mark.handleExit`) type a space with that mark taken
    /// off, so what comes next is plain. Returns the caret after the space, or nil when
    /// this is not that place and the arrow should move the caret as usual.
    public func exitMark(at selection: NSRange) -> Int? {
        guard canExitMark(at: selection) else { return nil }
        var marks = typingState(at: selection).marks
        let before = EditorText.marks(at: selection.location - 1, in: storage)
        if before.contains(.code) {
            marks = marks.subtracting(.code)
        } else {
            marks = marks.withoutLink
        }
        let caret = replace(selection, with: " ", marks: marks)
        applyLinkRules(inserted: NSRange(location: selection.location, length: 1), changed: NSRange(location: selection.location, length: 1))
        return caret
    }

    /// Whether `exitMark` would type its space here.
    public func canExitMark(at selection: NSRange) -> Bool {
        guard selection.length == 0 else { return false }
        let paragraph = self.paragraph(at: selection.location)
        guard selection.location == NSMaxRange(paragraph.content), paragraph.content.length > 0 else { return false }
        let marks = EditorText.marks(at: selection.location - 1, in: storage)
        return marks.contains(.code) || marks.link != nil
    }
}

/// Tiptap's autolink checks that are not linkify's.
enum Autolink {
    /// `isValidLinkStructure`: one link, or a link in `()` or `[]`.
    static func isValidLinkStructure(_ tokens: [Linkify.Match]) -> Bool {
        if tokens.count == 1 { return tokens[0].isLink }
        if tokens.count == 3, tokens[1].isLink {
            return ["()", "[]"].contains(tokens[0].value + tokens[2].value)
        }
        return false
    }

    /// The Link extension's default `shouldAutoLink`: a URL with a scheme links; one
    /// without links only when its host has a dot and is not an IPv4 address.
    static func shouldAutoLink(_ url: String) -> Bool {
        let scalars = Array(url.unicodeScalars)
        // `/^[a-z][a-z0-9+.-]*:/i`, and `://` after it for `hasProtocol`.
        var schemeEnd: Int?
        if let first = scalars.first, isASCIILetter(first) {
            var index = 1
            while index < scalars.count, isASCIILetter(scalars[index]) || isASCIIDigit(scalars[index]) || "+.-".unicodeScalars.contains(scalars[index]) {
                index += 1
            }
            if index < scalars.count, scalars[index] == ":" { schemeEnd = index }
        }
        if let schemeEnd {
            let rest = scalars[(schemeEnd + 1)...]
            let hasProtocol = rest.starts(with: ["/", "/"])
            if hasProtocol || !url.contains("@") { return true }
        }
        let withoutUserinfo = url.contains("@") ? (url.components(separatedBy: "@").last ?? url) : url
        let hostname = String(withoutUserinfo.unicodeScalars.prefix { !"/?#:".unicodeScalars.contains($0) })
        if isIPv4Like(hostname) { return false }
        return hostname.contains(".")
    }

    /// `/^\d{1,3}(\.\d{1,3}){3}$/`, with ASCII digits as in JavaScript.
    private static func isIPv4Like(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            (1...3).contains(part.unicodeScalars.count) && part.unicodeScalars.allSatisfy(isASCIIDigit)
        }
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    private static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
        ("0"..."9").contains(scalar)
    }
}
