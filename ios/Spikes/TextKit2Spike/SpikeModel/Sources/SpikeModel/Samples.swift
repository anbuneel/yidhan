// Hand-written samples in the stored form the web writes: Tiptap getHTML() after
// sanitizeHtml. Every list item's text is wrapped in <p>, <br> has no slash, and a
// document that ends in a list gets the trailing empty paragraph StarterKit's
// TrailingNode adds. No real note content.

public struct Sample: Sendable, Identifiable {
    public let id: String
    public let html: String

    public init(id: String, html: String) {
        self.id = id
        self.html = html
    }
}

public enum Samples {
    public static let editable: [Sample] = [
        Sample(id: "paragraph", html: "<p>A plain paragraph.</p>"),
        Sample(id: "emptyParagraphs", html: "<p>First</p><p></p><p></p><p>After two empty paragraphs</p>"),
        Sample(id: "hardBreak", html: "<p>Line one<br>Line two</p>"),
        Sample(id: "trailingHardBreak", html: "<p>Ends with a break<br></p>"),
        Sample(id: "headings", html: "<h1>Heading one</h1><h2>Heading two</h2><h3>Heading three</h3><p>Body text.</p>"),
        Sample(id: "endsInHeading", html: "<p>Body</p><h2>Ends in a heading</h2>"),
        Sample(id: "bulletList", html: "<ul><li><p>One</p></li><li><p>Two</p></li><li><p>Three</p></li></ul><p></p>"),
        Sample(id: "orderedList", html: "<ol><li><p>First</p></li><li><p>Second</p></li><li><p>Third</p></li></ol><p></p>"),
        Sample(id: "emptyListItem", html: "<ul><li><p>Before</p></li><li><p></p></li><li><p>After</p></li></ul><p></p>"),
        Sample(id: "adjacentLists", html: "<ul><li><p>a</p></li></ul><ul><li><p>b</p></li></ul><ol><li><p>c</p></li></ol><p></p>"),
        Sample(id: "listHardBreak", html: "<ul><li><p>Item with<br>a hard break</p></li><li><p><strong>Bold</strong> item</p></li></ul><p></p>"),
        Sample(id: "marks", html: "<p><strong>bold</strong> and <em>italic</em> and <strong><em>both</em></strong></p>"),
        Sample(id: "overlappingMarks", html: "<p><strong>bold <em>bold italic</em></strong><em> italic</em></p>"),
        Sample(id: "markedBreak", html: "<p><strong>a<br>b</strong></p>"),
        Sample(id: "entities", html: "<p>Fish &amp; chips &lt;3 &gt; 2&nbsp; spaces \"quotes\" 'single'</p>"),
        Sample(id: "unicode", html: "<ul><li><p>caf\u{00E9} cafe\u{0301}</p></li><li><p>\u{1F44D}\u{1F3FD} thumbs</p></li><li><p>\u{05E9}\u{05DC}\u{05D5}\u{05DD} \u{05E2}\u{05D5}\u{05DC}\u{05DD}</p></li></ul><p></p>"),
        Sample(id: "emptyParagraphDoc", html: "<p></p>"),
        Sample(id: "emptyString", html: ""),
    ]

    /// Must open as not editable, never be dropped or rewritten.
    public static let notEditable: [Sample] = [
        Sample(id: "taskList", html: "<ul data-type=\"taskList\"><li data-checked=\"false\" data-type=\"taskItem\"><label><input type=\"checkbox\" disabled=\"\"><span></span></label><div><p>todo</p></div></li></ul><p></p>"),
        Sample(id: "codeBlock", html: "<pre><code>let x = 1</code></pre><p></p>"),
        Sample(id: "inlineCode", html: "<p>use <code>x</code></p>"),
        Sample(id: "link", html: "<p><a target=\"_blank\" rel=\"noopener noreferrer nofollow\" href=\"https://example.com\">link</a></p>"),
        Sample(id: "javascriptLink", html: "<p><a href=\"javascript:alert(1)\">x</a></p>"),
        Sample(id: "highlight", html: "<p><mark>marked</mark></p>"),
        Sample(id: "underline", html: "<p><u>under</u></p>"),
        Sample(id: "strike", html: "<p><s>struck</s></p>"),
        Sample(id: "blockquote", html: "<blockquote><p>quote</p></blockquote>"),
        Sample(id: "horizontalRule", html: "<p>a</p><hr><p>b</p>"),
        Sample(id: "heading4", html: "<h4>four</h4>"),
        Sample(id: "textAlign", html: "<p style=\"text-align: center;\">centred</p>"),
        Sample(id: "nestedList", html: "<ul><li><p>outer</p><ul><li><p>inner</p></li></ul></li></ul><p></p>"),
        Sample(id: "twoParagraphItem", html: "<ul><li><p>one</p><p>two</p></li></ul><p></p>"),
        Sample(id: "orderedStart", html: "<ol start=\"3\"><li><p>three</p></li></ol><p></p>"),
        Sample(id: "unknownTag", html: "<p><span>x</span></p>"),
        Sample(id: "unknownAttribute", html: "<p class=\"x\">x</p>"),
        Sample(id: "selfClosingBreak", html: "<p>a<br />b</p>"),
        Sample(id: "quotEntity", html: "<p>&quot;x&quot;</p>"),
        Sample(id: "wrongMarkOrder", html: "<p><em><strong>x</strong></em></p>"),
        Sample(id: "splitMarks", html: "<p><strong>a</strong><strong>b</strong></p>"),
        Sample(id: "textOutsideBlock", html: "loose text"),
        Sample(id: "newlineInText", html: "<p>a\nb</p>"),
        Sample(id: "endsInEmptyHeading", html: "<p>a</p><h1></h1>"),
        Sample(id: "endsInEmptyListItem", html: "<ul><li><p>a</p></li><li><p></p></li></ul>"),
    ]

    /// A long document for scrolling: headings, paragraphs, lists and hard breaks.
    public static let long: Sample = {
        var html = ""
        for section in 1...40 {
            html += "<h2>Section \(section)</h2>"
            html += "<p>Paragraph \(section) with enough words to wrap onto a second line on a phone screen, so line fragments are not all one height.</p>"
            html += "<ul><li><p>Point \(section).1</p></li><li><p>Point \(section).2 with<br>a hard break</p></li></ul>"
            html += "<ol><li><p>Step one</p></li><li><p>Step two</p></li></ol>"
        }
        html += "<p>The end.</p>"
        return Sample(id: "long", html: html)
    }()

    public static func named(_ id: String) -> Sample? {
        if id == long.id { return long }
        return (editable + notEditable).first { $0.id == id }
    }
}
