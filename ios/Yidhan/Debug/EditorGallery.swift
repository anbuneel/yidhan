#if DEBUG
import SwiftUI
import YidhanCore

/// A debug-only screen that opens the editor on the renderer's fixtures, so the editor
/// can be judged before sign-in and the store exist. Compiled out of release builds.
///
///     xcrun simctl launch booted com.yidhan.app -EditorGallery
///     xcrun simctl launch booted com.yidhan.app -EditorGallery -EditorFixture mixed
///
/// Add `-EditorCaretAtEnd` to focus the editor with the caret at the end of the note,
/// and `-EditorHideReadout` to hide the debug readout for screenshots.
///
/// The readout under the editor shows whether the note has changed and what
/// `serializeForSave` would write now. Nothing is saved anywhere.
///
/// `-EditorSelfCheck` runs `EditorSelfCheck` on a real text view instead, prints the
/// result and exits.
///
/// `-EditorGallery -EditorBesideReader lists` (or `hundred`, `emptyLast`, `checklist`,
/// `marks`, `links`, `blocks`, `blocksQuoteLast`, `blocksCodeLast`, `blocksRuleLast`,
/// `align`, `longItems`, `longItemsParagraphLast`, `longItemsQuoteLast`,
/// `longItemsCodeLast` or `longItemsRuleLast`) shows one note in the editor above and
/// the reader below, to compare list drawing (167-4), task boxes (178), the marks
/// (171-1), links (171-2), quotes, code blocks and rules (171-3), and alignment and
/// long list items (171-4).
/// Without `-EditorGallery` the app opens as usual.
struct EditorGallery: View {
    static var isRequested: Bool {
        let arguments = ProcessInfo.processInfo.arguments
        return arguments.contains("-EditorGallery") || arguments.contains("-EditorSelfCheck")
    }

    @State private var path: [String] = EditorGallery.argument(after: "-EditorFixture").map { [$0] } ?? []

    var body: some View {
        if ProcessInfo.processInfo.arguments.contains("-EditorSelfCheck") {
            EditorSelfCheckScreen()
        } else if let variant = EditorGallery.argument(after: "-EditorBesideReader") {
            EditorBesideReaderScreen(variant: variant)
        } else {
            NavigationStack(path: $path) {
                List(RendererFixtures.names, id: \.self) { name in
                    NavigationLink(name, value: name)
                }
                .navigationTitle("Editor fixtures")
                .navigationDestination(for: String.self) { name in
                    EditorFixtureScreen(name: name)
                }
            }
        }
    }

    static func argument(after flag: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
        return arguments[index + 1]
    }
}

struct EditorFixtureScreen: View {
    let name: String
    @State private var opening: Result<NoteOpening, Error>?

    var body: some View {
        Group {
            switch opening {
            case .success(.editable(let note))?:
                EditorWithReadout(note: note)
            case .success(.readOnly(let reason))?:
                // A read-only note has no `EditableNote`, so it cannot reach the editor.
                Text(verbatim: "Read-only: \(reason.rawValue). Edit this note on the web.")
                    .foregroundStyle(Theme.textSecondary)
                    .padding()
            case .failure(let error)?:
                Text(verbatim: "Could not load \(name): \(error)")
                    .foregroundStyle(Theme.error)
                    .padding()
            case nil:
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.cardBg)
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            opening = Result { FidelityGate.open(try RendererFixtures.html(named: name)) }
        }
    }
}

private struct EditorWithReadout: View {
    @State private var controller: NoteEditorController
    @State private var readout = Readout(changed: false, html: "")
    private let showsReadout = !ProcessInfo.processInfo.arguments.contains("-EditorHideReadout")

    struct Readout: Equatable {
        var changed: Bool
        var html: String
    }

    init(note: EditableNote) {
        _controller = State(initialValue: NoteEditorController(note: note))
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsReadout {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: readout.changed ? "Changed" : "Unchanged")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(readout.changed ? Theme.statusComing : Theme.success)
                        .accessibilityIdentifier("editor-changed")
                    ScrollView {
                        Text(verbatim: readout.html)
                            .font(.caption2.monospaced())
                            .foregroundStyle(Theme.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("editor-save-output")
                    }
                    .frame(maxHeight: 72)
                }
                .padding(8)
                .background(Theme.bgTertiary)
            }
            NoteEditorView(controller: controller)
        }
        .task(id: controller.revision) {
            // Worked out a moment after the last change, so a long note stays quick to type in.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let html = NoteHTMLSerializer.serializeForSave(controller.session.document)
            readout = Readout(changed: controller.session.isChanged, html: html.count > 4000 ? String(html.prefix(4000)) + "…" : html)
        }
        .task {
            if ProcessInfo.processInfo.arguments.contains("-EditorCaretAtEnd") {
                try? await Task.sleep(for: .milliseconds(300))
                controller.placeCaretAtEnd()
            }
        }
    }
}

