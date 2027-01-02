#if DEBUG
import CoreText
import PDFKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import YidhanCore

/// The editor checks that need a real `UITextView` on TextKit 2, run in the app on the
/// simulator. `swift test` covers the rules (`YidhanCore/Tests/.../Editor/`); this covers
/// what UIKit adds: its own selection and scrolling, the input method's marked text,
/// its undo stack, and layout on a long note.
///
///     xcrun simctl launch --console-pty <device> com.yidhan.app -EditorSelfCheck
///
/// Each check prints `EDITOR-SELF-CHECK PASS name` or `FAIL name: detail`. The last line
/// is `EDITOR-SELF-CHECK DONE passed=N failed=M`, and the app exits with 1 if any
/// failed. Typing goes the way the keyboard sends it: the delegate first, then
/// `insertText` or `deleteBackward` (167-1 RESULTS.md, finding 3).
struct EditorSelfCheckScreen: View {
    @State private var host = SelfCheckHost()
    @State private var lines: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            HostView(host: host).frame(height: 420)
            List(lines, id: \.self) { Text(verbatim: $0).font(.caption2.monospaced()) }
        }
        .task {
            let runner = EditorSelfCheck(host: host.view) { line in
                print(line)
                lines.append(line)
            }
            let failed = await runner.run()
            try? await Task.sleep(for: .milliseconds(300))
            exit(failed == 0 ? 0 : 1)
        }
    }
}

@MainActor
final class SelfCheckHost {
    let view = UIView()
}

private struct HostView: UIViewRepresentable {
    let host: SelfCheckHost
    func makeUIView(context: Context) -> UIView { host.view }
    func updateUIView(_ view: UIView, context: Context) {}
}

@MainActor
struct EditorSelfCheck {
    let host: UIView
    let log: (String) -> Void

    private final class Tally { var passed = 0; var failed = 0 }
    private let tally = Tally()

    // MARK: Running

    func run() async -> Int {
        try? await Task.sleep(for: .milliseconds(300))
        await check("open then close with no edit, every editable corpus case", noEditCorpus)
        await check("caret, selection, scroll and a mark with nothing typed", caretSelectionScrollAndMark)
        await check("marked text is not a change until committed", markedText)
        await check("typing then deleting reads unchanged", typeThenDelete)
        await check("each edit is its own undo step, typing included", undoSteps)
        await check("undo back to the opened state reads unchanged", undoToOpened)
        await check("bold at a paragraph end does not reach the next", boldDoesNotLeak)
        await check("toolbar heading, bold and italic", toolbarCommands)
        await check("each command is in the bar or the panel, once, and the panel opens and closes", morePanel)
        await check("the empty note's words show only while it is empty", emptyNoteWords)
        await check("every named font is in the bundle, and scales with Dynamic Type", bundledFonts)
        await check("serif lines are Newsreader's height, in the reader, the editor and the title; code keeps its own", serifLines)
        await check("the writer's words and headings are the serif, the interface the sans, each with its own line", fontRoles)
        await check("list bullets are Newsreader's disc in the accent colour; numbers keep the text's size and lining digits", bulletsAndNumbers)
        await check("underline, strike, inline code and highlight: drawn as the reader draws them", marksDrawn)
        await check("the four marks from the toolbar and the shortcuts, one undo step each", marksToolbarAndShortcuts)
        await check("marks at a caret, over code, after a deleted selection, and leaving code", marksAtTheEdges)
        await check("pasted rich text keeps the four marks and nothing outside the subset", marksPasted)
        await check("links: drawn as the reader draws them, read as links, never opened by a tap", linksDrawn)
        await check("links: the Link sheet links, changes and removes in one undo step each", linkSheet)
        await check("links: typing at the edge, a space, autolink, ArrowRight and Command-K", linkTyping)
        await check("quotes, code blocks and rules: the toolbar, one undo step each", blockCommands)
        await check("quotes, code blocks and rules: input rules, keys, and a rule as an atom", blockTyping)
        await check("quotes, code blocks and rules: drawn as the reader draws them, read by VoiceOver", blocksDrawn)
        await check("alignment: each one drawn where the reader puts it", alignmentDrawn)
        await check("long list items: blocks at the item's indent, no marker, bars and boxes past it", longItemsDrawn)
        await check("long list items: Return, Backspace and the Rule button inside an item", longItemsEdited)
        await check("a heading command changes only the caret's block", headingOnlyCaretBlock)
        await check("unicode keeps its bytes and carets snap", unicode)
        await check("lists edited only in a paragraph come back byte for byte", listsUntouched)
        await check("a 5,000-paragraph note keeps the caret visible while typing", longNote)
        await check("list keys through the keyboard's paths", listKeys)
        await check("Tab nests and Shift-Tab lifts, from the hardware keys", tabKeys)
        await check("nested lists: markers, indent, and the Indent and Outdent buttons", nestedLists)
        await check("list commands from the toolbar", listCommands)
        await check("every list key and command undoes in one step, byte for byte", listUndo)
        await check("markers renumber after insert, delete, split and join", listMarkers)
        await check("list text inset and marker colour match the reader", listInsetAndColour)
        await check("marked text in a list item is not split until committed", listMarkedText)
        await check("an empty last list item shows its marker", trailingMarker)
        await check("a tap on a task box ticks it in one undo step; a tap on the text does not", checkboxTap)
        await check("checklists: the toolbar button, boxes in the margin, ticked text struck", checklistLook)
        await check("an empty last task item is faded inside a ticked item, and only there", trailingBoxFade)
        await check("reader list items sit a list item's spacing apart, plus 0.1rem for tasks; no marker or box sets a row's height", readerTaskSpacing)
        await check("Return in the middle of a 2,000-item list", longList)
        await check("paste reads HTML, RTF and text into the v1 subset in one undo step", pasteFromPasteboard)
        await check("paste and drop into a view that is not editable change nothing", pasteWhenNotEditable)
        await check("a drop is plain text, one undo step", dropIsPlainText)
        await check("Smart typography on typing, never on paste or open", smartTypographyChecks)
        await check("undo after an outside replacement cannot bring the old text back", undoAfterReplacement)
        await check("the three note screens: only an editable note takes input or saves", noteScreenStates)
        await check("title Return moves to the body, a pasted newline stays", titleField)
        await check("a failed save keeps the words, Retry saves the newer text, close asks", failedSaveScreen)
        await check("a title still composing is saved on close", titleComposingOnClose)
        await check("the status line knows when a word is composed, in the title and the body", composingIsKnown)
        await check("composing text is committed before Retry, Copy, background, lock and close", composingBeforeEverySave)
        await check("the failed-save banner comes back on every failed save after Copy", bannerAfterCopy)
        await check("Smart typography: none while composing, none after Undo, breaks first", smartTypographyEdges)
        await check("blank HTML on the pasteboard falls through to the text", blankHTMLPaste)
        await check("select all, then type, in a note with every block; undo", selectAllThenType)
        await check("select all, then delete; undo", selectAllThenDelete)
        await check("select all, then paste plain text; undo", selectAllThenPaste)
        await check("a selection across numbered items, typed over; undo", selectionAcrossNumberedItemsTyped)
        await check("select all in an empty note, then type; undo", selectAllInEmptyNoteThenType)
        await check("a locked, unreadable or closed note offers no copy, PDF or print", nothingToShare)
        await check("the share menu's copy leaves the failed-save banner up", sharingAfterAFailedSave)
        await check("a PDF holds the words on screen, every block, and only safe links", pdfContent)
        await check("a long note's PDF keeps every line, and headings with their text", pdfPages)
        await check("sharing writes no file", sharingWritesNoFile)
        await check("the share sheet closes when its request or its screen goes", shareSheetGoesWithItsScreen)
        log("EDITOR-SELF-CHECK DONE passed=\(tally.passed) failed=\(tally.failed)")
        return tally.failed
    }

    private struct Failure: Error, CustomStringConvertible { let description: String }

