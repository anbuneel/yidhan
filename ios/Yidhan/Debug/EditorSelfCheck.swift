#if DEBUG
import SwiftUI
import UIKit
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
        await check("a heading command changes only the caret's block", headingOnlyCaretBlock)
        await check("unicode keeps its bytes and carets snap", unicode)
        await check("lists edited only in a paragraph come back byte for byte", listsUntouched)
        await check("a 5,000-paragraph note keeps the caret visible while typing", longNote)
        await check("list keys through the keyboard's paths", listKeys)
        await check("Tab does nothing and Shift-Tab lifts, from the hardware keys", tabKeys)
        await check("list commands from the toolbar", listCommands)
        await check("every list key and command undoes in one step, byte for byte", listUndo)
        await check("markers renumber after insert, delete, split and join", listMarkers)
        await check("list text inset and marker colour match the reader", listInsetAndColour)
        await check("marked text in a list item is not split until committed", listMarkedText)
        await check("an empty last list item shows its marker", trailingMarker)
        await check("Return in the middle of a 2,000-item list", longList)
        log("EDITOR-SELF-CHECK DONE passed=\(tally.passed) failed=\(tally.failed)")
        return tally.failed
    }

    private struct Failure: Error, CustomStringConvertible { let description: String }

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

    private func editor(_ html: String, focus: Bool = true) async throws -> NoteEditorController {
        guard case .editable(let note) = FidelityGate.open(html) else { throw Failure(description: "not editable: \(html)") }
        let controller = NoteEditorController(note: note)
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
            .appendingPathComponent("Fixtures/web-note-html.json")
        let file = try JSONDecoder().decode(File.self, from: Data(contentsOf: url))
        return file.cases.map { ($0.name, $0.stored) }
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
        for location in 0...view.textStorage.length {
            view.selectedRange = NSRange(location: location, length: 0)
            view.pressTab()
            try expect(!c.textView(view, shouldChangeTextIn: view.selectedRange, replacementText: "\t"), "a tab was typed at \(location)")
        }
        try expect(html(c) == stored && edits == 0, "Tab changed the note: \(html(c))")
        try expect(view.keyCommands?.contains { $0.input == "\t" && $0.modifierFlags.isEmpty } == true, "no Tab key command")
        view.selectedRange = NSRange(location: 2, length: 0)
        view.pressShiftTab()
        try expect(html(c) == "<ul><li><p>a</p></li></ul><p>b</p><ul><li><p>c</p></li></ul><p>d</p>", "Shift-Tab: \(html(c))")
        view.selectedRange = NSRange(location: view.textStorage.length, length: 0)
        view.pressShiftTab()
        try expect(html(c) == "<ul><li><p>a</p></li></ul><p>b</p><ul><li><p>c</p></li></ul><p>d</p>", "Shift-Tab in a paragraph: \(html(c))")
        return nil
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
#endif