/// The same note in the editor (top) and the reader (bottom). `lists` has a bullet
/// list and a twelve-item numbered list; `hundred` is a 101-item numbered list shown
/// at its end, for three-digit numbers; `emptyLast` ends in an empty numbered item.
/// `checklist` has unticked and ticked task items, one that wraps, a ticked item with a
/// nested task list, a task list in a bullet item and a bullet list in a task item, and
/// ends in an empty task item inside a ticked one, whose box is drawn faded. `marks` has
/// underline, strike, inline code and highlight alone, nested in each other and in bold
/// and italic, across a line break, in a heading, a list item and a ticked task item.
/// `links` has links alone, with other marks, in a heading, in a list item and in a
/// ticked task item.
struct EditorBesideReaderScreen: View {
    let variant: String
    @State private var controller: NoteEditorController?

    private var html: String {
        if variant == "emptyLast" {
            return "<p>The last item is empty.</p><ol>" + (1...9).map { "<li><p>Item \($0)</p></li>" }.joined() + "<li><p></p></li></ol>"
        }
        if variant == "checklist" {
            return Self.checklistHTML
        }
        if variant == "marks" {
            return Self.marksHTML
        }
        if variant == "links" {
            return Self.linksHTML
        }
        if variant == "blocks" {
            return Self.blocksHTML
        }
        if let last = Self.blocksLastHTML[variant] ?? Self.longItemsLastHTML[variant] {
            return last
        }
        if variant == "align" {
            return Self.alignHTML
        }
        if variant == "longItems" {
            return Self.longItemsHTML
        }
        if variant == "hundred" {
            return "<p>Numbers past 99.</p><ol>" + (1...101).map { "<li><p>Step \($0)</p></li>" }.joined() + "</ol><p></p>"
        }
        let bullets = ["Bread and butter", "A long item that wraps onto a second line, so the indent of both lines shows", "Tea"]
        return "<p>Lists in the editor and the reader.</p><ul>" + bullets.map { "<li><p>\($0)</p></li>" }.joined()
            + "</ul><ol>" + (1...12).map { "<li><p>Item \($0)</p></li>" }.joined() + "</ol><p></p>"
    }

    /// The `marks` note, in the stored form (ProseMirror's mark order), so the editor
    /// opens it editable.
    static let marksHTML = "<p>Each mark alone: <u>underline</u>, <s>strikethrough</s>, <code>inline code</code> and <mark>highlight</mark>.</p>"
        + "<p>Nested: <strong><u>bold underline</u></strong>, <em><s>italic strike</s></em>, <s><u><mark>strike, underline and highlight</mark></u></s>, "
        + "<strong><em><s><u><mark>all but code</mark></u></s></em></strong>.</p>"
        + "<p><mark>A highlight across<br>a line break</mark> and <code>x &lt; y &amp;&amp; \"quotes\"</code>.</p>"
        + "<h2>A heading with <code>code</code> and <mark>a highlight</mark></h2>"
        + "<ul><li><p>An item with <u>underline</u> and <code>code</code></p></li></ul>"
        + "<ul data-type=\"taskList\"><li data-checked=\"true\" data-type=\"taskItem\"><label><input type=\"checkbox\" checked=\"\" disabled=\"\"><span></span></label>"
        + "<div><p>A ticked item with <mark>highlight</mark> and <s>strike</s></p></div></li></ul><p></p>"

    /// The `links` note, in the stored form (`<a target="_blank" rel="noopener noreferrer">`
    /// outermost), so the editor opens it editable.
    static var linksHTML: String {
        func a(_ href: String, _ text: String) -> String {
            "<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"\(href)\">\(text)</a>"
        }
        return "<p>Alone: \(a("https://example.com/", "a web link")), \(a("mailto:someone@example.com", "an email link")) and \(a("tel:+15551234", "a phone link")).</p>"
            + "<p>With marks: \(a("https://example.com/", "<strong>bold</strong>")), \(a("https://example.com/", "<em>italic</em>")), "
            + "\(a("https://example.com/", "<u>underlined</u>")), \(a("https://example.com/", "<s>struck</s>")) and \(a("https://example.com/", "<mark>highlighted</mark>")).</p>"
            + "<p>A link that wraps: \(a("https://example.com/a/long/path", "a long link that runs on past the end of the first line"))</p>"
            + "<h2>A heading with \(a("https://example.com/", "a link"))</h2>"
            + "<ul><li><p>An item with \(a("https://example.com/", "a link"))</p></li></ul>"
            + "<ul data-type=\"taskList\"><li data-checked=\"true\" data-type=\"taskItem\"><label><input type=\"checkbox\" checked=\"\" disabled=\"\"><span></span></label>"
            + "<div><p>A ticked item with \(a("https://example.com/", "a link"))</p></div></li></ul><p></p>"
    }