    /// A font the bundle lacks draws as the system font with no error, so each name is
    /// asked for and the answer's own name is read back. Then the cases the font change
    /// must not reach: code is still Courier Prime, and every face still grows with
    /// Dynamic Type.
    private func bundledFonts() async throws -> String? {
        for name in AppFonts.serifNames + AppFonts.sansNames + AppFonts.monoNames {
            guard let font = UIFont(name: name, size: 19) else { throw Failure(description: "\(name) is not in the bundle") }
            try expect(font.fontName == name, "asked for \(name), got \(font.fontName)")
        }
        let large = UITraitCollection(preferredContentSizeCategory: .large)
        let largest = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraExtraExtraLarge)
        for role in [ReadingFonts.Role.body, .heading1, .heading2, .heading3, .blockquote, .codeBlock] {
            let plain = ReadingFonts.uiFont(role, bold: false, italic: false, traits: large)
            let family = role == .codeBlock ? "CourierPrime" : "Piazzolla"
            try expect(plain.fontName.hasPrefix(family), "\(role) draws in \(plain.fontName)")
            try expect(abs(plain.pointSize - role.baseSize) < 0.01, "\(role) is \(plain.pointSize)pt at the default size, not \(role.baseSize)")
            let code = ReadingFonts.uiFont(role, bold: false, italic: false, code: true, traits: large)
            try expect(code.fontName.hasPrefix("CourierPrime"), "code in \(role) draws in \(code.fontName)")
            let grown = ReadingFonts.uiFont(role, bold: true, italic: true, traits: largest)
            try expect(grown.pointSize > role.baseSize * 1.3, "\(role) is \(grown.pointSize)pt at the largest size")
            try expect(grown.fontName.hasPrefix(family), "\(role) at the largest size draws in \(grown.fontName)")
        }
        // The fonts built by hand outside `ReadingFonts`.
        let title = NoteTitleTextView.titleFont
        try expect(title.fontName == AppFonts.regularName, "the title field draws in \(title.fontName)")
        let bar = AppFonts.uiFont(AppFonts.semiboldName, size: AppFonts.barTitleSize, style: .headline)
        try expect(bar.fontName == AppFonts.semiboldName, "the bar title draws in \(bar.fontName)")
        return "\(AppFonts.serifNames.count + AppFonts.sansNames.count + AppFonts.monoNames.count) faces"
    }

    /// Piazzolla's bullet is 0.176 em across, against Newsreader's 0.248, so it is drawn
    /// larger and lower (`AppFonts.bulletFit`). Read from the glyph, not from pixels:
    /// the disc's size and centre in every serif face, and in the editor's drawing,
    /// which is the font and drop the reader's marker takes too.
    private func bulletsAndNumbers() async throws -> String? {
        func discBounds(_ font: UIFont) throws -> CGRect {
            let ct = font as CTFont
            var character: UniChar = 0x2022
            var glyph: CGGlyph = 0
            guard CTFontGetGlyphsForCharacters(ct, &character, &glyph, 1) else { throw Failure(description: "\(font.fontName) has no bullet") }
            var bounds = CGRect.zero
            CTFontGetBoundingRectsForGlyphs(ct, .default, &glyph, &bounds, 1)
            return bounds
        }
        for face in AppFonts.serifNames {
            let fit = AppFonts.bulletFit(face: face)
            guard let font = UIFont(name: face, size: 17 * fit.scale) else { throw Failure(description: "\(face) missing") }
            let disc = try discBounds(font)
            try expect(abs(disc.width - AppFonts.bulletDiameter * 17) < 0.2, "\(face): the bullet is \(disc.width)pt across at 17pt, want \(AppFonts.bulletDiameter * 17)")
            try expect(abs(disc.midY - fit.drop * 17 - AppFonts.bulletCentre * 17) < 0.2, "\(face): the bullet's centre is \(disc.midY - fit.drop * 17)pt up, want \(AppFonts.bulletCentre * 17)")
        }

        let c = try await editor("<ul><li><p>dot</p></li></ul><ol><li><p>one</p></li></ol>")
        guard let layout = c.textView.textLayoutManager else { throw Failure(description: "no layout manager") }
        var markers: [ListItemLayoutFragment.Marker] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            if let item = fragment as? ListItemLayoutFragment, let marker = item.marker { markers.append(marker) }
            return true
        }
        let traits = c.textView.traitCollection
        let accent = EditorStyle.marker.resolvedColor(with: traits)
        guard let bullet = markers.first(where: { $0.label == EditorStyle.bulletLabel }),
              let number = markers.first(where: { $0.label == "1." }),
              let bulletText = bullet.drawing.text, let numberText = number.drawing.text
        else { throw Failure(description: "markers \(markers.map(\.label))") }
        let textSize = c.style.font(for: .bulletItem(list: 1), marks: []).pointSize
        guard let bulletFont = bulletText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont else { throw Failure(description: "the bullet has no font") }
        let disc = try discBounds(bulletFont)
        let drop = bulletFont.ascender - bullet.drawing.ascent
        try expect(abs(disc.width - AppFonts.bulletDiameter * textSize) < 0.3, "the editor's bullet is \(disc.width)pt across beside \(textSize)pt text")
        try expect(abs(disc.midY - drop - AppFonts.bulletCentre * textSize) < 0.3, "the editor's bullet is centred \(disc.midY - drop)pt up beside \(textSize)pt text")
        let bulletColour = (bulletText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)?.resolvedColor(with: traits)
        try expect(bulletColour == accent, "the bullet is \(String(describing: bulletColour))")

        // Numbers are untouched: the text's size, the accent colour, tabular lining digits.
        guard let numberFont = numberText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont else { throw Failure(description: "the number has no font") }
        try expect(abs(numberFont.pointSize - textSize) < 0.01, "the number is \(numberFont.pointSize)pt beside \(textSize)pt text")
        try expect(abs(number.drawing.ascent - numberFont.ascender) < 0.01, "the number is moved off the baseline")
        let numberColour = (numberText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor)?.resolvedColor(with: traits)
        try expect(numberColour == accent, "the number is \(String(describing: numberColour))")
        let features = numberFont.fontDescriptor.object(forKey: .featureSettings) as? [[UIFontDescriptor.FeatureKey: Int]] ?? []
        try expect(features.contains { $0[.type] == kNumberSpacingType && $0[.selector] == kMonospacedNumbersSelector }, "the number's digits are not of one width: \(features)")
        for digit in "0123456789" {
            var character = UniChar(digit.unicodeScalars.first!.value)
            var glyph: CGGlyph = 0
            CTFontGetGlyphsForCharacters(numberFont as CTFont, &character, &glyph, 1)
            var bounds = CGRect.zero
            CTFontGetBoundingRectsForGlyphs(numberFont as CTFont, .default, &glyph, &bounds, 1)
            try expect(bounds.minY > -0.03 * numberFont.pointSize && bounds.maxY > 0.55 * numberFont.pointSize, "\(digit) is not a lining figure: \(bounds)")
        }
        return String(format: "bullet %.1fpt across, centred %.1fpt up, beside %.0fpt text", disc.width, disc.midY - drop, textSize)
    }

    /// Piazzolla's own line is 1.42 em; the app draws it at `AppFonts.serifLineHeight`
    /// (19/17), the line Newsreader gave 2pt larger. Checked where it is set and where
    /// it must not reach. If `_lineHeightMultiple` stopped working in an iOS release,
    /// the SwiftUI heights here would come out at the font's own line.
    private func serifLines() async throws -> String? {
        let line = AppFonts.serifLineHeight
        try expect(AppFonts.serifLineMultiple > 0.7 && AppFonts.serifLineMultiple < 0.85, "multiple \(AppFonts.serifLineMultiple)")
        func height(_ view: some View, width: CGFloat = 390) -> CGFloat {
            UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
        }
        let long = String(repeating: "Several words that wrap ", count: 6)
        var notes: [String] = []
        for size in [DynamicTypeSize.large, .accessibility5] {
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
            let points = UIFontMetrics(forTextStyle: .body).scaledValue(for: AppFonts.bodySize, compatibleWith: traits)
            let serif = AppFont.serif(size: AppFonts.bodySize, relativeTo: .body)
            let one = height(Text(verbatim: "Hello").font(serif).dynamicTypeSize(size))
            let three = height(Text(verbatim: long).font(serif).lineLimit(3).dynamicTypeSize(size))
            try expect(abs(one - points * line) < 1.5, "\(size): one line is \(one)pt, want \(points * line)")
            try expect(abs((three - one) / 2 - points * line) < 1.5, "\(size): lines are \((three - one) / 2)pt apart, want \(points * line)")
            // Should not reach: Courier Prime keeps its own line.
            let mono = ReadingFonts.uiFont(.codeBlock, bold: false, italic: false, traits: traits)
            let code = height(Text(verbatim: "Hello").font(ReadingFonts.font(.codeBlock)).naturalLines().serifLines().dynamicTypeSize(size))
            try expect(code >= mono.lineHeight - 1, "\(size): a code line is \(code)pt, its font's own is \(mono.lineHeight)")
            notes.append("\(size): \(one)pt, \((three - one) / 2)pt apart")
        }

        // The editor: a wrapped paragraph's lines sit the reader's distance apart, and
        // the caret is no taller than a line.
        let c = try await editor("<p>\(long)</p>")
        guard let layout = c.textView.textLayoutManager else { throw Failure(description: "no layout manager") }
        var lines: [CGRect] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            for l in fragment.textLineFragments {
                lines.append(l.typographicBounds.offsetBy(dx: 0, dy: fragment.layoutFragmentFrame.minY))
            }
            return true
        }
        try expect(lines.count >= 3, "the paragraph laid out \(lines.count) lines")
        let em = c.style.em
        let pitch = lines[2].minY - lines[1].minY
        let wanted = em * line + c.style.lineSpacing(for: .paragraph)
        try expect(abs(pitch - wanted) < 1, "editor lines are \(pitch)pt apart, want \(wanted)")
        guard let middle = c.textView.position(from: c.textView.beginningOfDocument, offset: 10) else { throw Failure(description: "no position") }
        let caret = c.textView.caretRect(for: middle)
        try expect(caret.height <= em * line + 1, "the editor caret is \(caret.height)pt, the line \(em * line)")
        try expect(caret.height >= em * line - 2, "the editor caret is \(caret.height)pt, shorter than the line \(em * line)")

        // The title field.
        let title = NoteTitleTextView()
        title.frame = CGRect(x: 0, y: 0, width: 390, height: 200)
        title.text = "A title"
        title.layoutIfNeeded()
        let titleLine = NoteTitleTextView.titleFont.pointSize * line
        let titleHeight = title.sizeThatFits(CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude)).height - title.textContainerInset.top - title.textContainerInset.bottom
        try expect(abs(titleHeight - titleLine) < 1.5, "the title's line is \(titleHeight)pt, want \(titleLine)")
        title.text = ""
        title.insertText("Typed again")
        let typedHeight = title.sizeThatFits(CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude)).height - title.textContainerInset.top - title.textContainerInset.bottom
        try expect(abs(typedHeight - titleLine) < 1.5, "after clearing, the title's line is \(typedHeight)pt, want \(titleLine)")
        let titleCaret = title.caretRect(for: title.endOfDocument)
        try expect(titleCaret.height <= titleLine + 1, "the title caret is \(titleCaret.height)pt, the line \(titleLine)")
        notes.append("editor \(pitch)pt apart, caret \(caret.height)pt; title \(titleHeight)pt")
        return notes.joined(separator: "; ")
    }

    /// Which words get which font (`DESIGN.md`, iOS, Type). A SwiftUI font cannot be
    /// read back from a drawn view, so each role is drawn one line high and measured:
    /// the serif's line is 19/17 em and Commissioner's is its own 1.22 em, about 1.4pt
    /// apart at 13pt, and the serif's multiple would cut a sans line to 1 em. A role drawn in the wrong family, or with the other family's line,
    /// comes out the wrong height. Should not fire: the writer's words never get the
    /// sans, controls never get the serif, a sans label inside a serif view keeps its
    /// own line and the reverse, and the editor, the title field and the system controls
    /// built in UIKit keep their families. Every failure is reported in one line.
    private func fontRoles() async throws -> String? {
        var failures: [String] = []
        func want(_ condition: Bool, _ message: @autoclosure () -> String) {
            if !condition { failures.append(message()) }
        }
        func height(_ view: some View) -> CGFloat {
            UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude)).height
        }
        func line(_ role: AppFont, as family: AppFont.Family? = nil) -> CGFloat {
            (family ?? role.family) == .serif
                ? role.size * AppFonts.serifLineHeight
                : (UIFont(name: AppFonts.sansRegularName, size: role.size)?.lineHeight ?? 0)
        }
        /// Drawn at its own family's line: within a point of it, and nearer it than the
        /// other family's line at the same size. Lines are rounded to pixels, so a role a
        /// third of a point off is still its family's.
        func drawnAsItsFamily(_ drawn: CGFloat, _ role: AppFont) -> Bool {
            let own = line(role), other = line(role, as: role.family == .serif ? .sans : .serif)
            return abs(drawn - own) < 1 && abs(drawn - own) < abs(drawn - other)
        }
        let serif: [(String, AppFont)] = [
            ("row title", LibraryFonts.rowTitle), ("excerpt", LibraryFonts.preview),
            ("card title", LibraryFonts.cardTitle), ("card excerpt", LibraryFonts.cardPreview),
            ("note title", LibraryFonts.readerTitle), ("section heading", LibraryFonts.chapter),
            ("bar title", LibraryFonts.barTitle), ("screen heading", SessionFonts.title),
        ]
        let sans: [(String, AppFont)] = [
            ("default text", AppFonts.body), ("button", SessionFonts.button), ("quiet button", SessionFonts.quietButton),
            ("tag", LibraryFonts.tag), ("tag row", LibraryFonts.tagRow), ("filter tag", LibraryFonts.filterTag),
            ("add tag", LibraryFonts.filterAdd), ("date", LibraryFonts.date), ("hint", LibraryFonts.hint),
            ("settings row", SessionFonts.field), ("form text", SessionFonts.body), ("label", SessionFonts.label),
            ("notice", SessionFonts.notice), ("word choice", WordChoiceFonts.regular), ("chosen word", WordChoiceFonts.selected),
        ]
        for (label, role) in serif {
            want(role.family == .serif && AppFonts.serifNames.contains(role.name), "\(label) is \(role.name)")
        }
        for (label, role) in sans {
            want(role.family == .sans && AppFonts.sansNames.contains(role.name), "\(label) is \(role.name)")
        }
        want(!LibraryFonts.date.name.contains("Italic"), "dates are italic")
        // Drawn, at the default size: each role's one line is its family's line.
        for (label, role) in serif + sans {
            let drawn = height(Text(verbatim: "Hello").font(role).dynamicTypeSize(.large))
            want(drawnAsItsFamily(drawn, role), "\(label) draws \(drawn)pt high, its \(role.family) line is \(line(role))pt")
        }
        // Nested: the inner role's line wins either way round.
        let date = LibraryFonts.date
        let dateInSerif = height(VStack { Text(verbatim: "3 days ago").font(date) }.font(LibraryFonts.rowTitle).dynamicTypeSize(.large))
        want(drawnAsItsFamily(dateInSerif, date), "a date inside a serif row draws \(dateInSerif)pt, want \(line(date))pt")
        let excerpt = LibraryFonts.preview
        let excerptInSans = height(VStack { Text(verbatim: "Words").font(excerpt) }.font(AppFonts.body).dynamicTypeSize(.large))
        want(drawnAsItsFamily(excerptInSans, excerpt), "an excerpt inside sans text draws \(excerptInSans)pt, want \(line(excerpt))pt")
        let inReader = height(Text(verbatim: "Tap").font(SessionFonts.button).serifLines().dynamicTypeSize(.large))
        want(drawnAsItsFamily(inReader, SessionFonts.button), "a button inside the reader's lines draws \(inReader)pt")
        // The sans follows Dynamic Type.
        for (label, role) in [("button", SessionFonts.button), ("date", LibraryFonts.date), ("settings row", SessionFonts.field)] {
            let large = height(Text(verbatim: "Hello").font(role).dynamicTypeSize(.large))
            let largest = height(Text(verbatim: "Hello").font(role).dynamicTypeSize(.accessibility5))
            want(largest > large * 1.6, "\(label) is \(largest)pt at accessibility5 against \(large)pt")
        }
        // UIKit: the writer's words are Piazzolla or Courier Prime, never Commissioner.
        let traits = UITraitCollection(preferredContentSizeCategory: .large)
        for role in [ReadingFonts.Role.body, .heading1, .heading2, .heading3, .blockquote] {
            for (bold, italic) in [(false, false), (true, false), (false, true), (true, true)] {
                let font = ReadingFonts.uiFont(role, bold: bold, italic: italic, traits: traits)
                want(font.fontName.hasPrefix("Piazzolla"), "\(role) draws in \(font.fontName)")
            }
        }
        want(NoteTitleTextView.titleFont.fontName.hasPrefix("Piazzolla"), "the title field draws in \(NoteTitleTextView.titleFont.fontName)")
        // The system controls, as `AppFonts.applyToSystemControls` set them at launch.
        func family(_ attributes: [NSAttributedString.Key: Any]?) -> String {
            (attributes?[.font] as? UIFont)?.fontName ?? "none"
        }
        let bar = UINavigationBar.appearance()
        want(family(bar.titleTextAttributes).hasPrefix("Piazzolla"), "a bar title draws in \(family(bar.titleTextAttributes))")
        want(family(bar.largeTitleTextAttributes).hasPrefix("Piazzolla"), "a large title draws in \(family(bar.largeTitleTextAttributes))")
        let barButton = family(UIBarButtonItem.appearance().titleTextAttributes(for: .normal))
        want(barButton.hasPrefix("Commissioner"), "a bar button draws in \(barButton)")
        let segment = family(UISegmentedControl.appearance().titleTextAttributes(for: .normal))
        want(segment.hasPrefix("Commissioner"), "a segment draws in \(segment)")
        let field = UISearchTextField.appearance().font?.fontName ?? "none"
        want(field.hasPrefix("Commissioner"), "the search field draws in \(field)")
        if !failures.isEmpty { throw Failure(description: failures.joined(separator: " | ")) }
        return "\(serif.count) serif and \(sans.count) sans roles"
    }

    private func check(_ name: String, _ body: () async throws -> String?) async {
        do {
            let note = try await body()
            tally.passed += 1
            log("EDITOR-SELF-CHECK PASS \(name)" + (note.map { " (\($0))" } ?? ""))
        } catch {
            tally.failed += 1
            log("EDITOR-SELF-CHECK FAIL \(name): \(error)")
        }
        for subview in host.subviews { subview.removeFromSuperview() }
    }

    private func expect(_ condition: Bool, _ message: @autoclosure () -> String) throws {
        if !condition { throw Failure(description: message()) }
    }

    // MARK: Helpers

    /// `zeroWidthFirst` lays the note out before the view has its width, as SwiftUI does
    /// when a screen opens: TextKit keeps the fragments it made then (PR #389).
    private func editor(_ html: String, focus: Bool = true, zeroWidthFirst: Bool = false) async throws -> NoteEditorController {
        guard case .editable(let note) = FidelityGate.open(html) else { throw Failure(description: "not editable: \(html)") }
        let controller = NoteEditorController(note: note)
        if zeroWidthFirst {
            controller.textView.frame = CGRect(x: 0, y: 0, width: 0, height: 420)
            host.addSubview(controller.textView)
            controller.textView.layoutIfNeeded()
            if let layout = controller.textView.textLayoutManager { layout.ensureLayout(for: layout.documentRange) }
        }
        controller.textView.frame = host.bounds.isEmpty ? CGRect(x: 0, y: 0, width: 390, height: 420) : host.bounds
        host.addSubview(controller.textView)
        if focus { controller.textView.becomeFirstResponder() }
        await settle()
        controller.textView.undoManager?.removeAllActions()
        return controller
    }

    private func settle() async {
        try? await Task.sleep(for: .milliseconds(30))
    }

    /// One keystroke, the way the keyboard sends it.
    private func type(_ text: String, in controller: NoteEditorController) {
        let view = controller.textView
        for character in text {
            let string = String(character)
            if controller.textView(view, shouldChangeTextIn: view.selectedRange, replacementText: string) {
                view.insertText(string)
            }
        }
    }

    private func backspace(in controller: NoteEditorController) {
        let view = controller.textView
        var range = view.selectedRange
        if range.length == 0 {
            guard range.location > 0 else { return }
            range = (view.text as NSString).rangeOfComposedCharacterSequence(at: range.location - 1)
        }
        if controller.textView(view, shouldChangeTextIn: range, replacementText: "") {
            view.deleteBackward()
        }
    }

    /// Forward delete, as a hardware keyboard sends it: the delegate is asked about the
    /// character after the caret.
    private func forwardDelete(in controller: NoteEditorController) {
        let view = controller.textView
        let caret = view.selectedRange.location
        guard caret < view.textStorage.length else { return }
        let range = (view.text as NSString).rangeOfComposedCharacterSequence(at: caret)
        if controller.textView(view, shouldChangeTextIn: range, replacementText: "") {
            view.textStorage.deleteCharacters(in: range)
        }
    }

    /// The marker labels TextKit lays out, in order.
    private func markers(_ controller: NoteEditorController) -> [String] {
        guard let layout = controller.textView.textLayoutManager else { return [] }
        var labels: [String] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            if let item = fragment as? ListItemLayoutFragment, let marker = item.marker { labels.append(marker.label) }
            return true
        }
        return labels
    }

    private func saved(_ controller: NoteEditorController) -> String {
        NoteHTMLSerializer.serializeForSave(controller.session.document)
    }

    private func html(_ controller: NoteEditorController) -> String {
        NoteHTMLSerializer.serialize(controller.session.document)
    }

    private func location(of text: String, in controller: NoteEditorController) throws -> Int {
        let range = (controller.textView.text as NSString).range(of: text, options: .literal)
        try expect(range.location != NSNotFound, "\(text) not found")
        return range.location
    }

    private func corpus() throws -> [(name: String, stored: String)] {
        struct File: Decodable { struct Case: Decodable { let name: String; let stored: String }; let cases: [Case] }
        let url = RendererFixtures.directory
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() // NoteHTML, YidhanCoreTests, Tests
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() // YidhanCore, ios, the repo root
            .appendingPathComponent("tests/contract-fixtures/web-note-html.json")
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        return file.cases.map { ($0.name, $0.stored) }
    }

    /// The decorations TextKit lays out, in order: one per paragraph that draws one.
    private func decorations(_ controller: NoteEditorController) -> [(text: String, decoration: BlockDecoration, frame: CGRect, span: ClosedRange<CGFloat>?, xSpan: ClosedRange<CGFloat>?)] {
        guard let layout = controller.textView.textLayoutManager, let content = layout.textContentManager else { return [] }
        var found: [(String, BlockDecoration, CGRect, ClosedRange<CGFloat>?, ClosedRange<CGFloat>?)] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            if let item = fragment as? ListItemLayoutFragment, let decoration = item.decoration, !decoration.isEmpty,
               let range = item.textElement?.elementRange {
                let start = content.offset(from: layout.documentRange.location, to: range.location)
                let end = content.offset(from: layout.documentRange.location, to: range.endLocation)
                let text = (controller.engine.string as NSString).substring(with: NSRange(location: start, length: end - start))
                found.append((text.trimmingCharacters(in: .newlines), decoration, item.layoutFragmentFrame, item.decorationTextSpan, item.decorationXSpan))
            }
            return true
        }
        return found
    }

    // MARK: Checks: quotes, code blocks and rules (171-3)

    private func blockCommands() async throws -> String? {
        let stored = "<p>ab</p><p>cd</p><ul><li><p>item</p></li></ul><p>end</p>"
        let controller = try await editor(stored)
        // Quote on, then off, each one undo step.
        controller.setSelection(NSRange(location: try location(of: "ab", in: controller) + 1, length: 0))
        controller.toggleBlockquote()
        try expect(html(controller) == "<blockquote><p>ab</p></blockquote><p>cd</p><ul><li><p>item</p></li></ul><p>end</p>", "quote: \(html(controller))")
        try expect(controller.isInQuote && !controller.isInCodeBlock, "the Quote button is not on in a quote")
        await settle()
        controller.toggleBlockquote()
        try expect(html(controller) == stored, "quote off: \(html(controller))")
        await settle()
        controller.undo()
        try expect(html(controller).hasPrefix("<blockquote><p>ab</p></blockquote>"), "undo quote off: \(html(controller))")
        await settle()
        controller.undo()
        try expect(html(controller) == stored && !controller.session.isChanged, "undo quote: \(html(controller))")
        // Code block.
        await settle()
        controller.setSelection(NSRange(location: try location(of: "cd", in: controller), length: 0))
        controller.toggleCodeBlock()
        try expect(html(controller) == "<p>ab</p><pre><code>cd</code></pre><ul><li><p>item</p></li></ul><p>end</p>", "code: \(html(controller))")
        try expect(controller.isInCodeBlock && !controller.isInQuote, "the Code block button is not on in code")
        // Bold does nothing in code. A turn first, so the typing is its own undo step.
        await settle()
        controller.toggleMark(.bold)
        type("x", in: controller)
        try expect(!html(controller).contains("<strong>"), "bold in code: \(html(controller))")
        await settle()
        controller.undo()
        await settle()
        controller.undo()
        try expect(html(controller) == stored && !controller.session.isChanged, "undo code: \(html(controller))")
        // Rule: inside a list item at its start, as on the web (171-4), and one undo step
        // there and elsewhere.
        await settle()
        controller.setSelection(NSRange(location: try location(of: "item", in: controller), length: 0))
        try expect(controller.canInsertRule, "Rule is not offered in a list item")
        controller.insertHorizontalRule()
        let inItem = stored.replacingOccurrences(of: "<li><p>item</p></li>", with: "<li><p></p><hr><p>item</p></li>")
        try expect(html(controller) == inItem, "rule in a list item: \(html(controller))")
        await settle()
        controller.undo()
        try expect(html(controller) == stored, "undo rule in a list item: \(html(controller))")
        controller.setSelection(NSRange(location: try location(of: "ab", in: controller) + 2, length: 0))
        try expect(controller.canInsertRule, "Rule is not offered after text")
        controller.insertHorizontalRule()
        try expect(html(controller) == "<p>ab</p><hr><p>cd</p><ul><li><p>item</p></li></ul><p>end</p>", "rule: \(html(controller))")
        await settle()
        controller.undo()
        try expect(html(controller) == stored && !controller.session.isChanged, "undo rule: \(html(controller))")
        return nil
    }

    private func blockTyping() async throws -> String? {
        // "> ", three backticks and "---" at the start of an empty paragraph.
        let controller = try await editor("<p>a</p><p></p><p>z</p>")
        let empty = try location(of: "a", in: controller) + 2
        controller.setSelection(NSRange(location: empty, length: 0))
        type("> q", in: controller)
        try expect(html(controller) == "<p>a</p><blockquote><p>q</p></blockquote><p>z</p>", "> : \(html(controller))")
        // Return on an empty quoted paragraph leaves the quote.
        controller.press(.returnKey)
        controller.press(.returnKey)
        // The web's rule fires on the space after the backticks, which it takes.
        type("``` ", in: controller)
        try expect(html(controller).contains("<pre><code></code></pre>"), "```: \(html(controller))")
        // In code, "> " and "---" are text.
        type("> --- **b**", in: controller)
        try expect(html(controller).contains("<pre><code>&gt; --- **b**</code></pre>"), "rules ran in code: \(html(controller))")
        // Return three times at the end of code leaves it.
        controller.press(.returnKey)
        controller.press(.returnKey)
        controller.press(.returnKey)
        type("---", in: controller)
        try expect(html(controller).contains("<pre><code>&gt; --- **b**</code></pre><hr>"), "--- after code: \(html(controller))")
        // Mid-line, nothing fires.
        let mid = try await editor("<p>ab</p>")
        mid.setSelection(NSRange(location: 1, length: 0))
        type("> ---", in: mid)
        try expect(!html(mid).contains("<blockquote>") && !html(mid).contains("<hr>"), "a rule fired mid-line: \(html(mid))")
        // A rule is an atom: Backspace after it parks the caret on it, the next removes it.
        let atom = try await editor("<p>a</p><hr><p></p><p>z</p>")
        let after = (atom.engine.string as NSString).range(of: "z").location - 1
        atom.setSelection(NSRange(location: after, length: 0))
        backspace(in: atom)
        try expect(html(atom) == "<p>a</p><hr><p>z</p>", "Backspace after a rule: \(html(atom))")
        backspace(in: atom)
        try expect(html(atom) == "<p>a</p><p>z</p>", "Backspace on a rule: \(html(atom))")
        // A tap or arrow onto a rule moves past it.
        let past = try await editor("<p>a</p><hr><p>z</p>")
        let rule = (past.engine.string as NSString).range(of: EditorText.ruleString).location
        past.textView.selectedRange = NSRange(location: rule, length: 0)
        try expect(past.textView.selectedRange.location != rule, "the caret stayed on a rule")
        return nil
    }

    private func blocksDrawn() async throws -> String? {
        let controller = try await editor(EditorBesideReaderScreen.blocksHTML, focus: false)
        let found = decorations(controller)
        func decoration(_ text: String) throws -> (decoration: BlockDecoration, frame: CGRect) {
            guard let match = found.first(where: { $0.text.hasPrefix(text) }) else { throw Failure(description: "no decoration for \(text)") }
            return (match.decoration, match.frame)
        }
        let quote = try decoration("Plant when")
        try expect(quote.decoration.quoteDepth == 1 && !quote.decoration.isCode, "quote decoration")
        let inner = try decoration("Inner quote")
        try expect(inner.decoration.quoteDepth == 2, "nested quote depth \(inner.decoration.quoteDepth)")
        let code = try decoration("let a = 1")
        try expect(code.decoration.isCode && code.decoration.quoteDepth == 0, "code decoration")
        let quotedCode = try decoration("quoted code")
        try expect(quotedCode.decoration.isCode && quotedCode.decoration.quoteDepth == 1, "quoted code decoration")
        try expect(found.contains { $0.decoration.isRule }, "no rule drawn")
        // Code lines of one block join; the blank line between them is in the box.
        let blank = found.filter { $0.decoration.isCode && $0.text.isEmpty }
        try expect(blank.contains { $0.decoration.joins.codeAbove && $0.decoration.joins.codeBelow }, "a blank code line is not in its box")
        // Text styles: the quote's indent and italic display face, code in Courier Prime.
        let storage = controller.textView.textStorage
        let quoted = try location(of: "Plant when", in: controller)
        let quoteStyle = storage.attribute(.paragraphStyle, at: quoted, effectiveRange: nil) as? NSParagraphStyle
        try expect(quoteStyle?.headIndent == EditorStyle.quoteIndent, "quote indent \(quoteStyle?.headIndent ?? -1)")
        let quoteFont = storage.attribute(.font, at: quoted, effectiveRange: nil) as? UIFont
        try expect(quoteFont?.fontDescriptor.symbolicTraits.contains(.traitItalic) == true, "the quote is not italic")
        let codeAt = try location(of: "let a = 1", in: controller)
        let codeFont = storage.attribute(.font, at: codeAt, effectiveRange: nil) as? UIFont
        try expect(codeFont?.fontName.lowercased().contains("courier") == true || codeFont?.fontDescriptor.symbolicTraits.contains(.traitMonoSpace) == true, "code font \(codeFont?.fontName ?? "nil")")
        let codeStyle = storage.attribute(.paragraphStyle, at: codeAt, effectiveRange: nil) as? NSParagraphStyle
        try expect(codeStyle?.headIndent == EditorStyle.codePaddingX && codeStyle?.tailIndent == -EditorStyle.codePaddingX, "code padding")
        // The rule's character is never seen.
        let ruleAt = (controller.engine.string as NSString).range(of: EditorText.ruleString).location
        let ruleColor = storage.attribute(.foregroundColor, at: ruleAt, effectiveRange: nil) as? UIColor
        try expect(ruleColor == .clear, "the rule's character shows")
        // VoiceOver: code is source code; each block is named.
        try expect(storage.attribute(.UIAccessibilityTextAttributeContext, at: codeAt, effectiveRange: nil) as? UIAccessibilityTextualContext == .sourceCode, "code is not read as code")
        try expect((storage.attribute(.accessibilityTextCustom, at: quoted, effectiveRange: nil) as? [String]) == ["Quote"], "the quote is not named")
        // The last quote, an empty last paragraph after it: no bar there. Typing "> " on
        // the empty last line draws its bar from the view that stands in for a fragment.
        let last = try await editor("<p>a</p><p></p>")
        last.setSelection(NSRange(location: last.engine.string.length, length: 0))
        type("> ", in: last)
        last.textView.layoutIfNeeded()
        try expect(!last.trailingDecoration.isHidden && last.trailingDecoration.decoration?.quoteDepth == 1, "an empty last quoted line has no bar")
        // A tab in code reaches the reader's first stop, 28pt from where the code starts.
        let tabs = codeStyle?.tabStops.first?.location ?? 0
        try expect(abs(tabs - EditorStyle.codePaddingX - EditorStyle.tabInterval) < 0.5, "code's first tab stop at \(tabs)")
        // A rule's paragraph is one point tall, so only its margins space it.
        let ruleStyle = storage.attribute(.paragraphStyle, at: ruleAt, effectiveRange: nil) as? NSParagraphStyle
        try expect(ruleStyle?.maximumLineHeight == EditorStyle.ruleLineHeight, "the rule's line is \(ruleStyle?.maximumLineHeight ?? -1) tall")
        // A quote, code block or rule as the last block, before the empty paragraph the web
        // saves after it: the bar, box or line stops at its own text, not at the empty
        // line's caret line, which TextKit lays out in the same fragment.
        for (variant, html) in EditorBesideReaderScreen.blocksLastHTML.sorted(by: { $0.key < $1.key }) {
            let ending = try await editor(html, focus: false, zeroWidthFirst: true)
            let drawn = decorations(ending)
            guard let block = drawn.last, let span = block.span else { throw Failure(description: "\(variant): nothing drawn") }
            // Left to right: a code line's box lines up with the line above it and spans
            // the container; a rule is centred in it. A width kept from before the view
            // had its size drew both far to the left (PR #389, second simulator run). A
            // quote's bar does not use the width, so the quote has only the height check.
            let width = ending.textView.textContainer.size.width
            if block.decoration.isCode || block.decoration.isRule, block.xSpan == nil {
                throw Failure(description: "\(variant): no box or line")
            }
            if block.decoration.isCode, let xSpan = block.xSpan {
                try expect(abs(xSpan.lowerBound - block.decoration.contentLeft) < 0.5 && abs(xSpan.upperBound - width) < 0.5, "\(variant): box runs \(xSpan) in a container \(width) wide")
                if drawn.count >= 2, let above = drawn[drawn.count - 2].xSpan {
                    try expect(abs(above.lowerBound - xSpan.lowerBound) < 0.5 && abs(above.upperBound - xSpan.upperBound) < 0.5, "\(variant): box runs \(xSpan), the line above \(above)")
                }
            }
            if block.decoration.isRule, let xSpan = block.xSpan {
                let centre = (xSpan.lowerBound + xSpan.upperBound) / 2
                try expect(abs(centre - (block.decoration.contentLeft + width) / 2) < 0.5, "\(variant): rule centred at \(centre) in a container \(width) wide")
            }
            let lines = max(1, block.text.components(separatedBy: "\n").count)
            let lineHeight = ending.style.font(for: .paragraph, marks: []).lineHeight * 1.8
            try expect(span.upperBound - span.lowerBound <= lineHeight * CGFloat(lines), "\(variant): drawn over \(span.upperBound - span.lowerBound)pt")
            try expect(span.upperBound <= block.frame.maxY + 0.5, "\(variant): drawn past its paragraph")
        }
        return "\(found.count) decorated paragraphs"
    }

    // MARK: Checks: alignment and long list items (171-4)

    /// Where a paragraph's text starts on screen: the caret before its first character.
    private func caretAt(_ text: String, in controller: NoteEditorController) throws -> CGRect {
        let view = controller.textView
        guard let position = view.position(from: view.beginningOfDocument, offset: try location(of: text, in: controller)) else {
            throw Failure(description: "no position for \(text)")
        }
        return view.caretRect(for: position)
    }

    private func alignmentDrawn() async throws -> String? {
        let controller = try await editor(EditorBesideReaderScreen.alignHTML, focus: false)
        let storage = controller.textView.textStorage
        func alignment(_ text: String) throws -> NSTextAlignment? {
            (storage.attribute(.paragraphStyle, at: try location(of: text, in: controller), effectiveRange: nil) as? NSParagraphStyle)?.alignment
        }
        try expect(try alignment("Left is the default") == .natural, "no alignment is not natural")
        try expect(try alignment("Aligned left.") == .left, "left")
        try expect(try alignment("Centred.") == .center, "centre")
        try expect(try alignment("Aligned right.") == .right, "right")
        try expect(try alignment("Justified") == .justified, "justify")
        try expect(try alignment("A centred heading") == .center, "heading centre")
        // On screen: left text starts at the inset, centred text past it, right text further.
        let left = try caretAt("Aligned left.", in: controller).minX
        let centre = try caretAt("Centred.", in: controller).minX
        let right = try caretAt("Aligned right.", in: controller).minX
        try expect(left < centre && centre < right, "left \(left), centre \(centre), right \(right)")
        // The last block, centred, before the empty paragraph the web saves after it.
        let last = try caretAt("Last, and centred.", in: controller).minX
        try expect(abs(last - centre) < controller.textView.bounds.width / 4, "the last centred paragraph starts at \(last)")
        try expect(try alignment("Last, and centred.") == .center, "last centre")
        return nil
    }

    private func longItemsDrawn() async throws -> String? {
        let controller = try await editor(EditorBesideReaderScreen.longItemsHTML, focus: false)
        let storage = controller.textView.textStorage
        func headIndent(_ text: String) throws -> CGFloat {
            (storage.attribute(.paragraphStyle, at: try location(of: text, in: controller), effectiveRange: nil) as? NSParagraphStyle)?.headIndent ?? -1
        }
        func marker(_ text: String) throws -> String? {
            storage.attribute(.yidhanListMarker, at: try location(of: text, in: controller), effectiveRange: nil) as? String
        }
        // A second paragraph: the item's indent, no marker, right under the first.
        let item = try headIndent("An item with a second paragraph")
        let secondIndent = try headIndent("The second paragraph")
        try expect(item > 0 && secondIndent == item, "second paragraph indent \(secondIndent), item \(item)")
        try expect(try marker("An item with a second") != nil && (try marker("The second paragraph")) == nil, "the second paragraph has a marker")
        let first = try caretAt("An item with a second", in: controller)
        let second = try caretAt("The second paragraph", in: controller)
        try expect(abs(first.minX - second.minX) < 0.5, "second paragraph x \(second.minX), first \(first.minX)")
        try expect(second.minY > first.maxY && second.minY - first.maxY < first.height, "second paragraph y \(second.minY), first ends \(first.maxY)")
        let found = decorations(controller)
        func decoration(_ text: String) throws -> (decoration: BlockDecoration, frame: CGRect, xSpan: ClosedRange<CGFloat>?) {
            guard let match = found.first(where: { $0.text.hasPrefix(text) }) else { throw Failure(description: "no decoration for \(text)") }
            return (match.decoration, match.frame, match.xSpan)
        }
        // A quote in an item: its bar at the item's indent, its text a quote further in.
        let quote = try decoration("Quoted inside the item")
        try expect(quote.decoration.quoteDepth == 1 && quote.decoration.outerQuotes == 0 && abs(quote.decoration.itemIndent - item) < 0.5,
                   "quote in item: depth \(quote.decoration.quoteDepth), outer \(quote.decoration.outerQuotes), indent \(quote.decoration.itemIndent)")
        try expect(abs(quote.decoration.barX(level: 0) - item) < 0.5, "quote bar at \(quote.decoration.barX(level: 0))")
        try expect(abs((try headIndent("Quoted inside the item")) - item - EditorStyle.quoteIndent) < 0.5, "quoted text indent")
        // Code in an item: the box from the item's indent to the container's edge.
        let width = controller.textView.textContainer.size.width
        let code = try decoration("let inside")
        guard let box = code.xSpan else { throw Failure(description: "code in item: no box") }
        try expect(code.decoration.isCode && abs(box.lowerBound - item) < 0.5 && abs(box.upperBound - width) < 0.5, "code box runs \(box), item at \(item)")
        try expect(abs((try headIndent("let inside")) - item - EditorStyle.codePaddingX) < 0.5, "code text indent")
        // A rule in an item: centred in what the item leaves.
        guard let rule = found.first(where: { $0.decoration.isRule }), let line = rule.xSpan else { throw Failure(description: "rule in item: no line") }
        try expect(abs((line.lowerBound + line.upperBound) / 2 - (item + width) / 2) < 0.5, "rule in item centred at \((line.lowerBound + line.upperBound) / 2)")
        // A paragraph after a nested list in a numbered item: the item's indent again.
        try expect(abs((try caretAt("And a paragraph after it", in: controller)).minX - (try caretAt("Then a nested list", in: controller)).minX) < 0.5, "paragraph after a nested list")
        // A ticked task's second paragraph: struck, as on the web.
        try expect(storage.attribute(.strikethroughStyle, at: try location(of: "Its second paragraph is faded", in: controller), effectiveRange: nil) != nil, "a ticked task's second paragraph is not struck")
        // A long item in a quote: the quote's bar stays at the quote's edge.
        guard let inQuote = found.last(where: { $0.text.hasPrefix("Its second paragraph.") }) else { throw Failure(description: "no decoration for the long item in a quote") }
        try expect(inQuote.decoration.outerQuotes == 1 && inQuote.decoration.barX(level: 0) == 0, "long item in a quote: bar at \(inQuote.decoration.barX(level: 0))")
        // Each kind as the last block of the item and the note: drawn at the item's
        // indent, and stopping at its own text.
        for (variant, html) in EditorBesideReaderScreen.longItemsLastHTML.sorted(by: { $0.key < $1.key }) {
            let ending = try await editor(html, focus: false, zeroWidthFirst: true)
            let firstX = try caretAt("First", in: ending).minX
            let endWidth = ending.textView.textContainer.size.width
            if variant == "longItemsParagraphLast" {
                try expect(abs((try caretAt("Second, and last.", in: ending)).minX - firstX) < 0.5, "\(variant): x")
                continue
            }
            let drawn = decorations(ending)
            guard let block = drawn.last, let span = block.span else { throw Failure(description: "\(variant): nothing drawn") }
            let indent = block.decoration.itemIndent
            try expect(indent > 0, "\(variant): no item indent")
            if block.decoration.isCode, let xSpan = block.xSpan {
                try expect(abs(xSpan.lowerBound - indent) < 0.5 && abs(xSpan.upperBound - endWidth) < 0.5, "\(variant): box runs \(xSpan), indent \(indent)")
            }
            if block.decoration.isRule, let xSpan = block.xSpan {
                try expect(abs((xSpan.lowerBound + xSpan.upperBound) / 2 - (indent + endWidth) / 2) < 0.5, "\(variant): rule at \(xSpan)")
            }
            if block.decoration.quoteDepth > 0 {
                try expect(abs(block.decoration.barX(level: 0) - indent) < 0.5, "\(variant): bar at \(block.decoration.barX(level: 0))")
            }
            let lineHeight = ending.style.font(for: .paragraph, marks: []).lineHeight * 1.8
            try expect(span.upperBound - span.lowerBound <= lineHeight, "\(variant): drawn over \(span.upperBound - span.lowerBound)pt")
            try expect(span.upperBound <= block.frame.maxY + 0.5, "\(variant): drawn past its paragraph")
        }
        return "\(found.count) decorated paragraphs"
    }

    private func longItemsEdited() async throws -> String? {
        // Return at the end of an item's second paragraph makes a new item, as on the web.
        let controller = try await editor("<ul><li><p>a</p><p>b</p></li></ul><p></p>")
        controller.setSelection(NSRange(location: try location(of: "b", in: controller) + 1, length: 0))
        type("\n", in: controller)
        type("c", in: controller)
        try expect(html(controller) == "<ul><li><p>a</p><p>b</p></li><li><p>c</p></li></ul><p></p>", "Return: \(html(controller))")
        // Backspace at the start of the second paragraph joins it to the first.
        let join = try await editor("<ul><li><p>a</p><p>b</p></li></ul><p></p>")
        join.setSelection(NSRange(location: try location(of: "b", in: join), length: 0))
        backspace(in: join)
        try expect(html(join) == "<ul><li><p>ab</p></li></ul><p></p>", "Backspace: \(html(join))")
        // The Rule button at the end of an item's paragraph puts the rule inside the
        // item, with an empty paragraph after it, in one undo step.
        let rule = try await editor("<ul><li><p>ab</p></li></ul><p>z</p>")
        rule.setSelection(NSRange(location: 2, length: 0))
        try expect(rule.canInsertRule, "the Rule button is off in an item")
        rule.insertHorizontalRule()
        try expect(html(rule) == "<ul><li><p>ab</p><hr><p></p></li></ul><p>z</p>", "Rule: \(html(rule))")
        rule.textView.undoManager?.undo()
        try expect(html(rule) == "<ul><li><p>ab</p></li></ul><p>z</p>", "undo Rule: \(html(rule))")
        // Should not fire: the Quote button in an item's first paragraph changes nothing,
        // as on the web.
        let quote = try await editor("<ul><li><p>a</p><p>b</p></li></ul><p></p>")
        quote.setSelection(NSRange(location: 0, length: 0))
        quote.toggleBlockquote()
        try expect(html(quote) == "<ul><li><p>a</p><p>b</p></li></ul><p></p>", "Quote on a first paragraph: \(html(quote))")
        return nil
    }

    // MARK: Checks

    private func noEditCorpus() async throws -> String? {
        var opened = 0
        for entry in try corpus() {
            guard case .editable(let note) = FidelityGate.open(entry.stored) else { continue }
            let controller = NoteEditorController(note: note)
            controller.textView.frame = CGRect(x: 0, y: 0, width: 390, height: 420)
            host.addSubview(controller.textView)
            controller.textView.layoutIfNeeded()
            var edits = 0
            controller.onEdit = { edits += 1 }
            // The text view holds exactly what the conversion wrote: UIKit changed no unit.
            let expected = EditorText.content(for: note.document).text.string
            try expect(Array(controller.textView.textStorage.string.utf16) == Array(expected.utf16), "\(entry.name): the text view changed the text")
            try expect(!controller.session.isChanged, "\(entry.name): reads changed")
            try expect(controller.session.takeSave() == nil, "\(entry.name): asked to save")
            try expect(Array(html(controller).utf8) == Array(entry.stored.utf8), "\(entry.name): \(html(controller))")
            try expect(edits == 0, "\(entry.name): onEdit fired")
            try expect(controller.usesTextKit2, "\(entry.name): fell back to TextKit 1")
            controller.textView.removeFromSuperview()
            opened += 1
        }
        try expect(opened > 100, "only \(opened) editable cases")
        return "\(opened) cases"
    }

    private func caretSelectionScrollAndMark() async throws -> String? {
        var long = "<h1>Title</h1><p>Some <strong>bold</strong> and <em>italic</em> text.</p><ul><li><p>item</p></li></ul>"
        long += (1...60).map { "<p>Line \($0)</p>" }.joined()
        let controller = try await editor(long)
        var edits = 0
        controller.onEdit = { edits += 1 }
        let view = controller.textView
        for location in stride(from: 0, through: view.textStorage.length, by: 7) {
            view.selectedRange = NSRange(location: location, length: 0)
        }
        if let start = view.position(from: view.beginningOfDocument, offset: 3) {
            view.selectedTextRange = view.textRange(from: start, to: view.endOfDocument)
        }
        view.selectAll(nil)
        view.selectedRange = NSRange(location: 4, length: 0)
        view.setContentOffset(CGPoint(x: 0, y: max(0, view.contentSize.height - view.bounds.height)), animated: false)
        await settle()
        view.setContentOffset(.zero, animated: false)
        controller.toggleMark(.bold)
        controller.toggleMark(.italic)
        controller.toggleMark(.bold)
        view.selectedRange = NSRange(location: 9, length: 0)
        await settle()
        try expect(!controller.session.isChanged, "reads changed")
        try expect(edits == 0, "onEdit fired \(edits) times")
        try expect(controller.session.takeSave() == nil, "asked to save")
        return nil
    }

    private func markedText() async throws -> String? {
        let controller = try await editor("<p>abc</p>")
        var edits = 0
        controller.onEdit = { edits += 1 }
        let view = controller.textView
        view.selectedRange = NSRange(location: 3, length: 0)
        view.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0))
        await settle()
        try expect(view.markedTextRange != nil, "no marked text")
        try expect(view.textStorage.string == "abc\u{304B}", "storage is \(view.textStorage.string)")
        try expect(!controller.session.isChanged, "reads changed while composing")
        try expect(html(controller) == "<p>abc</p>", "model has the marked text: \(html(controller))")
        try expect(edits == 0, "onEdit fired while composing")
        view.setMarkedText("\u{304B}\u{306A}", selectedRange: NSRange(location: 2, length: 0))
        try expect(!controller.session.isChanged, "reads changed after a second composition step")
        view.unmarkText()
        await settle()
        try expect(controller.session.isChanged, "unchanged after commit")
        try expect(html(controller) == "<p>abc\u{304B}\u{306A}</p>", "after commit: \(html(controller))")
        try expect(edits >= 1, "onEdit did not fire on commit")
        return nil
    }

    private func typeThenDelete() async throws -> String? {
        let controller = try await editor("<h2>Head</h2><p>body</p>")
        controller.textView.selectedRange = NSRange(location: 4, length: 0)
        type("er", in: controller)
        try expect(html(controller) == "<h2>Header</h2><p>body</p>", html(controller))
        backspace(in: controller)
        backspace(in: controller)
        try expect(!controller.session.isChanged, "reads changed: \(html(controller))")
        return nil
    }

    private func undoToOpened() async throws -> String? {
        let stored = "<h1>Title</h1><p>one <em>two</em> three</p><ol><li><p>x</p></li></ol><p>end</p>"
        // Every kind of edit, each its own undo group as separate taps are, then undo
        // all of it.
        let controller = try await editor(stored)
        let view = controller.textView
        let undo = try requireUndo(view)
        view.selectedRange = NSRange(location: 2, length: 0)
        controller.insertHardBreak()
        await settle()
        type("\n", in: controller)
        await settle()
        type("typed", in: controller)
        await settle()
        view.selectedRange = NSRange(location: try location(of: "one", in: controller), length: 3)
        controller.toggleMark(.bold)
        await settle()
        view.selectedRange = NSRange(location: try location(of: "end", in: controller), length: 3)
        controller.toggleMark(.italic)
        await settle()
        controller.setBlock(.heading(.three))
        await settle()
        try expect(controller.session.isChanged, "nothing changed")
        let edited = html(controller)
        var steps = 0
        while undo.canUndo, steps < 50 {
            undo.undo()
            steps += 1
            await settle()
        }
        try expect(!controller.session.isChanged, "after \(steps) undos: \(html(controller))")
        try expect(html(controller) == stored, "after \(steps) undos: \(html(controller))")
        while undo.canRedo { undo.redo(); await settle() }
        try expect(html(controller) == edited, "redo gave \(html(controller))")
        try expect(controller.usesTextKit2, "fell back to TextKit 1")
        // Found by hand: undo of a heading on the last paragraph left its heading font.
        let last = try await editor("<p>a</p><p>last words</p>")
        let lastUndo = try requireUndo(last.textView)
        last.textView.selectedRange = NSRange(location: 4, length: 0)
        let bodyFont = last.textView.textStorage.attribute(.font, at: 4, effectiveRange: nil) as? UIFont
        last.setBlock(.heading(.two))
        await settle()
        lastUndo.undo()
        await settle()
        let fontAfter = last.textView.textStorage.attribute(.font, at: 4, effectiveRange: nil) as? UIFont
        try expect(fontAfter == bodyFont, "last paragraph font after undo: \(String(describing: fontAfter))")
        return "\(steps) undo steps"
    }

    /// Each pair of edits undoes in two steps, back to the opened text. UIKit's own
    /// undo stack lost the first of two editor edits (a Return after a hard break);
    /// this pins that it no longer does.
    private func undoSteps() async throws -> String? {
        let stored = "<p>Title</p><p>body</p>"
        let firsts: [(String, (NoteEditorController) -> Void)] = [
            ("break", { c in c.insertHardBreak() }),
            ("return", { c in self.type("\n", in: c) }),
            ("typing", { c in self.type("ab", in: c) }),
        ]
        let seconds: [(String, (NoteEditorController) -> Void)] = [
            ("bold", { c in c.textView.selectedRange = NSRange(location: 0, length: 3); c.toggleMark(.bold) }),
            ("return", { c in self.type("\n", in: c) }),
            ("typing", { c in c.textView.selectedRange = NSRange(location: 1, length: 0); self.type("x", in: c) }),
            ("break", { c in c.insertHardBreak() }),
            ("heading", { c in c.setBlock(.heading(.two)) }),
            ("backspace", { c in self.backspace(in: c) }),
        ]
        var pairs = 0
        for (firstName, first) in firsts {
            for (secondName, second) in seconds {
                let c = try await editor(stored)
                let undo = try requireUndo(c.textView)
                c.textView.selectedRange = NSRange(location: 2, length: 0)
                first(c)
                await settle()
                second(c)
                await settle()
                var names: [String] = []
                while undo.canUndo, names.count < 10 { names.append(undo.undoActionName); undo.undo(); await settle() }
                // Typing then Backspace, with no caret move between, is one run, as in UIKit.
                let expected = firstName == "typing" && secondName == "backspace" ? 1 : 2
                try expect(names.count == expected, "\(firstName), \(secondName): undo steps \(names)")
                try expect(html(c) == stored, "\(firstName), \(secondName): left \(html(c))")
                c.textView.removeFromSuperview()
                pairs += 1
            }
        }
        // Text an input method commits is one step.
        let c = try await editor("<p>abc</p>")
        let undo = try requireUndo(c.textView)
        c.textView.selectedRange = NSRange(location: 3, length: 0)
        c.textView.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0))
        c.textView.unmarkText()
        await settle()
        while undo.canUndo { undo.undo(); await settle() }
        try expect(html(c) == "<p>abc</p>", "composed text not undone: \(html(c))")
        return "\(pairs) pairs"
    }

    private func requireUndo(_ view: UITextView) throws -> UndoManager {
        guard let undo = view.undoManager else { throw Failure(description: "no undo manager") }
        return undo
    }

    private func boldDoesNotLeak() async throws -> String? {
        let controller = try await editor("<p>plain <strong>bold</strong></p><p>next</p>")
        let view = controller.textView
        let next = try location(of: "next", in: controller)
        view.selectedRange = NSRange(location: next, length: 0)
        try expect(view.typingAttributes[.yidhanMarks] == nil, "typing attributes carry a mark")
        type("x", in: controller)
        try expect(html(controller) == "<p>plain <strong>bold</strong></p><p>xnext</p>", html(controller))
        // Tapping into an empty next paragraph after italic.
        let other = try await editor("<p><em>lean</em></p><p></p>")
        other.textView.selectedRange = NSRange(location: other.textView.textStorage.length, length: 0)
        type("y", in: other)
        try expect(html(other) == "<p><em>lean</em></p><p>y</p>", html(other))
        return nil
    }

    private func morePanel() async throws -> String? {
        let placed = EditorCommand.bar + EditorCommand.groups.flatMap(\.commands)
        try expect(placed.count == EditorCommand.allCases.count && Set(placed).count == placed.count, "\(placed.count) placed of \(EditorCommand.allCases.count)")
        try expect(EditorCommand.bar.allSatisfy { $0 == .heading1 || UIImage(systemName: $0.symbol) != nil }, "a bar button has no symbol")

        let controller = try await editor("<p>Some text here</p>")
        let view = controller.textView
        view.becomeFirstResponder()
        view.selectedRange = NSRange(location: 5, length: 4)
        controller.showMoreCommands(true)
        try expect(controller.showsMoreCommands && view.inputView != nil, "the panel did not open")
        try expect(view.selectedRange == NSRange(location: 5, length: 4), "opening the panel moved the selection")
        EditorCommand.underline.run(controller)
        try expect(EditorCommand.underline.isActive(controller) && html(controller) == "<p>Some <u>text</u> here</p>", html(controller))
        controller.showMoreCommands(false)
        try expect(!controller.showsMoreCommands && view.inputView == nil, "the panel did not close")
        try expect(view.selectedRange == NSRange(location: 5, length: 4), "closing the panel moved the selection")
        // Leaving the text closes it, so the next tap there gets the keyboard.
        controller.showMoreCommands(true)
        if view.isFirstResponder {
            view.resignFirstResponder()
            try expect(!controller.showsMoreCommands && view.inputView == nil, "the panel stayed after the text was left")
        }
        controller.showMoreCommands(false)
        return nil
    }

    private func emptyNoteWords() async throws -> String? {
        let controller = try await editor("")
        let label = controller.textView.placeholder
        controller.textView.layoutIfNeeded()
        try expect(!label.isHidden && label.text == "Start writing.", "no words in an empty note")
        // On the first line, where the caret is.
        let caret = controller.textView.caretRect(for: controller.textView.beginningOfDocument)
        try expect(abs(label.frame.maxY - caret.maxY) < 4, "the words end at \(label.frame.maxY), the caret at \(caret.maxY)")
        // An empty list item is not an empty note.
        controller.toggleList(.bullet)
        controller.textView.layoutIfNeeded()
        try expect(label.isHidden, "the words show over a bullet")
        controller.undo()
        controller.textView.layoutIfNeeded()
        try expect(!label.isHidden, "the words did not come back after Undo")
        type("a", in: controller)
        controller.textView.layoutIfNeeded()
        try expect(label.isHidden, "the words show over typed text")
        let written = try await editor("<p>Written</p>")
        written.textView.layoutIfNeeded()
        try expect(written.textView.placeholder.isHidden, "the words show over an opened note")
        return nil
    }

    private func toolbarCommands() async throws -> String? {
        let controller = try await editor("<p>Title words</p><p>Some text here</p>")
        let view = controller.textView
        view.selectedRange = NSRange(location: 2, length: 0)
        controller.setBlock(.heading(.one))
        view.selectedRange = NSRange(location: try location(of: "text", in: controller), length: 4)
        controller.toggleMark(.bold)
        view.selectedRange = NSRange(location: try location(of: "here", in: controller), length: 4)
        controller.toggleMark(.italic)
        try expect(html(controller) == "<h1>Title words</h1><p>Some <strong>text</strong> <em>here</em></p>", html(controller))
        try expect(controller.currentBlock == .paragraph && controller.activeMarks == .italic, "toolbar state \(controller.currentBlock) \(controller.activeMarks)")
        // A mark chosen at a caret, then typed.
        view.selectedRange = NSRange(location: view.textStorage.length, length: 0)
        controller.toggleMark(.bold)
        try expect(controller.activeMarks.contains(.bold), "bold not shown as on")
        type("!", in: controller)
        try expect(html(controller) == "<h1>Title words</h1><p>Some <strong>text</strong> <em>here</em><strong><em>!</em></strong></p>", html(controller))
        return nil
    }

    // MARK: Underline, strike, inline code, highlight (171-1)

    /// Each mark draws what the reader draws (`InlineText`), in the theme's colours, and
    /// opening the note changes nothing. Plain text next to them draws none of it.
    private func marksDrawn() async throws -> String? {
        let stored = "<p>a<u>u</u><s>s</s><code>c</code><mark>h</mark><strong><em><s><u><mark>all</mark></u></s></em></strong></p><h2><code>hc</code></h2><p></p>"
        let c = try await editor(stored)
        let storage = c.textView.textStorage
        func attribute(_ key: NSAttributedString.Key, _ text: String) throws -> Any? {
            storage.attribute(key, at: try location(of: text, in: c), effectiveRange: nil)
        }
        func font(_ text: String) throws -> UIFont {
            guard let font = try attribute(.font, text) as? UIFont else { throw Failure(description: "\(text) has no font") }
            return font
        }
        func alpha(_ text: String) throws -> CGFloat {
            guard let color = try attribute(.foregroundColor, text) as? UIColor else { throw Failure(description: "\(text) has no colour") }
            return color.resolvedColor(with: c.textView.traitCollection).cgColor.alpha
        }
        func background(_ text: String) throws -> UIColor? {
            (try attribute(.backgroundColor, text) as? UIColor)?.resolvedColor(with: c.textView.traitCollection)
        }
        let traits = c.textView.traitCollection
        try expect(try attribute(.underlineStyle, "a") == nil && attribute(.strikethroughStyle, "a") == nil && background("a") == nil, "plain text draws a mark")
        try expect(try attribute(.underlineStyle, "u") != nil, "underline not drawn")
        try expect(try attribute(.strikethroughStyle, "s") != nil, "strike not drawn")
        let struckAlpha = try alpha("s"), plainAlpha = try alpha("a")
        try expect(abs(struckAlpha - EditorStyle.struckOpacity * plainAlpha) < 0.01, "struck text at \(struckAlpha), plain at \(plainAlpha)")
        let highlight = try background("h"), codeBackground = try background("c")
        try expect(highlight == EditorStyle.highlight.resolvedColor(with: traits), "highlight background \(String(describing: highlight))")
        try expect(codeBackground == EditorStyle.codeBackground.resolvedColor(with: traits), "code background \(String(describing: codeBackground))")
        let code = try font("c"), plain = try font("a"), headingCode = try font("hc"), nested = try font("all")
        try expect(code.fontName.hasPrefix("CourierPrime"), "code font \(code.fontName)")
        try expect(abs(code.pointSize - plain.pointSize * 0.9) < 1.5, "code at \(code.pointSize)pt, text at \(plain.pointSize)pt")
        try expect(headingCode.fontName == AppFonts.monoBoldName, "code in a heading: \(headingCode.fontName)")
        // Every mark at once, except code.
        try expect(nested.fontName == AppFonts.semiboldItalicName, "nested font \(nested.fontName)")
        try expect(try attribute(.underlineStyle, "all") != nil && attribute(.strikethroughStyle, "all") != nil && background("all") != nil, "nested marks not all drawn")
        // Dark mode resolves the same tokens.
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        try expect(EditorStyle.highlight.resolvedColor(with: dark) != EditorStyle.highlight.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)), "highlight has one colour in light and dark")
        try expect(!c.session.isChanged && html(c) == stored, "opening changed the note: \(html(c))")
        return nil
    }

    /// Each button and shortcut toggles its mark over a selection as one undo step, shows
    /// it as on, and Redo puts it back.
    private func marksToolbarAndShortcuts() async throws -> String? {
        let stored = "<p>one two three four</p>"
        let c = try await editor(stored)
        let view = c.textView
        let undo = try requireUndo(view)
        let cases: [(EditableMarks, String, () -> Void)] = [
            (.underline, "<p>one <u>two</u> three four</p>", { view.toggleUnderline(nil) }),
            (.strike, "<p>one <s>two</s> three four</p>", { view.toggleStrike() }),
            (.code, "<p>one <code>two</code> three four</p>", { view.toggleCode() }),
            (.highlight, "<p>one <mark>two</mark> three four</p>", { view.toggleHighlight() }),
        ]
        for (mark, expected, shortcut) in cases {
            let ways: [(String, () -> Void)] = [("button", { c.toggleMark(mark) }), ("shortcut", shortcut)]
            for (how, run) in ways {
                view.selectedRange = NSRange(location: try location(of: "two", in: c), length: 3)
                run()
                await settle()
                try expect(html(c) == expected, "\(how) \(mark.rawValue): \(html(c))")
                try expect(c.activeMarks == mark, "\(how) \(mark.rawValue) shown as \(c.activeMarks.rawValue)")
                undo.undo(); await settle()
                try expect(html(c) == stored && !undo.canUndo, "\(how) \(mark.rawValue) undo: \(html(c)), more to undo \(undo.canUndo)")
                undo.redo(); await settle()
                try expect(html(c) == expected, "\(how) \(mark.rawValue) redo: \(html(c))")
                undo.undo(); await settle()
            }
        }
        let commands = view.keyCommands ?? []
        for (input, flags) in [("u", UIKeyModifierFlags.command), ("s", [.command, .shift]), ("e", .command), ("h", [.command, .shift])] {
            try expect(commands.contains { $0.input == input && $0.modifierFlags == flags }, "no key command for \(input)")
        }
        try expect(view.canPerformAction(#selector(UIResponder.toggleUnderline(_:)), withSender: nil), "underline is not offered")
        view.isEditable = false
        try expect(!view.canPerformAction(#selector(NoteTextView.toggleCode), withSender: nil), "inline code is offered when not editable")
        return nil
    }

    /// The web's rules at the edges: a mark chosen at a caret is lost when the caret
    /// moves; bold over inline code changes nothing and is no undo step; deleting a
    /// marked selection keeps its mark for the next typed text; ArrowRight at the end of
    /// code types a plain space after it.
    private func marksAtTheEdges() async throws -> String? {
        var c = try await editor("<p>ab</p>")
        var view = c.textView
        view.selectedRange = NSRange(location: 1, length: 0)
        c.toggleMark(.highlight)
        try expect(c.activeMarks == .highlight, "highlight at a caret not shown")
        view.selectedRange = NSRange(location: 2, length: 0)
        view.selectedRange = NSRange(location: 1, length: 0)
        type("x", in: c)
        try expect(html(c) == "<p>axb</p>", "a mark survived a caret move: \(html(c))")

        c = try await editor("<p>a<code>bc</code>d</p>")
        view = c.textView
        view.selectedRange = NSRange(location: 1, length: 2)
        c.toggleMark(.bold)
        try expect(html(c) == "<p>a<code>bc</code>d</p>" && !(view.undoManager?.canUndo ?? true), "bold over code: \(html(c))")
        // The same in a ticked task item and beside struck text, where the restyle makes
        // new colour objects: still no undo step and no edit.
        let ticked = "<ul data-type=\"taskList\"><li data-checked=\"true\" data-type=\"taskItem\"><label><input type=\"checkbox\" checked=\"\" disabled=\"\"><span></span></label><div><p><s>buy</s> <code>milk</code></p></div></li></ul><p></p>"
        let t = try await editor(ticked)
        var tickedEdits = 0
        t.onEdit = { tickedEdits += 1 }
        t.textView.selectedRange = NSRange(location: try location(of: "milk", in: t), length: 4)
        t.toggleMark(.bold)
        try expect(html(t) == ticked && !(t.textView.undoManager?.canUndo ?? true) && tickedEdits == 0, "bold over code in a ticked item: \(html(t)), edits \(tickedEdits)")
        t.textView.removeFromSuperview()
        view.selectedRange = NSRange(location: 2, length: 0)
        c.toggleMark(.italic)
        type("x", in: c)
        try expect(html(c) == "<p>a<code>bxc</code>d</p>", "italic at a caret in code: \(html(c))")

        c = try await editor("<p>a<u>bc</u>d</p>")
        view = c.textView
        view.selectedRange = NSRange(location: 1, length: 2)
        backspace(in: c)
        type("x", in: c)
        try expect(html(c) == "<p>a<u>x</u>d</p>", "typed after deleting underlined text: \(html(c))")

        c = try await editor("<p>a<code>bc</code></p><p>next</p>")
        view = c.textView
        view.selectedRange = NSRange(location: 1, length: 0)
        try expect(!c.exitMark(), "left code from inside it")
        view.selectedRange = NSRange(location: 3, length: 0)
        try expect(c.exitMark(), "ArrowRight at the end of code did nothing")
        type("x", in: c)
        try expect(html(c) == "<p>a<code>bc</code> x</p><p>next</p>", "after leaving code: \(html(c))")
        view.isEditable = false
        view.selectedRange = NSRange(location: 3, length: 0)
        try expect(!c.exitMark(), "left code in a view that is not editable")
        return nil
    }

    /// HTML and RTF keep the four marks and a link (171-2); a highlight's colour and a
    /// background colour do not come along.
    private func marksPasted() async throws -> String? {
        var c = try await editor("<p></p>")
        let html = #"<p><u>u</u> <del>d</del> <code>c</code> <mark data-color="red">m</mark> <span style="background-color: yellow">bg</span> <a href="https://example.com/">link</a></p>"#
        c.paste(from: try pasteboard(html: html), plainTextOnly: false)
        try expect(saved(c) == "<p><u>u</u> <s>d</s> <code>c</code> <mark>m</mark> bg <a target=\"_blank\" rel=\"noopener noreferrer\" href=\"https://example.com/\">link</a></p>", "html paste: \(saved(c))")
        c.textView.removeFromSuperview()

        c = try await editor("<p></p>")
        let rich = NSMutableAttributedString(string: "u", attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue])
        rich.append(NSAttributedString(string: " "))
        rich.append(NSAttributedString(string: "s", attributes: [.strikethroughStyle: NSUnderlineStyle.single.rawValue]))
        rich.append(NSAttributedString(string: " "))
        rich.append(NSAttributedString(string: "link", attributes: [.link: URL(string: "https://example.com/")!, .underlineStyle: NSUnderlineStyle.single.rawValue]))
        c.paste(from: try pasteboard(rtf: rich), plainTextOnly: false)
        try expect(saved(c) == "<p><u>u</u> <s>s</s> <a target=\"_blank\" rel=\"noopener noreferrer\" href=\"https://example.com/\">link</a></p>", "rtf paste: \(saved(c))")
        return "html, rtf"
    }

    // MARK: Links (171-2)

    private static let linkNote = #"<p>a<a target="_blank" rel="noopener noreferrer" href="https://example.com/">bc</a>d</p><ul data-type="taskList"><li data-checked="true" data-type="taskItem"><label><input type="checkbox" checked="" disabled=""><span></span></label><div><p><a target="_blank" rel="noopener noreferrer" href="mailto:a@b.com">mail</a></p></div></li></ul><p></p>"#

    /// A link draws in the accent text colour, underlined, in light and dark, as the
    /// reader draws it; it carries `.link` for VoiceOver; the text view gives it no
    /// action, and opening the note changes nothing.
    private func linksDrawn() async throws -> String? {
        let c = try await editor(Self.linkNote)
        let storage = c.textView.textStorage
        let link = try location(of: "bc", in: c)
        let plain = try location(of: "a", in: c)
        for style in [UIUserInterfaceStyle.light, .dark] {
            let traits = UITraitCollection(userInterfaceStyle: style)
            let color = (storage.attribute(.foregroundColor, at: link, effectiveRange: nil) as? UIColor)?.resolvedColor(with: traits)
            try expect(color == EditorStyle.link.resolvedColor(with: traits), "link colour in \(style.rawValue): \(String(describing: color))")
            try expect(color != EditorStyle.textNote.resolvedColor(with: traits), "a link is the note's text colour")
        }
        try expect(storage.attribute(.underlineStyle, at: link, effectiveRange: nil) != nil, "link not underlined")
        try expect(storage.attribute(.link, at: link, effectiveRange: nil) as? String == "https://example.com/", "no .link for VoiceOver")
        try expect(storage.attribute(.link, at: plain, effectiveRange: nil) == nil && storage.attribute(.underlineStyle, at: plain, effectiveRange: nil) == nil, "plain text drawn as a link")
        // In a ticked item the link fades and strikes with its text.
        let mail = try location(of: "mail", in: c)
        let ticked = (storage.attribute(.foregroundColor, at: mail, effectiveRange: nil) as? UIColor)?.resolvedColor(with: c.textView.traitCollection).cgColor.alpha ?? 1
        try expect(ticked < 0.99 && storage.attribute(.strikethroughStyle, at: mail, effectiveRange: nil) != nil, "a link in a ticked item is not faded and struck: alpha \(ticked)")
        try expect(c.textView.linkTextAttributes.isEmpty, "UIKit's link style is on")
        try expect(c.responds(to: #selector(UITextViewDelegate.textView(_:primaryActionFor:defaultAction:))), "a tap on a link would take UIKit's action")
        try expect(c.responds(to: #selector(UITextViewDelegate.textView(_:menuConfigurationFor:defaultMenu:))), "a long press on a link would show UIKit's menu")
        // The caret in a link turns the Link button on; outside, off.
        c.textView.selectedRange = NSRange(location: link + 1, length: 0)
        try expect(c.activeMarks.link == "https://example.com/", "Link button off in a link")
        c.textView.selectedRange = NSRange(location: plain, length: 0)
        try expect(c.activeMarks.link == nil, "Link button on outside a link")
        try expect(!c.session.isChanged && html(c) == Self.linkNote, "opening changed the note: \(html(c))")
        return nil
    }

    /// The sheet: a refused address shows the web's words and changes nothing; Save links
    /// a selection, changes a link and inserts an address at a caret; Remove keeps every
    /// character. Each is one undo step. Not editable: the button does nothing.
    private func linkSheet() async throws -> String? {
        var c = try await editor("<p>abcd</p>")
        var edits = 0
        c.onEdit = { edits += 1 }
        c.textView.selectedRange = NSRange(location: 1, length: 2)
        c.beginLink()
        guard let request = c.linkRequest else { throw Failure(description: "no sheet for a selection") }
        try expect(request.target.href == nil, "a plain selection offered Remove")
        try expect(c.saveLink("example.com", for: request) == LinkAddress.refusal, "a bare domain was accepted")
        try expect(c.saveLink("javascript:alert(1)", for: request) == LinkAddress.refusal, "javascript: was accepted")
        try expect(html(c) == "<p>abcd</p>" && edits == 0, "a refused address changed the note: \(html(c))")
        try expect(c.saveLink("  HTTPS://Example.COM/a b ", for: request) == nil, "a good address was refused")
        let linked = #"<p>a<a target="_blank" rel="noopener noreferrer" href="https://example.com/a%20b">bc</a>d</p>"#
        try expect(html(c) == linked && edits == 1, "save: \(html(c)), edits \(edits)")
        let undo = try requireUndo(c.textView)
        undo.undo(); await settle()
        try expect(html(c) == "<p>abcd</p>", "undo of save left \(html(c))")
        undo.redo(); await settle()
        try expect(html(c) == linked, "redo of save left \(html(c))")

        // Change, with the caret inside: the whole link takes the new address.
        c.textView.selectedRange = NSRange(location: 2, length: 0)
        c.beginLink()
        guard let change = c.linkRequest else { throw Failure(description: "no sheet in a link") }
        try expect(change.target.href == "https://example.com/a%20b" && change.target.selection == NSRange(location: 1, length: 2), "the sheet did not take the whole link: \(change.target)")
        try expect(c.saveLink("mailto:someone@example.com", for: change) == nil, "mailto refused")
        // Each sheet button is its own event, so its own undo group: UIKit groups undo
        // by run-loop turn, and Change then Remove in one turn would undo together.
        await settle()
        try expect(html(c) == #"<p>a<a target="_blank" rel="noopener noreferrer" href="mailto:someone@example.com">bc</a>d</p>"#, "change: \(html(c))")

        // Remove: one undo step, every character kept.
        c.textView.selectedRange = NSRange(location: 3, length: 0)
        c.beginLink()
        guard let remove = c.linkRequest else { throw Failure(description: "no sheet at a link's end") }
        let before = c.textView.text
        c.removeLink(remove)
        await settle()
        try expect(html(c) == "<p>abcd</p>" && c.textView.text == before, "remove: \(html(c))")
        undo.undo(); await settle()
        try expect(html(c).contains("mailto:someone@example.com"), "undo of remove left \(html(c))")
        c.textView.removeFromSuperview()

        // At a caret outside a link, Save puts the address in as linked text.
        c = try await editor("<p>ab</p>")
        c.textView.selectedRange = NSRange(location: 1, length: 0)
        c.beginLink()
        guard let insert = c.linkRequest else { throw Failure(description: "no sheet at a caret") }
        try expect(c.saveLink("https://example.com", for: insert) == nil, "insert refused")
        try expect(html(c) == #"<p>a<a target="_blank" rel="noopener noreferrer" href="https://example.com/">https://example.com/</a>b</p>"#, "insert: \(html(c))")
        try expect(c.textView.selectedRange == NSRange(location: 21, length: 0), "caret after insert: \(c.textView.selectedRange)")
        c.textView.removeFromSuperview()

        // Not editable: no sheet, no edit.
        c = try await editor("<p>a<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"https://example.com/\">bc</a>d</p>")
        edits = 0
        c.onEdit = { edits += 1 }
        c.textView.isEditable = false
        c.textView.selectedRange = NSRange(location: 2, length: 0)
        c.beginLink()
        try expect(c.linkRequest == nil && edits == 0 && !c.session.isChanged, "a sheet opened on a view that is not editable")
        return "refuse, save, change, remove, insert, read-only"
    }

    /// Typing at a link's end joins it, a space does not, an address and a space become a
    /// link, ArrowRight at a paragraph's end steps out, and Command-K is the Link key.
    private func linkTyping() async throws -> String? {
        var c = try await editor("<p>a<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"https://example.com/\">bc</a>d</p>")
        c.textView.selectedRange = NSRange(location: 3, length: 0)
        type("x y", in: c)
        try expect(html(c) == #"<p>a<a target="_blank" rel="noopener noreferrer" href="https://example.com/">bcx</a> yd</p>"#, "typing at a link's end: \(html(c))")
        c.textView.removeFromSuperview()

        c = try await editor("<p>z</p>")
        c.textView.selectedRange = NSRange(location: 0, length: 0)
        type("see example.com ", in: c)
        try expect(html(c) == #"<p>see <a target="_blank" rel="noopener noreferrer" href="http://example.com">example.com</a> z</p>"#, "autolink: \(html(c))")
        let undo = try requireUndo(c.textView)
        undo.undo(); await settle()
        try expect(html(c) == "<p>z</p>", "undo of typing with autolink left \(html(c))")
        c.textView.removeFromSuperview()

        c = try await editor("<p>a<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"https://example.com/\">bc</a></p>")
        c.textView.selectedRange = NSRange(location: 3, length: 0)
        try expect(c.exitMark(), "ArrowRight at the end of a link did nothing")
        type("x", in: c)
        try expect(html(c) == #"<p>a<a target="_blank" rel="noopener noreferrer" href="https://example.com/">bc</a> x</p>"#, "after leaving a link: \(html(c))")
        let commandK = c.textView.keyCommands?.contains { $0.input == "k" && $0.modifierFlags == .command } ?? false
        try expect(commandK, "no Command-K")
        return nil
    }

    private func headingOnlyCaretBlock() async throws -> String? {
        let controller = try await editor("<p>a</p><p>b</p><p>c</p><p>d</p>")
        controller.textView.selectedRange = NSRange(location: 2, length: 0)
        controller.setBlock(.heading(.one))
        try expect(html(controller) == "<p>a</p><h1>b</h1><p>c</p><p>d</p>", html(controller))
        controller.textView.selectedRange = NSRange(location: 3, length: 3)
        controller.setBlock(.heading(.three))
        try expect(html(controller) == "<p>a</p><h3>b</h3><h3>c</h3><p>d</p>", html(controller))
        return nil
    }

    private func unicode() async throws -> String? {
        let stored = "<p>caf\u{E9} cafe\u{301}</p><p>\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} \u{1F1EE}\u{1F1F3} \u{1F44D}\u{1F3FD}</p><p>edit here</p>"
        let controller = try await editor(stored)
        let view = controller.textView
        let string = view.textStorage.string as NSString
        for sequence in ["e\u{301}", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", "\u{1F1EE}\u{1F1F3}", "\u{1F44D}\u{1F3FD}"] {
            let range = string.range(of: sequence, options: .literal)
            for inside in (range.location + 1)..<NSMaxRange(range) {
                view.selectedRange = NSRange(location: inside, length: 0)
                try expect(view.selectedRange.location == range.location || view.selectedRange.location == NSMaxRange(range), "caret left inside \(sequence) at \(view.selectedRange.location)")
                controller.setSelection(NSRange(location: inside, length: 0))
                try expect(view.selectedRange.location == range.location, "setSelection left the caret inside \(sequence)")
            }
        }
        view.selectedRange = NSRange(location: try location(of: "here", in: controller), length: 0)
        type("x", in: controller)
        let saved = controller.session.takeSave() ?? ""
        let expected = "<p>caf\u{E9} cafe\u{301}</p><p>\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} \u{1F1EE}\u{1F1F3} \u{1F44D}\u{1F3FD}</p><p>edit xhere</p>"
        try expect(Array(saved.utf8) == Array(expected.utf8), "saved \(saved)")
        // One Backspace after the family emoji deletes it whole.
        view.selectedRange = NSRange(location: NSMaxRange(string.range(of: "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", options: .literal)), length: 0)
        backspace(in: controller)
        try expect(!(view.textStorage.string as NSString).contains("\u{200D}"), "a joiner was left behind")
        return nil
    }

    private func listsUntouched() async throws -> String? {
        let lists = "<ul><li><p>one</p></li><li><p><strong>two</strong><br>more</p></li><li><p></p></li></ul><ol><li><p>first</p></li><li><p>second</p></li></ol>"
        let controller = try await editor("<p>intro</p>\(lists)<p>outro</p>")
        controller.textView.selectedRange = NSRange(location: 5, length: 0)
        type(" more", in: controller)
        let saved = controller.session.takeSave() ?? ""
        try expect(saved == "<p>intro more</p>\(lists)<p>outro</p>", saved)
        return nil
    }

    private func listKeys() async throws -> String? {
        let c = try await editor("<ul><li><p>abcd</p></li><li><p>x</p></li></ul><p>end</p>")
        let view = c.textView
        // Return inside an item, then Return on the new empty item leaves the list.
        view.selectedRange = NSRange(location: 2, length: 0)
        type("\n", in: c)
        try expect(saved(c) == "<ul><li><p>ab</p></li><li><p>cd</p></li><li><p>x</p></li></ul><p>end</p>", "Return: \(saved(c))")
        view.selectedRange = NSRange(location: 5, length: 0)
        type("\n", in: c)
        type("\n", in: c)
        try expect(saved(c) == "<ul><li><p>ab</p></li><li><p>cd</p></li></ul><p></p><ul><li><p>x</p></li></ul><p>end</p>", "Return twice: \(saved(c))")
        // Backspace at the start of an item, through the delegate.
        view.selectedRange = NSRange(location: try location(of: "cd", in: c), length: 0)
        backspace(in: c)
        try expect(saved(c) == "<ul><li><p>ab</p></li></ul><p>cd</p><p></p><ul><li><p>x</p></li></ul><p>end</p>", "Backspace at item start: \(saved(c))")
        // Backspace in the middle of an item deletes one character.
        view.selectedRange = NSRange(location: 1, length: 0)
        backspace(in: c)
        try expect(saved(c) == "<ul><li><p>b</p></li></ul><p>cd</p><p></p><ul><li><p>x</p></li></ul><p>end</p>", "Backspace inside: \(saved(c))")
        // At the very start of the note UIKit never asks the delegate.
        view.selectedRange = NSRange(location: 0, length: 0)
        view.deleteBackward()
        try expect(saved(c) == "<p>b</p><p>cd</p><p></p><ul><li><p>x</p></li></ul><p>end</p>", "Backspace at the start of the note: \(saved(c))")
        // Forward delete at the end of the last item pulls the paragraph into the list.
        view.selectedRange = NSRange(location: try location(of: "x", in: c) + 1, length: 0)
        forwardDelete(in: c)
        try expect(saved(c) == "<p>b</p><p>cd</p><p></p><ul><li><p>x</p></li><li><p>end</p></li></ul><p></p>", "forward delete: \(saved(c))")
        // A selection across items, deleted.
        let selection = try location(of: "x", in: c)
        view.selectedRange = NSRange(location: selection, length: 3)
        backspace(in: c)
        try expect(saved(c) == "<p>b</p><p>cd</p><p></p><ul><li><p>nd</p></li></ul><p></p>", "selection: \(saved(c))")
        try expect(c.usesTextKit2, "fell back to TextKit 1")
        return nil
    }

    private func tabKeys() async throws -> String? {
        let stored = "<ul><li><p>a</p></li><li><p>b</p></li><li><p>c</p></li></ul><p>d</p>"
        let c = try await editor(stored)
        let view = c.textView
        var edits = 0
        c.onEdit = { edits += 1 }
        // In the first item and in a paragraph, Tab changes nothing and types nothing.
        for location in [0, 1, 6, 7] {
            view.selectedRange = NSRange(location: location, length: 0)
            view.pressTab()
            try expect(!c.textView(view, shouldChangeTextIn: view.selectedRange, replacementText: "\t"), "a tab was typed at \(location)")
        }
        try expect(html(c) == stored && edits == 0, "Tab changed the note: \(html(c))")
        try expect(view.keyCommands?.contains { $0.input == "\t" && $0.modifierFlags.isEmpty } == true, "no Tab key command")
        // Tab in the second item nests it under the first; Shift-Tab takes it back out.
        view.selectedRange = NSRange(location: 2, length: 0)
        view.pressTab()
        try expect(html(c) == "<ul><li><p>a</p><ul><li><p>b</p></li></ul></li><li><p>c</p></li></ul><p>d</p>", "Tab: \(html(c))")
        try expect(!c.textView(view, shouldChangeTextIn: view.selectedRange, replacementText: "\t"), "a tab was typed in a list")
        view.pressShiftTab()
        try expect(html(c) == stored, "Shift-Tab after Tab: \(html(c))")
        view.pressShiftTab()
        try expect(html(c) == "<ul><li><p>a</p></li></ul><p>b</p><ul><li><p>c</p></li></ul><p>d</p>", "Shift-Tab: \(html(c))")
        view.selectedRange = NSRange(location: view.textStorage.length, length: 0)
        view.pressShiftTab()
        try expect(html(c) == "<ul><li><p>a</p></li></ul><p>b</p><ul><li><p>c</p></li></ul><p>d</p>", "Shift-Tab in a paragraph: \(html(c))")
        return nil
    }

    private func nestedLists() async throws -> String? {
        let stored = "<ol><li><p>one</p><ul><li><p>dot</p></li><li><p>dot2</p></li></ul></li><li><p>two</p></li></ol><p>para</p>"
        let c = try await editor(stored)
        let view = c.textView
        try expect(markers(c) == ["1.", "\u{2022}", "\u{2022}", "2."], "on open: \(markers(c))")
        try expect(!c.session.isChanged, "drawing nested markers changed the note")
        func caretX(_ text: String) throws -> CGFloat {
            guard let position = view.position(from: view.beginningOfDocument, offset: try location(of: text, in: c)) else { throw Failure(description: "no position for \(text)") }
            return view.caretRect(for: position).minX
        }
        // A nested item's text starts one bullet column in from its parent's text.
        let step = try caretX("dot") - caretX("one")
        let bulletColumn = c.style.listIndent(kind: .bulletItem(list: 1), itemCount: 1)
        try expect(abs(step - bulletColumn) < 1, "nested text starts \(step) pt in from its parent, expected \(bulletColumn)")
        try expect(abs(try caretX("two") - caretX("one")) < 1, "the parent's next item is not back at its column")
        // Toolbar state: the first item cannot indent; the second can; a paragraph cannot outdent.
        view.selectedRange = NSRange(location: try location(of: "one", in: c), length: 0)
        await settle()
        try expect(!c.canIndent && c.currentBlock.isListItem, "first item: canIndent \(c.canIndent)")
        view.selectedRange = NSRange(location: try location(of: "para", in: c), length: 0)
        await settle()
        try expect(!c.canIndent && !c.currentBlock.isListItem, "paragraph: canIndent \(c.canIndent)")
        view.selectedRange = NSRange(location: try location(of: "two", in: c), length: 0)
        await settle()
        try expect(c.canIndent, "second item cannot indent")
        // Indent: a numbered item under a bulleted list nests as its own numbered list.
        c.press(.tab)
        try expect(html(c) == "<ol><li><p>one</p><ul><li><p>dot</p></li><li><p>dot2</p></li></ul><ol><li><p>two</p></li></ol></li></ol><p>para</p>", "indent: \(html(c))")
        try expect(markers(c) == ["1.", "\u{2022}", "\u{2022}", "1."], "after indent: \(markers(c))")
        c.press(.shiftTab)
        try expect(html(c) == stored, "outdent: \(html(c))")
        try expect(markers(c) == ["1.", "\u{2022}", "\u{2022}", "2."], "after outdent: \(markers(c))")
        // Indent the second bullet: it nests under the first and the numbers do not move.
        view.selectedRange = NSRange(location: try location(of: "dot2", in: c), length: 0)
        c.press(.tab)
        try expect(html(c) == "<ol><li><p>one</p><ul><li><p>dot</p><ul><li><p>dot2</p></li></ul></li></ul></li><li><p>two</p></li></ol><p>para</p>", "indent bullet: \(html(c))")
        try expect(markers(c) == ["1.", "\u{2022}", "\u{2022}", "2."], "after a bullet indent: \(markers(c))")
        let deeper = try caretX("dot2") - caretX("dot")
        try expect(abs(deeper - bulletColumn) < 1, "third level starts \(deeper) pt in from the second")
        let undo = try requireUndo(view)
        undo.undo()
        try expect(html(c) == stored, "undo of indent: \(html(c))")
        return "nested text \(Int(step.rounded())) pt in from its parent"
    }

    private func listCommands() async throws -> String? {
        let c = try await editor("<h2>Head</h2><p>one</p><p>two</p><p>three</p>")
        let view = c.textView
        view.selectedRange = NSRange(location: try location(of: "one", in: c), length: 5)
        c.toggleList(.ordered)
        try expect(html(c) == "<h2>Head</h2><ol><li><p>one</p></li><li><p>two</p></li></ol><p>three</p>", "numbered: \(html(c))")
        try expect(c.currentBlock.listKind == .ordered, "toolbar does not show the numbered list")
        c.toggleList(.bullet)
        try expect(html(c) == "<h2>Head</h2><ul><li><p>one</p></li><li><p>two</p></li></ul><p>three</p>", "to bullets: \(html(c))")
        // A list command in the heading changes only the heading; it joins the list after it.
        view.selectedRange = NSRange(location: 1, length: 0)
        c.toggleList(.bullet)
        try expect(html(c) == "<ul><li><p>Head</p></li><li><p>one</p></li><li><p>two</p></li></ul><p>three</p>", "heading to item: \(html(c))")
        // A heading command in an item changes only that item.
        view.selectedRange = NSRange(location: try location(of: "one", in: c), length: 0)
        c.setBlock(.heading(.two))
        try expect(html(c) == "<ul><li><p>Head</p></li></ul><h2>one</h2><ul><li><p>two</p></li></ul><p>three</p>", "item to heading: \(html(c))")
        view.selectedRange = NSRange(location: try location(of: "two", in: c), length: 0)
        c.toggleList(.bullet)
        try expect(html(c) == "<ul><li><p>Head</p></li></ul><h2>one</h2><p>two</p><p>three</p>", "bullet off: \(html(c))")
        return nil
    }

    private func listUndo() async throws -> String? {
        let stored = "<p>x</p><ol><li><p>ab</p></li><li><p></p></li><li><p>cd</p></li></ol><p>y</p>"
        let actions: [(String, (NoteEditorController) throws -> Void)] = [
            ("Return in the empty item", { c in c.textView.selectedRange = NSRange(location: 5, length: 0); self.type("\n", in: c) }),
            ("Return in an item", { c in c.textView.selectedRange = NSRange(location: 3, length: 0); self.type("\n", in: c) }),
            ("Backspace at an item start", { c in c.textView.selectedRange = NSRange(location: 6, length: 0); self.backspace(in: c) }),
            ("forward delete at an item end", { c in c.textView.selectedRange = NSRange(location: 4, length: 0); self.forwardDelete(in: c) }),
            ("Shift-Tab", { c in c.textView.selectedRange = NSRange(location: 2, length: 4); c.textView.pressShiftTab() }),
            ("bullet list", { c in c.textView.selectedRange = NSRange(location: 3, length: 0); c.toggleList(.bullet) }),
            ("numbered list off", { c in c.textView.selectedRange = NSRange(location: 3, length: 0); c.toggleList(.ordered) }),
            ("numbered list on a paragraph", { c in c.textView.selectedRange = NSRange(location: 0, length: 0); c.toggleList(.ordered) }),
            ("heading in an item", { c in c.textView.selectedRange = NSRange(location: 3, length: 0); c.setBlock(.heading(.one)) }),
            ("selection across items deleted", { c in c.textView.selectedRange = NSRange(location: 3, length: 5); self.backspace(in: c) }),
        ]
        for (name, action) in actions {
            let c = try await editor(stored)
            let undo = try requireUndo(c.textView)
            try action(c)
            await settle()
            try expect(c.session.isChanged, "\(name): nothing changed")
            let edited = html(c)
            var steps = 0
            while undo.canUndo, steps < 5 { undo.undo(); steps += 1; await settle() }
            try expect(steps == 1, "\(name): \(steps) undo steps")
            try expect(Array(html(c).utf8) == Array(stored.utf8), "\(name): undo left \(html(c))")
            try expect(!c.session.isChanged, "\(name): reads changed after undo")
            try expect(markers(c) == ["1.", "2.", "3."], "\(name): markers after undo \(markers(c))")
            undo.redo()
            await settle()
            try expect(html(c) == edited, "\(name): redo gave \(html(c))")
            c.textView.removeFromSuperview()
        }
        return "\(actions.count) actions"
    }

    private func listMarkers() async throws -> String? {
        let items = (1...12).map { "<li><p>Item \($0)</p></li>" }.joined()
        let c = try await editor("<ol>\(items)</ol><ul><li><p>dot</p></li></ul><p></p>")
        let view = c.textView
        let twelve = (1...12).map { "\($0)." } + ["\u{2022}"]
        try expect(markers(c) == twelve, "on open: \(markers(c))")
        try expect(!c.session.isChanged, "drawing markers changed the note")
        // Insert: Return at the end of item 3.
        view.selectedRange = NSRange(location: NSMaxRange((view.text as NSString).range(of: "Item 3")), length: 0)
        type("\n", in: c)
        try expect(markers(c) == (1...13).map { "\($0)." } + ["\u{2022}"], "after insert: \(markers(c))")
        // Delete: Backspace in the new empty item lifts it, and the list splits.
        backspace(in: c)
        try expect(markers(c) == (1...3).map { "\($0)." } + (1...9).map { "\($0)." } + ["\u{2022}"], "after split: \(markers(c))")
        // Join: the lifted paragraph joins the item above, the two lists stay apart.
        backspace(in: c)
        try expect(markers(c) == (1...3).map { "\($0)." } + (1...9).map { "\($0)." } + ["\u{2022}"], "after join: \(markers(c))")
        // A whole item deleted renumbers what follows.
        let item5 = (view.text as NSString).range(of: "Item 5")
        view.selectedRange = NSRange(location: item5.location, length: item5.length + 1)
        backspace(in: c)
        try expect(markers(c) == (1...3).map { "\($0)." } + (1...8).map { "\($0)." } + ["\u{2022}"], "after delete: \(markers(c))")
        // Numbers past 99.
        let hundred = (1...101).map { "<li><p>n\($0)</p></li>" }.joined()
        let big = try await editor("<ol>\(hundred)</ol><p></p>")
        let labels = markers(big)
        try expect(labels.count == 101 && labels.last == "101.", "101 items: \(labels.suffix(2))")
        return nil
    }

    private func listInsetAndColour() async throws -> String? {
        let c = try await editor("<p>para</p><ol>\((1...10).map { "<li><p>item \($0)</p></li>" }.joined())</ol><ul><li><p>dot</p></li></ul><p></p>")
        guard let layout = c.textView.textLayoutManager else { throw Failure(description: "no layout manager") }
        let style = c.style
        let accent = EditorStyle.marker.resolvedColor(with: c.textView.traitCollection)
        var trailing: Set<CGFloat> = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            if let item = fragment as? ListItemLayoutFragment, let marker = item.marker {
                if marker.label.hasSuffix(".") { trailing.insert(marker.trailingEdge) }
                if marker.color.resolvedColor(with: c.textView.traitCollection) != accent { trailing.insert(-1) }
            }
            return true
        }
        try expect(!trailing.contains(-1), "a marker is not in the accent colour")
        try expect(trailing.count == 1, "numbered markers do not share one right edge: \(trailing)")
        // Where text starts is where the caret sits at the start of a block.
        let view = c.textView
        func caretX(_ text: String) throws -> CGFloat {
            guard let position = view.position(from: view.beginningOfDocument, offset: try location(of: text, in: c)) else { throw Failure(description: "no position for \(text)") }
            return view.caretRect(for: position).minX
        }
        let paragraphX = try caretX("para")
        let numbered = try caretX("item 1") - paragraphX
        let bullet = try caretX("dot") - paragraphX
        let readerIndent = style.listIndent(kind: .bulletItem(list: 1), itemCount: 1)
        let tenIndent = style.listIndent(kind: .orderedItem(list: 1), itemCount: 10)
        try expect(abs(numbered - tenIndent) < 1, "numbered text starts \(numbered) pt in, expected \(tenIndent)")
        // Each marker is drawn in the margin: left of the text, not clipped by the view.
        let textStart = try caretX("item 1") - view.textContainerInset.left
        var frames: [CGRect] = []
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            if let frame = (fragment as? ListItemLayoutFragment)?.markerFrame { frames.append(frame) }
            return true
        }
        try expect(frames.count == 11, "\(frames.count) markers drawn")
        let bulletStart = try caretX("dot") - view.textContainerInset.left
        for (index, frame) in frames.enumerated() {
            let start = index == 10 ? bulletStart : textStart
            try expect(frame.maxX <= start + 0.5 && frame.minX >= -view.textContainerInset.left, "marker \(index + 1) at \(frame), text starts at \(start)")
        }
        try expect(abs(bullet - readerIndent) < 1 && abs(readerIndent - ListMetrics.indent(em: style.em)) < 1, "bullet text starts \(bullet) pt in, the reader's indent is \(ListMetrics.indent(em: style.em))")
        return "bullet text \(Int(bullet.rounded())) pt in, ten numbered items \(Int(numbered.rounded())) pt in"
    }

    private func trailingMarker() async throws -> String? {
        // A new note made a numbered list: the only item is empty.
        let empty = try await editor("<p></p>")
        empty.toggleList(.ordered)
        await settle()
        empty.textView.layoutIfNeeded()
        try expect(!empty.trailingMarker.isHidden && empty.trailingMarker.text == "1.", "empty note: \(empty.trailingMarker.isHidden ? "hidden" : empty.trailingMarker.text ?? "")")
        type("a", in: empty)
        await settle()
        empty.textView.layoutIfNeeded()
        try expect(empty.trailingMarker.isHidden && markers(empty) == ["1."], "after typing: \(markers(empty))")
        empty.toggleList(.ordered)
        await settle()
        empty.textView.layoutIfNeeded()
        try expect(empty.trailingMarker.isHidden && markers(empty).isEmpty, "list off: \(markers(empty))")

        // The empty last paragraph made an item of the list before it.
        let c = try await editor("<ol><li><p>one</p></li><li><p>two</p></li></ol><p></p>")
        let view = c.textView
        view.selectedRange = NSRange(location: view.textStorage.length, length: 0)
        c.toggleList(.ordered)
        await settle()
        view.layoutIfNeeded()
        let label = c.trailingMarker
        try expect(!label.isHidden && label.text == "3.", "third item: \(label.isHidden ? "hidden" : label.text ?? "")")
        let inset = CGPoint(x: view.textContainerInset.left, y: view.textContainerInset.top)
        func drawnFrames() -> [CGRect] {
            var frames: [CGRect] = []
            view.textLayoutManager?.enumerateTextLayoutFragments(from: view.textLayoutManager!.documentRange.location, options: [.ensuresLayout]) { fragment in
                if let frame = (fragment as? ListItemLayoutFragment)?.markerFrame { frames.append(frame.offsetBy(dx: inset.x, dy: inset.y)) }
                return true
            }
            return frames
        }
        let before = drawnFrames()
        try expect(before.count == 2 && abs(before[1].maxX - label.frame.maxX) < 0.5 && label.frame.minY > before[1].maxY - 1, "label at \(label.frame), item 2 marker at \(before.last ?? .zero)")
        let labelFrame = label.frame
        type("three", in: c)
        await settle()
        view.layoutIfNeeded()
        let after = drawnFrames()
        try expect(label.isHidden && after.count == 3, "after typing: \(after.count) drawn, label \(label.isHidden ? "hidden" : "shown")")
        try expect(abs(after[2].maxX - labelFrame.maxX) < 0.5 && abs(after[2].minY - labelFrame.minY) < 1.5, "label was at \(labelFrame), the drawn marker is at \(after[2])")
        return nil
    }

    /// The centre of the box drawn for the item whose text starts with `text`, in the text
    /// view's coordinates, and where that item's text starts.
    private func box(of text: String, in c: NoteEditorController) throws -> (box: CGPoint, text: CGPoint) {
        let view = c.textView
        let frame = try boxFrame(of: text, in: c)
        guard let position = view.position(from: view.beginningOfDocument, offset: try location(of: text, in: c)) else { throw Failure(description: "no position for \(text)") }
        let caret = view.caretRect(for: position)
        return (CGPoint(x: frame.midX, y: frame.midY), CGPoint(x: caret.maxX + 2, y: caret.midY))
    }

    /// Where the fragment draws the marker of the item whose text starts with `text`, in
    /// the text view's coordinates.
    private func boxFrame(of text: String, in c: NoteEditorController) throws -> CGRect {
        let view = c.textView
        guard let layout = view.textLayoutManager, let content = layout.textContentManager else { throw Failure(description: "no layout") }
        let offset = try location(of: text, in: c)
        var frame: CGRect?
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { fragment in
            guard let range = fragment.textElement?.elementRange,
                  content.offset(from: layout.documentRange.location, to: range.location) == offset else { return true }
            frame = (fragment as? ListItemLayoutFragment)?.markerFrame
            return false
        }
        guard let frame else { throw Failure(description: "no box for \(text)") }
        return frame.offsetBy(dx: view.textContainerInset.left, dy: view.textContainerInset.top)
    }

    private func checkboxTap() async throws -> String? {
        let stored = "<ul data-type=\"taskList\"><li data-checked=\"false\" data-type=\"taskItem\"><label><input type=\"checkbox\" disabled=\"\"><span></span></label><div><p>one</p></div></li><li data-checked=\"false\" data-type=\"taskItem\"><label><input type=\"checkbox\" disabled=\"\"><span></span></label><div><p>two</p></div></li></ul><ul><li><p>dot</p></li></ul><p>end</p>"
        let ticked = stored.replacingOccurrences(
            of: "<li data-checked=\"false\" data-type=\"taskItem\"><label><input type=\"checkbox\" disabled=\"\"><span></span></label><div><p>two",
            with: "<li data-checked=\"true\" data-type=\"taskItem\"><label><input type=\"checkbox\" checked=\"\" disabled=\"\"><span></span></label><div><p>two"
        )
        let c = try await editor(stored)
        let view = c.textView
        view.layoutIfNeeded()
        let two = try location(of: "two", in: c)
        let selection = NSRange(location: try location(of: "end", in: c) + 1, length: 2)
        view.selectedRange = selection
        let scroll = view.contentOffset
        let (boxPoint, textPoint) = try box(of: "two", in: c)

        // Where a tap must not tick: on the item's text, on a bullet's marker, on a paragraph.
        try expect(c.checkboxLocation(at: textPoint) == nil, "a tap on the text at \(textPoint) hits a box")
        let dot = try box(of: "dot", in: c)
        try expect(c.checkboxLocation(at: dot.box) == nil, "a bullet's marker is taken for a box")
        try expect(c.checkboxLocation(at: try box(of: "one", in: c).text) == nil, "the first item's text hits a box")

        try expect(c.checkboxLocation(at: boxPoint) == two, "the box at \(boxPoint) is not item two's: \(String(describing: c.checkboxLocation(at: boxPoint)))")
        let undoBefore = view.undoManager?.canUndo ?? false
        c.toggleTask(at: two)
        await settle()
        try expect(html(c) == ticked, "after the tap: \(html(c))")
        try expect(view.selectedRange == selection && view.contentOffset == scroll, "the tap moved the selection to \(view.selectedRange) or scrolled")
        try expect(c.session.isChanged && !undoBefore && view.undoManager?.canUndo == true, "the tick is not a change with an undo step")
        try expect(markers(c) == [EditorStyle.uncheckedLabel, EditorStyle.checkedLabel, "\u{2022}"], "markers: \(markers(c))")
        c.undo()
        await settle()
        try expect(html(c) == stored && !c.session.isChanged && view.undoManager?.canUndo == false, "one undo does not bring back the opened note: \(html(c))")
        try expect(view.selectedRange == selection, "undo moved the selection to \(view.selectedRange)")
        c.redo()
        await settle()
        try expect(html(c) == ticked, "redo: \(html(c))")

        // Not editable: the box takes no tap and nothing changes.
        let readOnly = try await editor(stored, focus: false)
        readOnly.textView.isEditable = false
        readOnly.textView.layoutIfNeeded()
        let readOnlyBox = try box(of: "two", in: readOnly).box
        try expect(readOnly.checkboxLocation(at: readOnlyBox) == nil, "a view that is not editable offers a box")
        readOnly.toggleTask(at: try location(of: "two", in: readOnly))
        try expect(html(readOnly) == stored && !readOnly.session.isChanged, "a view that is not editable was ticked")
        return nil
    }

    /// The reader's list rows, measured offscreen. A task item is 0.35rem from the next
    /// and a list item 0.25rem, so task items sit 0.1rem (1.6px, about 1.6pt) further
    /// apart, as the editor spaces them. The box is a symbol taller than a line of
    /// text: it must not set a row's height, at any text size.
    private func readerTaskSpacing() async throws -> String? {
        // Every sub-case runs, and every failure is reported in one line, so one run
        // on the simulator finds them all.
        var failures: [String] = []
        func want(_ condition: Bool, _ message: @autoclosure () -> String) {
            if !condition { failures.append(message()) }
        }
        func task(_ text: String, checked: Bool = false, _ more: String = "") -> String {
            let box = checked ? "<input type=\"checkbox\" checked=\"\" disabled=\"\">" : "<input type=\"checkbox\" disabled=\"\">"
            return "<li data-checked=\"\(checked)\" data-type=\"taskItem\"><label>\(box)<span></span></label><div>\(text)\(more)</div></li>"
        }
        func tasks(_ items: String...) -> String { "<ul data-type=\"taskList\">\(items.joined())</ul>" }
        func bullets(_ items: String...) -> String { "<ul>" + items.map { "<li>\($0)</li>" }.joined() + "</ul>" }
        func numbers(_ items: String...) -> String { "<ol>" + items.map { "<li>\($0)</li>" }.joined() + "</ol>" }
        func p(_ text: String) -> String { "<p>\(text)</p>" }

        var notes: [String] = []
        for size in [DynamicTypeSize.large, .accessibility5] {
            func height(_ html: String, width: CGFloat = 390) throws -> CGFloat {
                let document = try NoteHTMLParser.parse(html)
                // The serif's lines, as the app's root sets them.
                let hosting = UIHostingController(rootView: NoteBlocksView(blocks: document.blocks).serifLines().dynamicTypeSize(size))
                return hosting.sizeThatFits(in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).height
            }
            func near(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) < 0.6 }
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
            let em = UIFontMetrics(forTextStyle: .body).scaledValue(for: ReadingFonts.bodySize, compatibleWith: traits)
            let label = "\(size)"

            // A marker sets no height: a bullet row, drawn with a bullet larger than the
            // text (`AppFonts.bulletFit`), and a numbered row are as tall as their text
            // alone, one line or wrapped. Alone, the text is measured at the width it has
            // in the row: past the indent's cap the marker column widens (at
            // accessibility5 "1." needs 53pt against a 28pt indent), so a paragraph wraps
            // into more lines there than at the full width, whatever the marker's height.
            let markers = EditorStyle(traits: traits)
            func column(_ kind: EditorBlockKind) -> CGFloat {
                max(ListMetrics.indent(em: em), markers.markerWidth(kind: kind, itemCount: 1) + ListMetrics.markerGap(em: em))
            }
            let bulletText = 390 - column(.bulletItem(list: 1)), numberText = 390 - column(.orderedItem(list: 1))
            for text in ["Item", "One<br>Two", String(repeating: "Words that wrap onto more lines ", count: 4)] {
                let bullet = try height(bullets(p(text)))
                let bulletAlone = try height(p(text), width: bulletText)
                let number = try height(numbers(p(text)))
                let numberAlone = try height(p(text), width: numberText)
                want(near(bullet, bulletAlone), "\(label): a bullet row is \(bullet)pt, its text alone at \(bulletText)pt wide \(bulletAlone)pt")
                want(near(number, numberAlone), "\(label): a numbered row is \(number)pt, its text alone at \(numberText)pt wide \(numberAlone)pt")
            }

            // One line, one row: the box sets no height.
            let bulletRow = try height(bullets(p("Item")))
            let taskRow = try height(tasks(task(p("Item"))))
            want(near(taskRow, bulletRow), "\(label): a task row is \(taskRow)pt tall, a bullet row \(bulletRow)pt")

            // Baseline to baseline: a list item's spacing, plus 0.1rem for a task item.
            let bulletPitch = try height(bullets(p("Item"), p("Item"))) - bulletRow
            let numberPitch = try height(numbers(p("Item"), p("Item"))) - (try height(numbers(p("Item"))))
            let taskPitch = try height(tasks(task(p("Item")), task(p("Item")))) - taskRow
            let extra = (ListMetrics.taskItemGap - ListMetrics.itemGap) * em
            want(near(numberPitch, bulletPitch), "\(label): numbered \(numberPitch)pt apart, bullets \(bulletPitch)pt")
            want(near(taskPitch, bulletPitch + extra), "\(label): tasks \(taskPitch)pt apart, want \(bulletPitch + extra)pt")

            // A wrapped item keeps its line height: its second line adds what a bullet's does.
            let bulletWrap = try height(bullets(p("One<br>Two"))) - bulletRow
            let taskWrap = try height(tasks(task(p("One<br>Two")))) - taskRow
            want(near(taskWrap, bulletWrap), "\(label): a task's second line adds \(taskWrap)pt, a bullet's \(bulletWrap)pt")

            // Ticked items: struck and faded, the same height, nested ticks included.
            let unticked = try height(tasks(task(p("A")), task(p("B"), tasks(task(p("C")), task(p("D"))))))
            let ticked = try height(tasks(task(p("A"), checked: true), task(p("B"), checked: true, tasks(task(p("C"), checked: true), task(p("D"))))))
            want(near(ticked, unticked), "\(label): ticked \(ticked)pt, unticked \(unticked)pt")

            // Mixed nesting: a task list in a bullet, and bullets in a task, as tall as bullets.
            let bulletInBullet = try height(bullets(p("Outer") + bullets(p("Inner"))))
            let taskInBullet = try height(bullets(p("Outer") + tasks(task(p("Inner")))))
            let bulletInTask = try height(tasks(task(p("Outer"), bullets(p("Inner")))))
            want(near(taskInBullet, bulletInBullet), "\(label): a task list in a bullet \(taskInBullet)pt, bullets \(bulletInBullet)pt")
            want(near(bulletInTask, bulletInBullet), "\(label): bullets in a task \(bulletInTask)pt, in a bullet \(bulletInBullet)pt")
            // A task list in a task list takes 0.25rem margins, not 0.75rem.
            let taskInTask = try height(tasks(task(p("Outer"), tasks(task(p("Inner"))))))
            want(near(taskInTask, bulletInTask - 8 / 19.2 * em), "\(label): a task list in a task \(taskInTask)pt, want \(bulletInTask - 8 / 19.2 * em)pt")

            // An item that opens with a heading, a quote or a code block is as tall as a
            // bullet's and a numbered one's. Beside a code block the marker is top-aligned
            // and keeps one line of the text's size, never the enlarged bullet's line.
            for first in ["<h2>Heading</h2>", "<blockquote><p>Quoted</p></blockquote>", "<pre><code>let a = 1</code></pre>"] {
                let b = try height(bullets(first))
                let t = try height(tasks(task(first)))
                let n = try height(numbers(first))
                want(near(t, b), "\(label): a task opening with \(first) is \(t)pt, a bullet \(b)pt")
                want(near(n, b), "\(label): a numbered item opening with \(first) is \(n)pt, a bullet \(b)pt")
            }
            // Beside a rule the top-aligned marker sets the row's height: a bullet's is a
            // line of the text's size, as a number's is. The task box is a symbol about
            // 4pt taller than a line and keeps its height here, so it is not compared.
            let bulletRule = try height(bullets("<hr>"))
            let numberRule = try height(numbers("<hr>"))
            want(near(bulletRule, numberRule), "\(label): a bullet item opening with a rule is \(bulletRule)pt, a numbered one \(numberRule)pt")
            notes.append("\(label): bullets \(String(format: "%.1f", bulletPitch)), tasks \(String(format: "%.1f", taskPitch))")
        }
        if !failures.isEmpty { throw Failure(description: failures.joined(separator: " | ")) }
        return notes.joined(separator: "; ")
    }

    private func checklistLook() async throws -> String? {
        let c = try await editor("<p>first</p><p>second</p><p></p>")
        let view = c.textView
        view.selectedRange = NSRange(location: 0, length: 8)
        c.toggleList(.task)
        await settle()
        let open = "<li data-checked=\"false\" data-type=\"taskItem\"><label><input type=\"checkbox\" disabled=\"\"><span></span></label><div>"
        try expect(html(c) == "<ul data-type=\"taskList\">\(open)<p>first</p></div></li>\(open)<p>second</p></div></li></ul><p></p>", "checklist button: \(html(c))")
        try expect(c.currentBlock.listKind == .task, "the toolbar does not show the checklist")
        c.toggleList(.task)
        await settle()
        try expect(html(c) == "<p>first</p><p>second</p><p></p>", "checklist off: \(html(c))")

        // A ticked item and the item nested in it are struck through and faded; the item
        // after is not. Boxes sit in the margin, left of the text.
        let done = "<li data-checked=\"true\" data-type=\"taskItem\"><label><input type=\"checkbox\" checked=\"\" disabled=\"\"><span></span></label><div>"
        let d = try await editor("<ul data-type=\"taskList\">\(done)<p>parent</p><ul><li><p>child</p></li></ul></div></li>\(open)<p>after</p></div></li></ul><p></p>")
        let storage = d.textView.textStorage
        func struck(_ text: String) throws -> Bool { storage.attribute(.strikethroughStyle, at: try location(of: text, in: d), effectiveRange: nil) != nil }
        let struckNow = (try struck("parent"), try struck("child"), try struck("after"))
        try expect(struckNow == (true, true, false), "struck: parent, child, after = \(struckNow)")
        d.toggleTask(at: try location(of: "parent", in: d))
        await settle()
        try expect(try !struck("parent") && !struck("child"), "still struck after unticking")
        d.textView.layoutIfNeeded()
        for text in ["parent", "after"] {
            let (boxPoint, textPoint) = try box(of: text, in: d)
            try expect(boxPoint.x < textPoint.x && boxPoint.x > 0, "\(text): box at \(boxPoint.x), text at \(textPoint.x)")
        }

        // An empty last task item shows its box, and the box ticks.
        let e = try await editor("<p></p>")
        e.toggleList(.task)
        await settle()
        e.textView.layoutIfNeeded()
        try expect(!e.trailingMarker.isHidden && e.trailingMarkerLabel == EditorStyle.uncheckedLabel, "empty task item: \(e.trailingMarkerLabel ?? "hidden")")
        let center = CGPoint(x: e.trailingMarker.frame.midX, y: e.trailingMarker.frame.midY)
        try expect(e.checkboxLocation(at: center) == 0, "the empty item's box takes no tap")
        e.toggleTask(at: 0)
        await settle()
        e.textView.layoutIfNeeded()
        try expect(e.trailingMarkerLabel == EditorStyle.checkedLabel && html(e).contains("data-checked=\"true\""), "empty item after the tap: \(html(e))")

        // The fade compounds, as the web's nested opacity does: text in a ticked item
        // inside a ticked one is at 36%, its box at 60%, an unticked sibling's text at 60%.
        let n = try await editor("<ul data-type=\"taskList\">\(done)<p>outer</p><ul data-type=\"taskList\">\(done)<p>inner</p></div></li>\(open)<p>sibling</p></div></li></ul></div></li></ul><p></p>")
        let nested = n.textView.textStorage
        func alpha(_ text: String) throws -> CGFloat {
            let color = nested.attribute(.foregroundColor, at: try location(of: text, in: n), effectiveRange: nil) as? UIColor
            return color?.resolvedColor(with: n.textView.traitCollection).cgColor.alpha ?? -1
        }
        func fadeLevels(_ text: String) throws -> Int { nested.attribute(.yidhanMarkerFaded, at: try location(of: text, in: n), effectiveRange: nil) as? Int ?? 0 }
        let alphas = (try alpha("outer"), try alpha("inner"), try alpha("sibling"))
        try expect(abs(alphas.0 - 0.6) < 0.01 && abs(alphas.1 - 0.36) < 0.01 && abs(alphas.2 - 0.6) < 0.01, "text alpha: outer, inner, sibling = \(alphas)")
        let levels = (try fadeLevels("outer"), try fadeLevels("inner"), try fadeLevels("sibling"))
        try expect(levels == (0, 1, 1), "box fade levels: outer, inner, sibling = \(levels)")
        return nil
    }

    /// The text view as it is on screen (`drawHierarchy`), in an RGBA bitmap of 8 bits a
    /// component set up here, so the byte layout is known.
    private struct Screen {
        let bytes: [UInt8]
        let width: Int
        let height: Int
        let scale: CGFloat
        let origin: CGPoint

        struct Ink: CustomStringConvertible {
            /// The pixel most distinct from the background, as RGBA from 0 to 1.
            let color: [CGFloat]
            /// How far that pixel is from the background, RGBA distance from 0 to 2.
            let contrast: CGFloat
            /// How many pixels are at least half as far: the stroke's weight.
            let coverage: Int
            var description: String {
                "rgba(\(color.map { String(format: "%.2f", $0) }.joined(separator: ","))) contrast \(String(format: "%.2f", contrast)) coverage \(coverage)"
            }
        }

        /// What is drawn in `rect` (text view coordinates) against its top-left pixel.
        func ink(in rect: CGRect) -> Ink? {
            let local = rect.offsetBy(dx: -origin.x, dy: -origin.y)
            let x0 = max(0, Int(local.minX * scale)), x1 = min(width, Int(local.maxX * scale))
            let y0 = max(0, Int(local.minY * scale)), y1 = min(height, Int(local.maxY * scale))
            guard x1 > x0, y1 > y0 else { return nil }
            func pixel(_ x: Int, _ y: Int) -> [CGFloat] { (0..<4).map { CGFloat(bytes[(y * width + x) * 4 + $0]) / 255 } }
            let background = pixel(x0, y0)
            var distances: [CGFloat] = []
            var most: (distance: CGFloat, color: [CGFloat]) = (0, background)
            for y in y0..<y1 {
                for x in x0..<x1 {
                    let color = pixel(x, y)
                    let distance = zip(color, background).map { ($0 - $1) * ($0 - $1) }.reduce(0, +).squareRoot()
                    distances.append(distance)
                    if distance > most.distance { most = (distance, color) }
                }
            }
            return Ink(color: most.color, contrast: most.distance, coverage: distances.filter { $0 >= most.distance / 2 && $0 > 0 }.count)
        }
    }

    private func screen(of view: UIView) throws -> Screen {
        let scale: CGFloat = 3
        let width = Int(ceil(view.bounds.width * scale)), height = Int(ceil(view.bounds.height * scale))
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {
            throw Failure(description: "no bitmap for \(view.bounds.size)")
        }
        // Row 0 of the bitmap is the top of the view.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        UIGraphicsPushContext(context)
        let drawn = view.drawHierarchy(in: CGRect(origin: .zero, size: view.bounds.size), afterScreenUpdates: true)
        UIGraphicsPopContext()
        try expect(drawn, "the text view did not draw")
        guard let data = context.data else { throw Failure(description: "no pixels") }
        let bytes = Array(UnsafeBufferPointer(start: data.bindMemory(to: UInt8.self, capacity: width * height * 4), count: width * height * 4))
        return Screen(bytes: bytes, width: width, height: height, scale: scale, origin: view.bounds.origin)
    }

    /// The empty last item's box, on screen, against the box the fragment draws for the
    /// item `reference` in the same state. Every note here puts that item just above the
    /// empty one, in the same list.
    private func trailingBoxFade() async throws -> String? {
        var readings: [String] = []
        var contrasts: [String: CGFloat] = [:]
        func measure(_ name: String, _ c: NoteEditorController, reference: String) async throws {
            await settle()
            c.textView.layoutIfNeeded()
            let box = c.trailingMarker
            let state = "box hidden=\(box.isHidden) frame=\(box.frame) label=\(c.trailingMarkerLabel ?? "none")"
            guard !box.isHidden, c.trailingMarkerLabel != nil else { throw Failure(description: "\(name): no box on the empty last item; \(state)") }
            let screen = try screen(of: c.textView)
            let referenceFrame = try boxFrame(of: reference, in: c)
            guard let trailing = screen.ink(in: box.frame.insetBy(dx: -2, dy: -2)),
                  let drawn = screen.ink(in: referenceFrame.insetBy(dx: -2, dy: -2)) else {
                throw Failure(description: "\(name): a box is off screen; \(state), reference at \(referenceFrame)")
            }
            let detail = "\(state); empty item's box \(trailing); \(reference)'s box at \(referenceFrame) \(drawn)"
            readings.append("\(name): \(String(format: "%.2f", trailing.contrast)) against \(String(format: "%.2f", drawn.contrast))")
            contrasts[name] = trailing.contrast
            try expect(drawn.contrast > 0.1, "\(name): the reference box draws nothing; \(detail)")
            let colour = zip(trailing.color, drawn.color).map { abs($0 - $1) }.max() ?? 1
            let contrast = trailing.contrast / drawn.contrast
            let coverage = CGFloat(trailing.coverage) / CGFloat(max(drawn.coverage, 1))
            try expect(colour < 0.08 && contrast > 0.85 && contrast < 1.15 && coverage > 0.7 && coverage < 1.4,
                       "\(name): the empty item's box is not drawn as the item's above (colour off by \(String(format: "%.2f", colour)), contrast ratio \(String(format: "%.2f", contrast)), coverage ratio \(String(format: "%.2f", coverage))); \(detail)")
            try expect(abs(box.frame.minX - referenceFrame.minX) < 1 && abs(box.frame.width - referenceFrame.width) < 1,
                       "\(name): the empty item's box is not in line with the item's above; \(detail)")
        }
        do {
            try await trailingBoxSteps(measure)
            // On screen, faded must read lighter than full colour, or the comparisons above
            // say nothing about the fade.
            if let faded = contrasts["inside a ticked item"], let full = contrasts["after unticking the parent"] {
                try expect(faded / full > 0.4 && faded / full < 0.8, "faded reads \(faded) and full colour \(full) on screen")
            }
        } catch {
            // The readings so far, so a failed run still shows them.
            throw Failure(description: "\(error); readings so far: \(readings.isEmpty ? "none" : readings.joined(separator: ", "))")
        }
        return readings.joined(separator: ", ")
    }

    private func trailingBoxSteps(_ measure: (String, NoteEditorController, String) async throws -> Void) async throws {
        let open = "<li data-checked=\"false\" data-type=\"taskItem\"><label><input type=\"checkbox\" disabled=\"\"><span></span></label><div>"
        let done = "<li data-checked=\"true\" data-type=\"taskItem\"><label><input type=\"checkbox\" checked=\"\" disabled=\"\"><span></span></label><div>"
        func task(_ items: String) -> String { "<ul data-type=\"taskList\">\(items)</ul>" }
        let reference = "\(open)<p>ref</p></div></li>"
        let empty = "\(open)<p></p></div></li>"

        // Inside a ticked item: faded, like the box above it.
        let inTicked = try await editor(task("\(done)<p>parent</p>\(task(reference + empty))</div></li>"))
        try await measure("inside a ticked item", inTicked, "ref")
        // Unticking the parent brings both back to full colour.
        inTicked.toggleTask(at: try location(of: "parent", in: inTicked))
        try await measure("after unticking the parent", inTicked, "ref")

        // Must not fire: a box in an unticked item, and one nested in an unticked item
        // beside a ticked one.
        let alone = try await editor(task(reference + empty))
        try await measure("an unticked top-level item", alone, "ref")
        let beside = try await editor(task("\(done)<p>done</p></div></li>\(open)<p>open</p>\(task(reference + empty))</div></li>"))
        try await measure("nested in an unticked item beside a ticked one", beside, "ref")

        // An item's own tick does not fade its own box, as on the web. The box is placed
        // again on the next layout, so read it after one.
        alone.toggleTask(at: try location(of: "ref", in: alone))
        alone.toggleTask(at: alone.engine.string.length)
        await settle()
        alone.textView.layoutIfNeeded()
        try expect(html(alone).components(separatedBy: "data-checked=\"true\"").count == 3, "the two items did not tick: \(html(alone))")
        try expect(alone.trailingMarkerLabel == EditorStyle.checkedLabel, "the empty item ticked, but its box after layout is \(alone.trailingMarkerLabel ?? "hidden")")
        try await measure("a ticked top-level item's own box", alone, "ref")
    }

    private func listMarkedText() async throws -> String? {
        let c = try await editor("<ul><li><p>a</p></li><li><p></p></li></ul><p>z</p>")
        let view = c.textView
        view.selectedRange = NSRange(location: 2, length: 0)
        view.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0))
        await settle()
        // While composing, Return goes to the input method; the list rules do not run.
        try expect(c.textView(view, shouldChangeTextIn: view.selectedRange, replacementText: "\n"), "Return was taken while composing")
        try expect(html(c) == "<ul><li><p>a</p></li><li><p></p></li></ul><p>z</p>", "the item changed while composing: \(html(c))")
        try expect(view.markedTextRange != nil, "the composition ended")
        // A list key commits the text first, so the item is not empty and Return splits it.
        c.press(.returnKey)
        await settle()
        try expect(html(c) == "<ul><li><p>a</p></li><li><p>\u{304B}</p></li><li><p></p></li></ul><p>z</p>", "after commit and Return: \(html(c))")
        return nil
    }

    private func longList() async throws -> String? {
        let items = (1...2_000).map { "<li><p>Item \($0)</p></li>" }.joined()
        let c = try await editor("<ol>\(items)</ol><p></p>")
        let view = c.textView
        view.selectedRange = NSRange(location: NSMaxRange((view.text as NSString).range(of: "Item 1000")), length: 0)
        c.scrollCaretIntoView()
        await settle()
        let started = CFAbsoluteTimeGetCurrent()
        type("\n", in: c)
        let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
        await settle()
        try expect(c.caretIsVisible, "caret off screen after Return")
        type("new", in: c)
        await settle()
        try expect(c.caretIsVisible, "caret off screen after typing")
        let labels = markers(c)
        try expect(labels.count == 2_001 && labels[1_000] == "1001." && labels.last == "2001.", "markers \(labels.count), \(labels.last ?? "")")
        try expect(ms < 1_000, "Return took \(Int(ms)) ms")
        return "Return \(Int(ms)) ms, last layout \(Int(c.lastLayoutMilliseconds)) ms"
    }

    private func longNote() async throws -> String? {
        let html = try RendererFixtures.html(named: RendererFixtures.longNoteName)
        let started = CFAbsoluteTimeGetCurrent()
        let controller = try await editor(html)
        let load = (CFAbsoluteTimeGetCurrent() - started) * 1000
        try expect(controller.textView.textStorage.string.components(separatedBy: "\n").count == 5000, "not 5,000 paragraphs")
        controller.placeCaretAtEnd()
        await settle()
        try expect(controller.caretIsVisible, "caret not visible at the end after load")
        var slowest: Double = 0
        for character in "typing at the end" {
            let keystroke = CFAbsoluteTimeGetCurrent()
            type(String(character), in: controller)
            slowest = max(slowest, (CFAbsoluteTimeGetCurrent() - keystroke) * 1000)
            await settle()
            try expect(controller.caretIsVisible, "caret off screen after typing \(character)")
        }
        type("\n", in: controller)
        type("new paragraph", in: controller)
        await settle()
        try expect(controller.caretIsVisible, "caret off screen after Return")
        try expect(slowest < 250, "a keystroke took \(Int(slowest)) ms")
        try expect(controller.usesTextKit2, "fell back to TextKit 1")
        return "load \(Int(load)) ms, slowest keystroke \(Int(slowest)) ms, last layout \(Int(controller.lastLayoutMilliseconds)) ms"
    }
}

// MARK: - 167-5: paste, Smart typography, title, the three screens, failed saves

extension EditorSelfCheck {
    fileprivate static let pasteSource = #"<h2 style="color:red">Head</h2><p>A <a href="javascript:alert(1)">link</a> <b>bold</b> <u>u</u> <span style="font-family:Georgia">font</span></p><img src="https://example.com/a.png"><table><tr><td>c1</td><td>c2</td></tr></table><script>hidden()</script><style>p{}</style>"#

    fileprivate func pasteboard(html: String? = nil, rtf: NSAttributedString? = nil, text: String? = nil) throws -> UIPasteboard {
        let board = UIPasteboard.withUniqueName()
        var item: [String: Any] = [:]
        if let html { item[UTType.html.identifier] = Data(html.utf8) }
        if let rtf {
            item[UTType.rtf.identifier] = try rtf.data(from: NSRange(location: 0, length: rtf.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        }
        if let text { item[UTType.utf8PlainText.identifier] = text }
        board.items = [item]
        return board
    }

    fileprivate func pasteFromPasteboard() async throws -> String? {
        // HTML: only text, bold and the heading survive. One undo step back to the start.
        var c = try await editor("<p>ab</p>")
        c.textView.selectedRange = NSRange(location: 1, length: 0)
        let board = try pasteboard(html: Self.pasteSource, text: "plain fallback")
        c.paste(from: board, plainTextOnly: false)
        await settle()
        let expected = "<p>aHead</p><p>A link <strong>bold</strong> <u>u</u> font</p><p>c1c2b</p>"
        try expect(saved(c) == expected, "html paste: \(saved(c))")
        let undo = try requireUndo(c.textView)
        var steps = 0
        while undo.canUndo, steps < 5 { undo.undo(); steps += 1; await settle() }
        try expect(steps == 1 && html(c) == "<p>ab</p>", "html paste undo: \(steps) steps, left \(html(c))")
        // Paste and Match Style reads the text only.
        c.textView.selectedRange = NSRange(location: 1, length: 0)
        c.paste(from: board, plainTextOnly: true)
        try expect(saved(c) == "<p>aplain fallbackb</p>", "match style: \(saved(c))")
        c.textView.removeFromSuperview()

        // RTF from another app: bold and italic from the fonts, and the link; the colour goes.
        c = try await editor("<p></p>")
        let rich = NSMutableAttributedString(string: "plain ", attributes: [.font: UIFont.systemFont(ofSize: 14)])
        rich.append(NSAttributedString(string: "bold", attributes: [.font: UIFont.boldSystemFont(ofSize: 14), .link: URL(string: "https://example.com/")!, .foregroundColor: UIColor.red]))
        rich.append(NSAttributedString(string: "\nnext", attributes: [.font: UIFont.italicSystemFont(ofSize: 14)]))
        c.paste(from: try pasteboard(rtf: rich), plainTextOnly: false)
        try expect(saved(c) == "<p>plain <a target=\"_blank\" rel=\"noopener noreferrer\" href=\"https://example.com/\"><strong>bold</strong></a></p><p><em>next</em></p>", "rtf paste: \(saved(c))")
        c.textView.removeFromSuperview()

        // Plain text in a list item, and Markdown. The second line is a second paragraph
        // of the same item, as the web stores it (`paste/textIntoAListItem`, 171-4).
        c = try await editor("<ul><li><p>ab</p></li></ul><p></p>")
        c.textView.selectedRange = NSRange(location: 1, length: 0)
        c.paste(from: try pasteboard(text: "one\ntwo"), plainTextOnly: false)
        try expect(saved(c) == "<ul><li><p>aone</p><p>twob</p></li></ul><p></p>", "text in a list: \(saved(c))")
        c.textView.removeFromSuperview()
        c = try await editor("<p></p>")
        c.paste(from: try pasteboard(text: "# Title\n\n- **one**\n- two"), plainTextOnly: false)
        try expect(saved(c) == "<h1>Title</h1><ul><li><p><strong>one</strong></p></li><li><p>two</p></li></ul><p></p>", "markdown: \(saved(c))")
        // An image alone pastes nothing.
        let imageBoard = UIPasteboard.withUniqueName()
        imageBoard.image = UIImage(systemName: "star")
        let before = saved(c)
        c.paste(from: imageBoard, plainTextOnly: false)
        try expect(saved(c) == before, "an image pasted something")
        return "html, match style, rtf, text, markdown, image"
    }

    fileprivate func pasteWhenNotEditable() async throws -> String? {
        let c = try await editor("<p>ab</p>")
        var edits = 0
        c.onEdit = { edits += 1 }
        c.textView.isEditable = false
        let board = try pasteboard(html: "<p>x</p>", text: "x")
        c.paste(from: board, plainTextOnly: false)
        c.paste(.plainText("y", marks: []))
        try expect(!c.textView.canPerformAction(#selector(UIResponderStandardEditActions.paste(_:)), withSender: nil), "paste offered")
        try expect(!c.textView.canPerformAction(#selector(UIResponderStandardEditActions.toggleBoldface(_:)), withSender: nil), "bold offered")
        let range = c.textView.textRange(from: c.textView.beginningOfDocument, to: c.textView.beginningOfDocument)!
        _ = c.textPasteConfigurationSupporting(c.textView, performPasteOf: NSAttributedString(string: "dropped"), to: range)
        await settle()
        try expect(saved(c) == "<p>ab</p>" && edits == 0 && !c.session.isChanged, "changed: \(saved(c)), edits \(edits)")
        return nil
    }

    fileprivate func dropIsPlainText() async throws -> String? {
        let c = try await editor("<p>ab</p>")
        let start = c.textView.position(from: c.textView.beginningOfDocument, offset: 1)!
        let range = c.textView.textRange(from: start, to: start)!
        let dropped = NSMutableAttributedString(string: "<b>x</b> ")
        dropped.append(NSAttributedString(string: "link", attributes: [.link: URL(string: "javascript:alert(1)")!, .font: UIFont.boldSystemFont(ofSize: 30)]))
        _ = c.textPasteConfigurationSupporting(c.textView, performPasteOf: dropped, to: range)
        await settle()
        try expect(saved(c) == "<p>a&lt;b&gt;x&lt;/b&gt; linkb</p>", "drop: \(saved(c))")
        let undo = try requireUndo(c.textView)
        undo.undo()
        await settle()
        try expect(html(c) == "<p>ab</p>" && !undo.canUndo, "drop undo left \(html(c))")
        return nil
    }

    fileprivate func smartTypographyChecks() async throws -> String? {
        // Opening rewrites nothing.
        let stored = "<p>\"q\" -- it's ...</p>"
        var c = try await editor(stored)
        try expect(c.textView.text == "\"q\" -- it's ...", "open rewrote: \(c.textView.text ?? "")")
        try expect(c.textView.smartQuotesType == .no && c.textView.smartDashesType == .no && c.textView.smartInsertDeleteType == .no, "iOS smart punctuation on")
        try expect(c.textView.autocorrectionType != .no && c.textView.spellCheckingType != .no, "autocorrect or spell check off")
        try expect(!c.session.isChanged, "open is a change")
        c.textView.removeFromSuperview()

        // Typing runs each rule.
        c = try await editor("<p></p>")
        type("\"Hi\" it's a--b...", in: c)
        try expect(c.textView.text == "“Hi” it’s a—b…", "typed: \(c.textView.text ?? "")")
        // Backspace straight after a rule puts back what was typed.
        backspace(in: c)
        try expect(c.textView.text == "“Hi” it’s a—b...", "backspace after a rule: \(c.textView.text ?? "")")
        backspace(in: c)
        try expect(c.textView.text == "“Hi” it’s a—b..", "second backspace: \(c.textView.text ?? "")")
        c.textView.removeFromSuperview()

        // Forward delete straight after a rule deletes forward; it does not undo the rule
        // (review finding, PR 346).
        c = try await editor("<p>ab</p>")
        c.textView.selectedRange = NSRange(location: 1, length: 0)
        type("--", in: c)
        try expect(c.textView.text == "a—b", "dash before b: \(c.textView.text ?? "")")
        forwardDelete(in: c)
        try expect(c.textView.text == "a—", "forward delete after a rule: \(c.textView.text ?? "")")
        c.textView.removeFromSuperview()

        // A rule and the typed character are one undo step, apart from the typing before.
        c = try await editor("<p></p>")
        let undo = try requireUndo(c.textView)
        type("a-", in: c)
        // Separate keystrokes are separate run-loop events, as UndoManager groups them.
        await settle()
        type("-", in: c)
        await settle()
        try expect(c.textView.text == "a—", "dash: \(c.textView.text ?? "")")
        undo.undo()
        await settle()
        try expect(c.textView.text == "a-", "undo of the rule left \(c.textView.text ?? "")")
        c.textView.removeFromSuperview()

        // Paste never runs a rule, nor does the next keystroke reach back into it.
        c = try await editor("<p></p>")
        c.paste(from: try pasteboard(text: "\"a\" -- b... 'c'"), plainTextOnly: false)
        type("x", in: c)
        try expect(c.textView.text == "\"a\" -- b... 'c'x", "paste rewritten: \(c.textView.text ?? "")")
        c.textView.removeFromSuperview()

        // Off: typing is stored as typed.
        c = try await editor("<p></p>")
        c.smartTypography = false
        type("\"a\" --", in: c)
        try expect(c.textView.text == "\"a\" --", "off still replaced: \(c.textView.text ?? "")")
        return nil
    }

    fileprivate func undoAfterReplacement() async throws -> String? {
        let c = try await editor("<p>mine</p>")
        c.textView.selectedRange = NSRange(location: 4, length: 0)
        type(" typed", in: c)
        c.toggleMark(.bold)
        type("b", in: c)
        guard case .editable(let remote) = FidelityGate.open("<h2>theirs</h2><p>x</p>") else { throw Failure(description: "fixture") }
        c.replaceDocument(with: remote)
        await settle()
        let undo = try requireUndo(c.textView)
        try expect(!undo.canUndo && !c.canUndo, "undo still possible")
        undo.undo()
        c.undo()
        await settle()
        try expect(html(c) == "<h2>theirs</h2><p>x</p>", "undo brought back: \(html(c))")
        try expect(!c.session.isChanged && c.session.takeSave() == nil, "a replacement is a change")
        type("!", in: c)
        undo.undo()
        await settle()
        try expect(html(c) == "<h2>theirs</h2><p>x</p>", "undo after typing: \(html(c))")
        try expect(!undo.canUndo, "undo reaches past the replacement")
        return nil
    }

    // MARK: Screens

    fileprivate final class CountingStore: NoteWriteStore {
        let userId: LowercaseUUID
        var failing = false
        var writes: [NoteWrite] = []
        var attempts = 0
        init(userId: LowercaseUUID) { self.userId = userId }
        func apply(_ write: NoteWrite) throws {
            attempts += 1
            if failing { throw CocoaError(.fileWriteOutOfSpace) }
            writes.append(write)
        }
    }

    fileprivate static let user = LowercaseUUID("00000000-0000-4000-8000-000000001675")!
    fileprivate static let noteId = LowercaseUUID("00000000-0000-4000-8000-0000000016c5")!

    fileprivate func fakeKey(_ passphrase: String) async throws -> MasterKey {
        try await Task.detached {
            try KeyDerivation.legacyMasterKey(passphrase: passphrase, salt: Data(repeating: 0x15, count: 16))
        }.value
    }

    fileprivate static func fields(_ sealed: EncryptedNote) -> StoredNoteFields {
        StoredNoteFields(title: "", content: "", encryptedPayload: sealed.ciphertext, encryptionIv: sealed.iv, encryptionVersion: sealed.version, contentHash: sealed.contentHash)
    }

    fileprivate func opening(_ html: String, title: String, sealedWith seal: MasterKey, openedWith key: MasterKey) throws -> NoteScreenOpening {
        let sealed = try NoteCipher.encrypt(ValidatedNote(title: title, content: html), noteId: Self.noteId, userId: Self.user, keys: seal)
        let fields = StoredNoteFields(title: "", content: "", encryptedPayload: sealed.ciphertext, encryptionIv: sealed.iv, encryptionVersion: sealed.version, contentHash: sealed.contentHash)
        return try NoteScreenOpening.open(fields, noteId: Self.noteId, userId: Self.user, keys: key, mayEdit: true)
    }

    fileprivate func host(_ model: NoteScreenModel) async -> UIHostingController<NoteScreen<EmptyView>> {
        let hosting = UIHostingController(rootView: NoteScreen(model: model))
        hosting.view.frame = host.bounds.isEmpty ? CGRect(x: 0, y: 0, width: 390, height: 420) : host.bounds
        host.addSubview(hosting.view)
        hosting.view.layoutIfNeeded()
        await settle()
        return hosting
    }

    fileprivate func textInputs(in view: UIView) -> [UIView] {
        var found: [UIView] = []
        if let text = view as? UITextView, text.isEditable { found.append(text) }
        if view is UITextField { found.append(view) }
        for subview in view.subviews { found += textInputs(in: subview) }
        return found
    }

    fileprivate func screenKeys() async throws -> MasterKey { try await fakeKey("fake self-check passphrase 167-5") }

    fileprivate func noteScreenStates() async throws -> String? {
        let key = try await screenKeys()
        let other = try await fakeKey("another fake self-check passphrase")
        let store = CountingStore(userId: Self.user)
        var saversMade = 0
        func model(_ opening: NoteScreenOpening) -> NoteScreenModel {
            NoteScreenModel(opening: opening) { note, session in
                saversMade += 1
                return NoteAutosaver(note: note, session: session, store: store, keys: { HeldKeys(keys: key, userId: Self.user) })
            }
        }

        // Read-only: outside the subset (a fourth-level heading, which the web's editor never
        // writes; links are editable since 171-2, quotes since 171-3, centred text since
        // 171-4). No text view takes input; paste, Undo and the shortcuts sent up the
        // responder chain reach nothing; nothing is saved.
        let readOnly = model(try opening("<h4>fourth</h4><p></p>", title: "Fake", sealedWith: key, openedWith: key))
        guard case .readOnly(let note, _) = readOnly.content, note.why == .outsideSubset(.headingLevel) else { throw Failure(description: "not read-only") }
        let readOnlyHost = await host(readOnly)
        try expect(textInputs(in: readOnlyHost.view).isEmpty, "read-only has a text input")
        for action in [#selector(UIResponderStandardEditActions.paste(_:)), #selector(UIResponderStandardEditActions.toggleBoldface(_:)), #selector(UIResponderStandardEditActions.cut(_:)), #selector(UIResponderStandardEditActions.delete(_:))] {
            UIApplication.shared.sendAction(action, to: nil, from: nil, for: nil)
        }
        readOnlyHost.view.undoManager?.undo()
        readOnly.requestClose()
        try expect(readOnly.autosaver == nil && readOnly.controller == nil && readOnly.copyText == nil, "read-only holds an editor")
        readOnlyHost.view.removeFromSuperview()

        // Editing off for the account opens read-only too.
        guard case .readOnly(let off) = try NoteScreenOpening.open(
            { let sealed = try NoteCipher.encrypt(ValidatedNote(title: "", content: "<p>a</p>"), noteId: Self.noteId, userId: Self.user, keys: key)
              return StoredNoteFields(title: "", content: "", encryptedPayload: sealed.ciphertext, encryptionIv: sealed.iv, encryptionVersion: sealed.version, contentHash: sealed.contentHash) }(),
            noteId: Self.noteId, userId: Self.user, keys: key, mayEdit: false), off.why == .editingOff else {
            throw Failure(description: "editing off opened editable")
        }

        // Locked: ciphertext this key cannot open.
        let locked = model(try opening("<p>a</p>", title: "Fake", sealedWith: other, openedWith: key))
        guard case .locked = locked.content else { throw Failure(description: "not locked") }
        let lockedHost = await host(locked)
        try expect(textInputs(in: lockedHost.view).isEmpty, "locked has a text input")
        locked.requestClose()
        lockedHost.view.removeFromSuperview()
        try expect(saversMade == 0 && store.attempts == 0, "a read-only or locked note made a saver (\(saversMade)) or a write (\(store.attempts))")

        // Editable: the title field and the editor take input.
        let editable = model(try opening("<p>a</p>", title: "Fake", sealedWith: key, openedWith: key))
        let editableHost = await host(editable)
        try expect(textInputs(in: editableHost.view).count == 2, "editable inputs: \(textInputs(in: editableHost.view).count)")
        try expect(saversMade == 1, "savers \(saversMade)")
        editable.requestClose()
        try expect(store.attempts == 0, "an unedited note was written")
        editableHost.view.removeFromSuperview()
        return "read-only, editing off, locked, editable"
    }

    fileprivate func titleField() async throws -> String? {
        let key = try await screenKeys()
        let store = CountingStore(userId: Self.user)
        let model = NoteScreenModel(opening: try opening("<p>body</p>", title: "", sealedWith: key, openedWith: key)) { note, session in
            NoteAutosaver(note: note, session: session, store: store, keys: { HeldKeys(keys: key, userId: Self.user) })
        }
        let hosting = await host(model)
        defer { hosting.view.removeFromSuperview() }
        let title = model.titleView
        guard let controller = model.controller, let saver = model.autosaver else { throw Failure(description: "not editable") }
        title.becomeFirstResponder()
        await settle()
        for character in "  <b>x</b> &amp; 👩‍💻 cafe\u{301}" {
            let string = String(character)
            if title.delegate?.textView?(title, shouldChangeTextIn: title.selectedRange, replacementText: string) ?? true { title.insertText(string) }
        }
        // A typed Return inserts nothing and moves to the start of the body.
        let allowed = title.delegate?.textView?(title, shouldChangeTextIn: title.selectedRange, replacementText: "\n") ?? true
        await settle()
        try expect(!allowed && !title.text.contains("\n"), "Return typed a newline")
        try expect(controller.textView.isFirstResponder && controller.textView.selectedRange == NSRange(location: 0, length: 0), "Return did not move to the body")
        // A pasted newline stays.
        let board = UIPasteboard.general
        let previous = board.items
        board.string = "\nline two "
        title.becomeFirstResponder()
        title.selectedRange = NSRange(location: (title.text as NSString).length, length: 0)
        title.paste(nil)
        board.items = previous
        try expect(Array(saver.title.utf8) == Array("  <b>x</b> &amp; 👩‍💻 cafe\u{301}\nline two ".utf8), "title held: \(saver.title.debugDescription)")
        try expect(saver.flush(.close), "save failed: \(saver.state)")
        guard let write = store.writes.last else { throw Failure(description: "no write") }
        let opened = try NoteCipher.read(Self.fields(write.encrypted), noteId: Self.noteId, userId: Self.user, keys: key)
        try expect(Array(opened.title.utf8) == Array("<b>x</b> &amp; 👩‍💻 cafe\u{301}\nline two".utf8), "stored title: \(opened.title.debugDescription)")
        try expect(opened.content == "<p>body</p>", "body changed: \(opened.content)")
        return nil
    }

    fileprivate func screenModel(_ html: String, title: String, store: CountingStore, key: MasterKey) throws -> NoteScreenModel {
        NoteScreenModel(opening: try opening(html, title: title, sealedWith: key, openedWith: key)) { note, session in
            NoteAutosaver(note: note, session: session, store: store, keys: { HeldKeys(keys: key, userId: Self.user) })
        }
    }

    fileprivate func lastWrite(_ store: CountingStore, key: MasterKey) throws -> (title: String, content: String) {
        guard let write = store.writes.last else { throw Failure(description: "nothing written") }
        let opened = try NoteCipher.read(Self.fields(write.encrypted), noteId: Self.noteId, userId: Self.user, keys: key)
        return (opened.title, opened.content)
    }

    /// Second review (PR 346): each save, Copy and flush commits the title's and the
    /// body's composing text first. No settle between the composing and the read, so it
    /// does not depend on when UIKit calls the delegate.
    fileprivate func composingBeforeEverySave() async throws -> String? {
        let key = try await screenKeys()
        var done: [String] = []
        // Body composing, then Close at once.
        do {
            let store = CountingStore(userId: Self.user)
            let model = try screenModel("<p>ab</p>", title: "T", store: store, key: key)
            let hosting = await host(model)
            defer { hosting.view.removeFromSuperview() }
            guard let c = model.controller else { throw Failure(description: "not editable") }
            c.textView.becomeFirstResponder()
            c.textView.selectedRange = NSRange(location: 2, length: 0)
            c.textView.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0))
            model.requestClose()
            let closed = try lastWrite(store, key: key).content
            try expect(closed == "<p>ab\u{304B}</p>", "close: \(closed)")
            done.append("body close")
        }
        // Title and body composing, then each flush reason.
        for reason in [NoteAutosaver.Reason.background, .lock] {
            let store = CountingStore(userId: Self.user)
            let model = try screenModel("<p>ab</p>", title: "T", store: store, key: key)
            let hosting = await host(model)
            defer { hosting.view.removeFromSuperview() }
            guard let c = model.controller else { throw Failure(description: "not editable") }
            model.titleView.becomeFirstResponder()
            model.titleView.selectedRange = NSRange(location: 1, length: 0)
            model.titleView.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0))
            c.textView.becomeFirstResponder()
            c.textView.selectedRange = NSRange(location: 2, length: 0)
            c.textView.setMarkedText("\u{304D}", selectedRange: NSRange(location: 1, length: 0))
            try expect(model.flush(reason), "\(reason) flush failed")
            let written = try lastWrite(store, key: key)
            try expect(written.content == "<p>ab\u{304D}</p>", "\(reason) body: \(written.content)")
            done.append("\(reason)")
        }
        // Title composing, then Copy, then Retry after a failure.
        do {
            let store = CountingStore(userId: Self.user)
            store.failing = true
            let model = try screenModel("<p>ab</p>", title: "T", store: store, key: key)
            let hosting = await host(model)
            defer { hosting.view.removeFromSuperview() }
            guard let c = model.controller, let saver = model.autosaver else { throw Failure(description: "not editable") }
            c.textView.becomeFirstResponder()
            c.textView.selectedRange = NSRange(location: 2, length: 0)
            type("c", in: c)
            _ = model.flush(.background)
            try expect(saver.state == .failed(.writeFailed), "no failure")
            model.titleView.becomeFirstResponder()
            model.titleView.selectedRange = NSRange(location: 1, length: 0)
            model.titleView.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0))
            let board = UIPasteboard.withUniqueName()
            try expect(model.copy(to: board) && board.string == "T\u{304B}\n\nabc", "copy: \(board.string ?? "nil")")
            c.textView.becomeFirstResponder()
            c.textView.selectedRange = NSRange(location: 3, length: 0)
            c.textView.setMarkedText("\u{304D}", selectedRange: NSRange(location: 1, length: 0))
            store.failing = false
            model.retry()
            let written = try lastWrite(store, key: key)
            try expect(written.title == "T\u{304B}" && written.content == "<p>abc\u{304D}</p>", "retry: \(written)")
            done.append("copy, retry")
        }
        return done.joined(separator: ", ")
    }

    /// Second review (PR 346): Copy hides the banner, and the next failed save shows it
    /// again even when the failure is the same as before.
    fileprivate func bannerAfterCopy() async throws -> String? {
        let key = try await screenKeys()
        let store = CountingStore(userId: Self.user)
        store.failing = true
        let model = try screenModel("<p>ab</p>", title: "T", store: store, key: key)
        let hosting = await host(model)
        defer { hosting.view.removeFromSuperview() }
        guard let c = model.controller, let saver = model.autosaver else { throw Failure(description: "not editable") }
        c.textView.becomeFirstResponder()
        c.textView.selectedRange = NSRange(location: 2, length: 0)
        type("c", in: c)
        _ = model.flush(.background)
        try expect(model.showsFailedSaveBanner, "no banner after the first failure")
        try expect(model.copy(to: UIPasteboard.withUniqueName()) && !model.showsFailedSaveBanner, "Copy did not hide the banner")
        // The same failure again, with no edit: a lock flush.
        _ = model.flush(.lock)
        try expect(saver.state == .failed(.writeFailed) && model.showsFailedSaveBanner, "no banner after a second failure")
        // Copy, then an edit that the debounce or a flush fails to save.
        try expect(model.copy(to: UIPasteboard.withUniqueName()) && !model.showsFailedSaveBanner, "Copy did not hide the banner again")
        type("d", in: c)
        _ = saver.flush(.background)
        try expect(model.showsFailedSaveBanner, "no banner after an edit and a failure")
        // Copy, then a title change.
        _ = model.copy(to: UIPasteboard.withUniqueName())
        saver.title = "T2"
        try expect(model.showsFailedSaveBanner, "no banner after a title change")
        return nil
    }

    // MARK: Sharing

    fileprivate func nothingToShare() async throws -> String? {
        let key = try await screenKeys()
        let other = try await fakeKey("another fake self-check passphrase")
        let store = CountingStore(userId: Self.user)
        let board = UIPasteboard.withUniqueName()
        board.string = "before"
        func refuses(_ model: NoteScreenModel, _ what: String) throws {
            try expect(!model.offersCopies, "\(what) offers copies")
            try expect(model.pdfFile == nil, "\(what) makes a PDF")
            try expect(!model.copyForSharing(to: board) && board.string == "before", "\(what) reached the clipboard")
        }
        let locked = NoteScreenModel(opening: try opening("<p>a</p>", title: "Fake", sealedWith: other, openedWith: key)) { note, session in
            NoteAutosaver(note: note, session: session, store: store, keys: { nil })
        }
        guard case .locked = locked.content else { throw Failure(description: "not locked") }
        try refuses(locked, "a locked note")

        let editable = try screenModel("<p>a</p>", title: "T", store: store, key: key)
        try expect(editable.offersCopies, "an open note offers no copies")
        editable.leaveWithoutSaving()
        try refuses(editable, "a closed note")

        let readOnly = try screenModel("<p><a href=\"https://example.com/\">link</a></p>", title: "T", store: store, key: key)
        try expect(readOnly.autosaver == nil && readOnly.offersCopies && readOnly.pdfFile != nil, "a read-only note cannot be shared")
        try expect(readOnly.copyForSharing(to: board) && board.string == "T\n\nlink", "read-only copy: \(board.string ?? "nil")")
        try expect(store.attempts == 0, "sharing wrote the note")
        return nil
    }

    fileprivate func sharingAfterAFailedSave() async throws -> String? {
        let key = try await screenKeys()
        let store = CountingStore(userId: Self.user)
        store.failing = true
        let model = try screenModel("<p>ab</p>", title: "T", store: store, key: key)
        let hosting = await host(model)
        defer { hosting.view.removeFromSuperview() }
        guard let c = model.controller else { throw Failure(description: "not editable") }
        c.textView.becomeFirstResponder()
        c.textView.selectedRange = NSRange(location: 2, length: 0)
        type("c", in: c)
        _ = model.flush(.background)
        let board = UIPasteboard.withUniqueName()
        try expect(model.copyForSharing(to: board) && board.string == "T\n\nabc", "copied \(board.string ?? "nil")")
        try expect(model.showsFailedSaveBanner, "the share menu's copy hid the banner")
        // A word still composing is on screen, so it is in the copy and in the PDF.
        c.textView.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0))
        try expect(try pdfText(model.pdfFile).contains("abc\u{304B}"), "the PDF left out composing text")
        return nil
    }

    fileprivate func pdfContent() async throws -> String? {
        let key = try await screenKeys()
        let html = """
        <h1>Big heading</h1><p>Plain <strong>bold</strong> <em>slanted</em> <code>inline</code> <mark>marked</mark> \
        <a href="https://example.com/safe">safe link</a> <a href="javascript:alert(1)">unsafe link</a></p>\
        <blockquote><p>Quoted words</p></blockquote><ul><li><p>Bullet words</p><ul><li><p>Nested words</p></li></ul></li></ul>\
        <ol><li><p>First</p></li><li><p>Second</p></li></ol>\
        <ul data-type="taskList"><li data-type="taskItem" data-checked="true"><label><input type="checkbox" checked="checked"><span></span></label><div><p>Done task</p></div></li></ul>\
        <pre><code>let code = 1\nsecond line</code></pre><hr><p>\u{BA4}\u{BAE}\u{BBF}\u{BB4}\u{BCD} last words</p>
        """
        let model = try screenModel(html, title: "A <b>title</b>", store: CountingStore(userId: Self.user), key: key)
        guard let file = model.pdfFile, let pdf = PDFDocument(data: file.data) else { throw Failure(description: "no PDF") }
        let text = try pdfText(file)
        for words in ["A <b>title</b>", "Big heading", "bold", "slanted", "inline", "marked", "safe link", "unsafe link", "Quoted words", "Bullet words", "Nested words", "1.", "2.", "Second", "Done task", "let code = 1", "second line", "last words"] {
            // Spaces aside: iOS 17's PDF reader drops some when it reads the text back.
            let squeezed = text.filter { !$0.isWhitespace }
            try expect(squeezed.contains(words.filter { !$0.isWhitespace }), "the PDF has no \"\(words)\": \(text)")
        }
        let links = (0..<pdf.pageCount).flatMap { pdf.page(at: $0)?.annotations ?? [] }.compactMap { ($0.action as? PDFActionURL)?.url?.absoluteString ?? $0.url?.absoluteString }
        try expect(!links.isEmpty && Set(links) == ["https://example.com/safe"], "links: \(links)")
        try expect(file.name == "A b title b.pdf", "name \(file.name)")
        try expect(pdf.documentAttributes?[PDFDocumentAttribute.authorAttribute] == nil, "the PDF names an author")
        try expect(pdf.pageCount == 1, "\(pdf.pageCount) pages")
        // An empty note still makes one page.
        let empty = try screenModel("<p></p>", title: "", store: CountingStore(userId: Self.user), key: key)
        try expect(empty.pdfFile.flatMap { PDFDocument(data: $0.data) }?.pageCount == 1 && empty.pdfFile?.name == "Untitled.pdf", "the empty note")
        return nil
    }

    fileprivate func pdfPages() async throws -> String? {
        // A heading every third block, so some would fall at the foot of a page.
        let blocks = (0..<1500).map { $0 % 3 == 0 ? "<h2>Head\($0)x</h2>" : "<p>Words\($0)x go on for long enough that a line wraps at least one time on a sheet of paper this wide, or nearly so.</p>" }
        let document = try NoteHTMLParser.parse(blocks.joined())
        let clock = ContinuousClock()
        var data = Data()
        let took = clock.measure { data = NotePDF.data(title: "Long", document: document, paper: NotePDF.a4) }
        guard let pdf = PDFDocument(data: data) else { throw Failure(description: "no PDF") }
        let pages = (0..<pdf.pageCount).map { pdf.page(at: $0)?.string ?? "" }
        let all = pages.joined(separator: "\n")
        for index in 0..<1500 {
            let word = index % 3 == 0 ? "Head\(index)x" : "Words\(index)x"
            try expect(all.components(separatedBy: word).count == 2, "\(word) is missing or printed twice")
        }
        for (number, page) in pages.enumerated() {
            let lines = page.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != "\(number + 1)" }
            try expect(!(lines.last?.hasPrefix("Head") ?? true), "page \(number + 1) ends with a heading")
        }
        // One paragraph longer than a page, and code with a very long line.
        let tall = try NoteHTMLParser.parse("<p>" + (0..<3000).map { "w\($0)x" }.joined(separator: " ") + "</p><pre><code>" + String(repeating: "c", count: 4000) + "END</code></pre>")
        let tallText = try pdfText(SharedFile(name: "", data: NotePDF.data(title: "", document: tall, paper: NotePDF.letter), type: .pdf))
        try expect(tallText.contains("w0x") && tallText.contains("w2999x") && tallText.replacingOccurrences(of: "\n", with: "").contains("cEND"), "a tall block lost words")
        return "\(pages.count) pages in \(took)"
    }

    fileprivate func sharingWritesNoFile() async throws -> String? {
        let key = try await screenKeys()
        func files() -> Set<String> {
            let home = URL(fileURLWithPath: NSHomeDirectory())
            let all = FileManager.default.enumerator(at: home, includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.path } ?? []
            return Set(all.filter { $0.lowercased().hasSuffix(".pdf") || $0.contains("Fake file name") })
        }
        let before = files()
        let model = try screenModel("<p>a</p>", title: "Fake file name", store: CountingStore(userId: Self.user), key: key)
        guard let file = model.pdfFile, let provider = ShareSheet.providers(for: [file]).first else { throw Failure(description: "no provider") }
        try expect(provider.suggestedName == "Fake file name.pdf" && provider.registeredTypeIdentifiers == [UTType.pdf.identifier], "\(provider)")
        let handed = try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, Error>) in
            _ = provider.loadDataRepresentation(forTypeIdentifier: UTType.pdf.identifier) { data, error in
                if let data { done.resume(returning: data) } else { done.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
        try expect(handed == file.data, "other bytes were handed out")
        try expect(files() == before, "a file was written: \(files().subtracting(before))")
        return nil
    }

    /// A lock either clears the request or removes the screen. Both must take the sheet.
    fileprivate func shareSheetGoesWithItsScreen() async throws -> String? {
        let file = SharedFile(name: "Fake.pdf", data: Data("fake".utf8), type: .pdf)
        func presented(_ hosting: UIViewController) -> UIViewController? { hosting.view.window?.rootViewController?.presentedViewController }
        func wait(_ done: () -> Bool) async {
            for _ in 0..<60 where !done() { try? await Task.sleep(for: .milliseconds(100)) }
        }
        var closes = 0
        for byRequest in [true, false] {
            let hosting = UIHostingController(rootView: AnyView(ShareSheet(request: .share([file])) { closes += 1 }))
            hosting.view.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
            guard let root = host.window?.rootViewController else { throw Failure(description: "no window") }
            root.addChild(hosting)
            host.addSubview(hosting.view)
            hosting.didMove(toParent: root)
            await wait { presented(hosting) is UIActivityViewController }
            try expect(presented(hosting) is UIActivityViewController, "no share sheet")
            // Something opened over the sheet, as Save to Files is, goes with it.
            let over = UIViewController()
            presented(hosting)?.present(over, animated: false)
            await wait { over.presentingViewController != nil }
            try expect(over.presentingViewController != nil, "nothing opened over the sheet")
            hosting.rootView = byRequest ? AnyView(ShareSheet(request: nil) { closes += 1 }) : AnyView(EmptyView())
            await wait { root.presentedViewController == nil }
            try expect(root.presentedViewController == nil, "the sheet stayed up after \(byRequest ? "the request cleared" : "the screen went")")
            hosting.willMove(toParent: nil)
            hosting.view.removeFromSuperview()
            hosting.removeFromParent()
        }
        try expect(closes == 0, "a sheet closed from here reported \(closes) closes")
        return nil
    }

    private func pdfText(_ file: SharedFile?) throws -> String {
        guard let file, let text = PDFDocument(data: file.data)?.string else { throw Failure(description: "no PDF") }
        return text
    }

    /// Second review (PR 346): no rule while composing; Backspace after an Undo of a
    /// rule deletes; a line break arrives as the note's break before any rule.
    fileprivate func smartTypographyEdges() async throws -> String? {
        var c = try await editor("<p></p>")
        type("a-", in: c)
        c.textView.setMarkedText("-", selectedRange: NSRange(location: 1, length: 0))
        _ = c.textView(c.textView, shouldChangeTextIn: c.textView.selectedRange, replacementText: "-")
        c.textView.unmarkText()
        await settle()
        try expect(c.textView.text == "a--", "a rule ran on composing text: \(c.textView.text ?? "")")
        c.textView.removeFromSuperview()

        c = try await editor("<p></p>")
        let undo = try requireUndo(c.textView)
        type("a-", in: c)
        await settle()
        type("-", in: c)
        await settle()
        try expect(c.textView.text == "a—", "dash: \(c.textView.text ?? "")")
        undo.undo()
        await settle()
        try expect(c.textView.text == "a-", "undo: \(c.textView.text ?? "")")
        backspace(in: c)
        try expect(c.textView.text == "a", "backspace after undo: \(c.textView.text ?? "")")
        c.textView.removeFromSuperview()

        for raw in ["x\r\"", "x\u{2029}\"", "x\r\n'"] {
            c = try await editor("<p></p>")
            if c.textView(c.textView, shouldChangeTextIn: c.textView.selectedRange, replacementText: raw) {
                c.textView.insertText(raw)
            }
            let expected = raw.hasSuffix("'") ? "<p>x</p><p>'</p>" : "<p>x</p><p>\"</p>"
            try expect(saved(c) == expected && !c.textView.text.contains("\r") && !c.textView.text.contains("\u{2029}"), "\(raw.debugDescription): \(saved(c))")
            c.textView.removeFromSuperview()
        }
        return nil
    }

    /// Second review (PR 346): blank `public.html` does not block the text.
    fileprivate func blankHTMLPaste() async throws -> String? {
        // An empty `public.html` cannot be put on a UIPasteboard (the item is refused),
        // so only blank ones are checked here; `PasteSlice.isBlankHTML("")` is a unit test.
        for blank in ["  \n\t ", "\u{A0}\u{FEFF}"] {
            let c = try await editor("<p>ab</p>")
            c.textView.selectedRange = NSRange(location: 1, length: 0)
            let board = try pasteboard(html: blank, text: "plain")
            c.paste(from: board, plainTextOnly: false)
            try expect(saved(c) == "<p>aplainb</p>", "html \(blank.debugDescription): \(saved(c)), types \(board.types)")
            c.textView.removeFromSuperview()
        }
        // HTML nested past what the reader can open pastes the text.
        let c = try await editor("<p>ab</p>")
        c.textView.selectedRange = NSRange(location: 1, length: 0)
        c.paste(from: try pasteboard(html: String(repeating: "<b>", count: 2_000) + "x", text: "plain"), plainTextOnly: false)
        try expect(saved(c) == "<p>aplainb</p>", "unreadable html: \(saved(c))")
        return nil
    }

    /// Review finding (PR 346): Close while the title is composing saves the composed title.
    fileprivate func titleComposingOnClose() async throws -> String? {
        let key = try await screenKeys()
        let store = CountingStore(userId: Self.user)
        let model = NoteScreenModel(opening: try opening("<p>body</p>", title: "Old", sealedWith: key, openedWith: key)) { note, session in
            NoteAutosaver(note: note, session: session, store: store, keys: { HeldKeys(keys: key, userId: Self.user) })
        }
        let hosting = await host(model)
        defer { hosting.view.removeFromSuperview() }
        let title = model.titleView
        title.becomeFirstResponder()
        title.selectedRange = NSRange(location: 3, length: 0)
        title.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0))
        await settle()
        try expect(title.markedTextRange != nil, "no marked text")
        model.requestClose()
        guard let write = store.writes.last else { throw Failure(description: "close wrote nothing") }
        let opened = try NoteCipher.read(Self.fields(write.encrypted), noteId: Self.noteId, userId: Self.user, keys: key)
        try expect(opened.title == "Old\u{304B}", "stored title: \(opened.title.debugDescription)")
        return nil
    }

    /// #492: "Synced" must not stay over a word that is still being composed.
    fileprivate func composingIsKnown() async throws -> String? {
        let key = try await screenKeys()
        let model = try screenModel("<p>ab</p>", title: "T", store: CountingStore(userId: Self.user), key: key)
        let hosting = await host(model)
        defer { hosting.view.removeFromSuperview() }
        guard let body = model.controller?.textView else { throw Failure(description: "not editable") }
        for (name, view) in [("title", model.titleView as UITextView), ("body", body as UITextView)] {
            view.becomeFirstResponder()
            await settle()
            try expect(!model.isComposing, "\(name): composing before any word")
            view.setMarkedText("\u{304B}", selectedRange: NSRange(location: 1, length: 0))
            await settle()
            try expect(model.isComposing, "\(name): a word being composed is not known")
            view.unmarkText()
            await settle()
            try expect(!model.isComposing, "\(name): still composing after the word ended")
            // A word the reader takes back leaves nothing composing either.
            view.setMarkedText("\u{304D}", selectedRange: NSRange(location: 1, length: 0))
            view.setMarkedText("", selectedRange: NSRange(location: 0, length: 0))
            await settle()
            try expect(!model.isComposing, "\(name): still composing after the word was deleted")
        }
        return nil
    }

    fileprivate func failedSaveScreen() async throws -> String? {
        let key = try await screenKeys()
        let store = CountingStore(userId: Self.user)
        store.failing = true
        var closed = 0
        let model = NoteScreenModel(opening: try opening("<p>a</p>", title: "T", sealedWith: key, openedWith: key)) { note, session in
            NoteAutosaver(note: note, session: session, store: store, keys: { HeldKeys(keys: key, userId: Self.user) })
        }
        model.onClose = { closed += 1 }
        let hosting = await host(model)
        defer { hosting.view.removeFromSuperview() }
        guard let controller = model.controller, let saver = model.autosaver else { throw Failure(description: "not editable") }
        controller.textView.becomeFirstResponder()
        controller.textView.selectedRange = NSRange(location: 1, length: 0)
        type("b", in: controller)
        _ = saver.flush(.background)
        try expect(saver.state == .failed(.writeFailed) && saved(controller) == "<p>ab</p>", "after failure: \(saver.state), \(saved(controller))")
        try expect(NoteSaveCopy.status(saver.state, holdsUnsavedWords: saver.holdsUnsavedWords) == "Not saved", "status line")
        // Close asks and keeps the words.
        model.requestClose()
        try expect(model.askingToLeave && closed == 0 && !model.isClosed, "close did not ask")
        model.askingToLeave = false
        // Copy puts the title and body on a pasteboard.
        let board = UIPasteboard.withUniqueName()
        try expect(model.copy(to: board) && board.string == "T\n\nab", "copy: \(board.string ?? "nil")")
        // More typing, Retry while still failing, then Retry once the store works:
        // the newest text is written.
        type("c", in: controller)
        model.retry()
        try expect(saver.state == .failed(.writeFailed) && store.writes.isEmpty, "second failure: \(saver.state)")
        type("d", in: controller)
        store.failing = false
        model.retry()
        guard let write = store.writes.last else { throw Failure(description: "retry wrote nothing") }
        let opened = try NoteCipher.read(Self.fields(write.encrypted), noteId: Self.noteId, userId: Self.user, keys: key)
        try expect(opened.content == "<p>abcd</p>" && opened.title == "T", "retry wrote \(opened.content)")
        try expect(NoteSaveCopy.status(saver.state, holdsUnsavedWords: saver.holdsUnsavedWords) == "Saved here", "status after retry")
        model.requestClose()
        try expect(closed == 1 && !model.askingToLeave, "close after a good save asked")
        return nil
    }
}

// MARK: - Select all, then edit (iOS 17.5 run, 2026-12-14)

/// The 167-1 spike threw `NSRangeException` on iOS 17.5 for "select all, then type":
/// it set the selection while the storage was still being edited, and the keyboard's
/// tokenizer read stale ranges. These run the same edits through the shipped editor,
/// then read the document the way the keyboard does.
extension EditorSelfCheck {
    fileprivate static let mixedNote = "<h1>Title</h1><p>one<br>two</p><ul><li><p>dot</p></li><li><p>dash</p></li></ul><ol><li><p>first</p></li><li><p>second</p></li><li><p>third</p></li></ol><p>end</p>"
    fileprivate static let mixedMarkers = ["\u{2022}", "\u{2022}", "1.", "2.", "3."]

    fileprivate func selectAllThenType() async throws -> String? {
        try await selectAllEdit(Self.mixedNote, expected: "<h1>z</h1><p></p>", caret: 1, markers: []) { c in
            c.textView.selectAll(nil)
            try selectsEverything(c)
            type("z", in: c)
        }
    }

    fileprivate func selectAllThenDelete() async throws -> String? {
        try await selectAllEdit(Self.mixedNote, expected: "<p></p>", caret: 0, markers: []) { c in
            c.textView.selectAll(nil)
            try selectsEverything(c)
            backspace(in: c)
        }
    }

    fileprivate func selectAllThenPaste() async throws -> String? {
        let text = "pasted\nwords"
        return try await selectAllEdit(Self.mixedNote, expected: "<h1>pasted</h1><p>words</p>", caret: (text as NSString).length, markers: []) { c in
            c.textView.selectAll(nil)
            try selectsEverything(c)
            c.paste(from: try pasteboard(text: text), plainTextOnly: false)
        }
    }

    fileprivate func selectionAcrossNumberedItemsTyped() async throws -> String? {
        var caret = 0
        let expected = "<h1>Title</h1><p>one<br>two</p><ul><li><p>dot</p></li><li><p>dash</p></li></ul><ol><li><p>fiXond</p></li><li><p>third</p></li></ol><p>end</p>"
        return try await selectAllEdit(Self.mixedNote, expected: expected, caret: { caret }, markers: ["\u{2022}", "\u{2022}", "1.", "2."]) { c in
            let start = try location(of: "first", in: c) + 2
            let end = try location(of: "second", in: c) + 3
            caret = start + 1
            c.textView.selectedRange = NSRange(location: start, length: end - start)
            type("X", in: c)
        }
    }

    fileprivate func selectAllInEmptyNoteThenType() async throws -> String? {
        try await selectAllEdit("<p></p>", expected: "<p>z</p>", caret: 1, markers: []) { c in
            c.textView.selectAll(nil)
            try expect(c.textView.selectedRange == NSRange(location: 0, length: 0), "selection in an empty note: \(c.textView.selectedRange)")
            type("z", in: c)
        }
    }

    private func selectsEverything(_ c: NoteEditorController) throws {
        let all = NSRange(location: 0, length: c.textView.textStorage.length)
        try expect(c.textView.selectedRange == all, "select all chose \(c.textView.selectedRange), not \(all)")
    }

    private func selectAllEdit(_ stored: String, expected: String, caret: Int, markers expectedMarkers: [String], _ edit: (NoteEditorController) throws -> Void) async throws -> String? {
        try await selectAllEdit(stored, expected: expected, caret: { caret }, markers: expectedMarkers, edit)
    }

    /// One edit, then one Undo and one Redo. After each: no exception, the text view
    /// holds what the model converts to, the caret is placed, and the keyboard can read
    /// the document around it.
    private func selectAllEdit(_ stored: String, expected: String, caret: () -> Int, markers expectedMarkers: [String], _ edit: (NoteEditorController) throws -> Void) async throws -> String? {
        let c = try await editor(stored)
        let undo = try requireUndo(c.textView)
        let openedMarkers = markers(c)
        var edits = 0
        c.onEdit = { edits += 1 }
        try edit(c)
        await settle()
        try expect(saved(c) == expected, "after the edit: \(saved(c))")
        try expect(c.textView.selectedRange == NSRange(location: caret(), length: 0), "caret \(c.textView.selectedRange), expected \(caret())")
        try expect(edits >= 1, "onEdit did not fire")
        try storageMatchesModel(c, "after the edit")
        try keyboardReads(c)
        try expect(markers(c) == expectedMarkers, "markers after the edit: \(markers(c))")
        var steps = 0
        while undo.canUndo, steps < 5 { undo.undo(); steps += 1; await settle() }
        try expect(steps == 1, "\(steps) undo steps")
        try expect(Array(html(c).utf8) == Array(stored.utf8), "undo left \(html(c))")
        try expect(!c.session.isChanged, "reads changed after undo")
        try storageMatchesModel(c, "after undo")
        try keyboardReads(c)
        try expect(markers(c) == openedMarkers, "markers after undo: \(markers(c))")
        undo.redo()
        await settle()
        try expect(saved(c) == expected, "redo gave \(saved(c))")
        try storageMatchesModel(c, "after redo")
        try keyboardReads(c)
        try expect(c.usesTextKit2, "fell back to TextKit 1")
        return nil
    }

    private func storageMatchesModel(_ c: NoteEditorController, _ when: String) throws {
        let model = EditorText.content(for: c.session.document).text.string
        try expect(Array(c.textView.textStorage.string.utf16) == Array(model.utf16), "\(when): storage \(c.textView.textStorage.string.debugDescription), model \(model.debugDescription)")
        try expect(Array(c.textView.text.utf16) == Array(model.utf16), "\(when): the text view's text differs from the model")
    }

    /// What the keyboard asks after a change: the caret rect, and the word, sentence,
    /// paragraph and line around the caret, both ways. The spike threw here on 17.5.
    private func keyboardReads(_ c: NoteEditorController) throws {
        let view = c.textView
        guard let selected = view.selectedTextRange else { throw Failure(description: "no selected text range") }
        let rect = view.caretRect(for: selected.end)
        try expect(rect.origin.x.isFinite && rect.origin.y.isFinite, "caret rect \(rect)")
        let granularities: [UITextGranularity] = [.character, .word, .sentence, .paragraph, .line, .document]
        for granularity in granularities {
            for direction in [UITextStorageDirection.forward, .backward] {
                let way = UITextDirection(rawValue: direction.rawValue)
                _ = view.tokenizer.rangeEnclosingPosition(selected.end, with: granularity, inDirection: way)
                _ = view.tokenizer.isPosition(selected.end, atBoundary: granularity, inDirection: way)
                _ = view.tokenizer.position(from: selected.end, toBoundary: granularity, inDirection: way)
            }
        }
        if let before = view.textRange(from: view.beginningOfDocument, to: selected.end) {
            try expect(view.text(in: before) != nil, "no text before the caret")
        }
    }
}
#endif