    /// The `blocks` note (171-3), in the stored form, so the editor opens it editable: each
    /// block alone, a quote with marks and a link, a quote holding a list, a nested quote,
    /// a long code line, a code block with blank lines and tabs, a rule between
    /// paragraphs, and a quote as the last block. The reader scrolls a long code line
    /// sideways; the editor wraps it.
    static let blocksHTML = "<p>A quote alone.</p>"
        + "<blockquote><p>Plant when the soil is warm to the hand.</p></blockquote>"
        + "<p>A code block alone.</p>"
        + "<pre><code>let a = 1</code></pre>"
        + "<p>A rule alone, between two paragraphs.</p>"
        + "<hr>"
        + "<p>After the rule.</p>"
        + "<blockquote><p>A quote with <strong>bold</strong>, <em>italic</em>, <code>code</code> and "
        + "<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"https://example.com/\">a link</a>.</p>"
        + "<p>Its second paragraph.</p></blockquote>"
        + "<blockquote><p>A quote holding a list:</p><ul><li><p>First</p></li><li><p>Second</p></li></ul></blockquote>"
        + "<blockquote><p>Outer quote.</p><blockquote><p>Inner quote.</p></blockquote></blockquote>"
        + "<pre><code>let aLongLine = \"this line of code runs on well past the edge of a phone screen\"</code></pre>"
        + "<pre><code>func f() {\n\tlet x = 1\n\n\treturn x\n}</code></pre>"
        + "<p>A quote holding a code block.</p>"
        + "<blockquote><pre><code>quoted code</code></pre></blockquote>"
        + "<blockquote><p>A quote as the last block.</p></blockquote><p></p>"

    /// A note ending in each block, then the empty paragraph the web saves after it: the
    /// quote bar, code box and rule must stop at their own text (PR #389).
    static let blocksLastHTML = [
        "blocksQuoteLast": "<p>A quote as the last block.</p><blockquote><p>Quoted, and last.</p></blockquote><p></p>",
        "blocksCodeLast": "<p>A code block as the last block.</p><pre><code>let last = 1\n\treturn last</code></pre><p></p>",
        "blocksRuleLast": "<p>A rule as the last block.</p><hr><p></p>",
    ]

    /// The `align` note (171-4), in the stored form: each alignment on a paragraph, a
    /// centred heading, a centred paragraph that wraps, and a centred paragraph as the last
    /// block. The reader cannot justify, and shows that paragraph left aligned.
    static let alignHTML = "<p>Left is the default; this one says so.</p>"
        + "<p style=\"text-align: left;\">Aligned left.</p>"
        + "<p style=\"text-align: center;\">Centred.</p>"
        + "<p style=\"text-align: right;\">Aligned right.</p>"
        + "<p style=\"text-align: justify;\">Justified, and long enough to wrap onto a second line, so the spacing between its words shows.</p>"
        + "<h2 style=\"text-align: center;\">A centred heading</h2>"
        + "<p style=\"text-align: center;\">A centred paragraph that runs long enough to wrap, so both of its lines are centred.</p>"
        + "<p>A centred paragraph as the last block:</p>"
        + "<p style=\"text-align: center;\">Last, and centred.</p><p></p>"

    /// The `longItems` note (171-4), in the stored form: items with a second paragraph, a
    /// quote, a code block, a rule and a heading after their first paragraph, a long task
    /// item ticked, one whose second paragraph follows a nested list, and a long item in
    /// a numbered list. Each block sits at the item's indent, with no marker.
    static var longItemsHTML: String {
        let box = "<label><input type=\"checkbox\" checked=\"\" disabled=\"\"><span></span></label>"
        return "<p>Items that hold more than one block.</p>"
            + "<ul><li><p>An item with a second paragraph</p><p>The second paragraph, which runs long enough to wrap onto another line.</p></li>"
            + "<li><p>An item holding a quote</p><blockquote><p>Quoted inside the item.</p></blockquote></li>"
            + "<li><p>An item holding code</p><pre><code>let inside = true</code></pre></li>"
            + "<li><p>An item holding a rule</p><hr><p>After the rule.</p></li>"
            + "<li><p>An item holding a heading</p><h3>A heading in an item</h3></li></ul>"
            + "<ol><li><p>A numbered item</p><p>Its second paragraph.</p></li>"
            + "<li><p>Then a nested list</p><ul><li><p>Nested</p></li></ul><p>And a paragraph after it.</p></li></ol>"
            + "<ul data-type=\"taskList\"><li data-checked=\"true\" data-type=\"taskItem\">\(box)<div><p>A ticked task</p><p>Its second paragraph is faded too.</p></div></li></ul>"
            + "<blockquote><ul><li><p>A long item in a quote</p><p>Its second paragraph.</p></li></ul></blockquote><p></p>"
    }

    /// A note ending in a long item whose last block is each kind, then the empty
    /// paragraph the web saves after it (171-4).
    static let longItemsLastHTML = [
        "longItemsParagraphLast": "<p>A second paragraph as the last block.</p><ul><li><p>First</p><p>Second, and last.</p></li></ul><p></p>",
        "longItemsQuoteLast": "<p>A quote in an item as the last block.</p><ul><li><p>First</p><blockquote><p>Quoted, and last.</p></blockquote></li></ul><p></p>",
        "longItemsCodeLast": "<p>Code in an item as the last block.</p><ul><li><p>First</p><pre><code>let last = 1</code></pre></li></ul><p></p>",
        "longItemsRuleLast": "<p>A rule in an item as the last block.</p><ul><li><p>First</p><hr></li></ul><p></p>",
    ]

    /// The `checklist` note, in the stored form, so the editor opens it editable.
    static var checklistHTML: String {
        func item(_ text: String, checked: Bool = false, _ lists: String = "") -> String {
            let box = checked ? "<input type=\"checkbox\" checked=\"\" disabled=\"\">" : "<input type=\"checkbox\" disabled=\"\">"
            return "<li data-checked=\"\(checked)\" data-type=\"taskItem\"><label>\(box)<span></span></label><div><p>\(text)</p>\(lists)</div></li>"
        }
        func tasks(_ items: String...) -> String { "<ul data-type=\"taskList\">\(items.joined())</ul>" }
        return "<p>Checklists in the editor and the reader.</p>"
            + tasks(
                item("Unticked"),
                item("Ticked", checked: true),
                item("A long item that wraps onto a second line, so the box sits on the first line"),
                item("Ticked, with a nested list", checked: true, tasks(item("Nested, unticked"), item("Nested, ticked", checked: true)))
            )
            + "<p>Mixed nesting.</p>"
            + "<ul><li><p>A bullet holding a checklist</p>\(tasks(item("A task in a bullet")))</li></ul>"
            + "<p>And the other way.</p>"
            + tasks(item("A task holding bullets", checked: false, "<ul><li><p>A bullet in a task</p></li></ul>"))
            + "<p>An empty last item inside a ticked one.</p>"
            + tasks(item("Ticked, ending in an empty item", checked: true, tasks(item(""))))
    }

    var body: some View {
        VStack(spacing: 0) {
            caption("Editor")
            if let controller {
                NoteTextViewRepresentable(controller: controller)
                    .frame(maxHeight: .infinity)
            } else {
                Spacer()
            }
            Rectangle().fill(Theme.glassBorder).frame(height: 1)
            caption("Reader")
            if let document = try? NoteHTMLParser.parse(html) {
                // NoteDocumentView's layout, with an anchor to scroll to the end.
                ScrollViewReader { proxy in
                    ScrollView {
                        NoteBlocksView(blocks: document.blocks, isTopLevel: true)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 24)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .task {
                        guard variant == "hundred" else { return }
                        try? await Task.sleep(for: .milliseconds(400))
                        proxy.scrollTo("end", anchor: .bottom)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .background(Theme.cardBg)
        .task {
            guard controller == nil, case .editable(let note) = FidelityGate.open(html) else { return }
            let made = NoteEditorController(note: note)
            controller = made
            if variant == "hundred" {
                try? await Task.sleep(for: .milliseconds(400))
                // The caret at the end, without the keyboard, scrolled into view.
                made.setSelection(NSRange(location: made.engine.string.length, length: 0))
                made.scrollCaretIntoView()
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.caption.weight(.semibold))
            .foregroundStyle(Theme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 4)
            .background(Theme.bgTertiary)
    }
}

#Preview("Mixed") {
    NavigationStack { EditorFixtureScreen(name: "mixed") }
}
#endif
