import Foundation
import Testing
@testable import YidhanCore

// Where a link must not open comes first: every one of these renders as plain text.
struct LinkPolicyRefusesTests {
    @Test(arguments: [
        "javascript:alert(1)",
        " JavaScript:alert(1)",
        "JAVASCRIPT:alert(1)",
        "java\tscript:alert(1)",
        "java\nscript:alert(1)",
        "javascript&colon;alert(1)",
        "data:text/html,<script>alert(1)</script>",
        "data:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==",
        "vbscript:msgbox(1)",
        "file:///etc/passwd",
        "file://localhost/etc/passwd",
        "tel:",
        "tel:+1 555 0100",
        "TEL:+15555550100",
        "sms:+15555550100",
        "facetime:someone@example.com",
        "yidhan://unlock",
        "shortcuts://run-shortcut?name=x",
        "itms-services://?action=download-manifest",
        "blob:https://example.com/uuid",
        "about:blank",
        "ftp://example.com/file",
        "",
        " ",
        "/notes/1",
        "notes/1",
        "#section",
        "?q=1",
        "//evil.example.com/path",
        "example.com",
        "www.example.com",
        "https:",
        "https://",
        "https:example.com",
        "https:/example.com",
        "http://",
        "mailto:",
        "HTTPS://example.com",
        "Http://example.com",
        "MAILTO:someone@example.com",
        " https://example.com",
        "https://example.com ",
        "\nhttps://example.com",
        "\u{0}https://example.com",
        "\u{7F}https://example.com",
        "\u{85}https://example.com",
        "\u{FEFF}https://example.com",
        "\u{2028}https://example.com",
        "https://exa mple.com",
        "https://example.com/\tpath",
        "https\u{0}://example.com",
        "ｈttps://example.com", // fullwidth h
        "https\u{200B}://example.com", // zero-width space inside the scheme
    ])
    func refused(_ href: String) {
        #expect(LinkPolicy.openableURL(for: href) == nil)
    }

    @Test func missingHrefIsRefused() {
        #expect(LinkPolicy.openableURL(for: nil) == nil)
    }

    @Test(arguments: ["javascript:alert(1)", "sms:123", "yidhan://unlock", "/relative", "HTTPS://example.com"])
    func isOpenableRefusesOtherSchemes(_ string: String) throws {
        let url = try #require(URL(string: string))
        #expect(!LinkPolicy.isOpenable(url))
    }
}

struct LinkPolicyOpensTests {
    @Test(arguments: [
        "https://example.com",
        "https://example.com/",
        "https://example.com/path?q=1&r=2#frag",
        "http://example.com",
        "https://user@example.com/",
        "https://example.com:8443/x",
        "https://xn--bcher-kva.example/",
        "https://example.com/caf%C3%A9",
        "mailto:someone@example.com",
        "mailto:someone@example.com?subject=Hi%20there",
        "tel:+15555550100",
        "tel:555-0100",
    ])
    func opens(_ href: String) throws {
        let url = try #require(LinkPolicy.openableURL(for: href))
        #expect(url.absoluteString == href)
        #expect(LinkPolicy.isOpenable(url))
    }
}

struct InlineStyleTests {
    private func mark(_ kind: InlineMark.Kind, href: String? = nil) -> InlineMark {
        InlineMark(kind: kind, tag: "x", attributes: href.map { [HTMLAttribute(name: "href", value: $0)] } ?? [])
    }

    @Test func noMarksIsPlain() {
        #expect(InlineStyle(marks: []) == InlineStyle())
    }

    @Test func unknownMarkChangesNothing() {
        #expect(InlineStyle(marks: [mark(.other), mark(.other)]) == InlineStyle())
    }

    @Test func nestedMarksCombine() throws {
        let style = InlineStyle(marks: [mark(.link, href: "https://example.com"), mark(.italic), mark(.bold)])
        #expect(style.isBold)
        #expect(style.isItalic)
        #expect(style.link == URL(string: "https://example.com"))
        #expect(!style.isUnderlined && !style.isStruck && !style.isCode && style.background == nil)
    }

    @Test func everyMarkKind() {
        let style = InlineStyle(marks: [mark(.underline), mark(.strike), mark(.code)])
        #expect(style.isUnderlined && style.isStruck && style.isCode)
        #expect(style.background == .code)
    }

    @Test func innerBackgroundWins() {
        #expect(InlineStyle(marks: [mark(.highlight), mark(.code)]).background == .code)
        #expect(InlineStyle(marks: [mark(.code), mark(.highlight)]).background == .highlight)
    }

    @Test func unsafeLinkIsPlainText() {
        #expect(InlineStyle(marks: [mark(.link, href: "javascript:alert(1)")]).link == nil)
        #expect(InlineStyle(marks: [mark(.link)]).link == nil)
        #expect(InlineStyle(marks: [mark(.link, href: "")]).link == nil)
    }

    @Test func innermostLinkDecides() {
        let unsafeInside = InlineStyle(marks: [mark(.link, href: "https://example.com"), mark(.link, href: "javascript:x")])
        #expect(unsafeInside.link == nil)
        let safeInside = InlineStyle(marks: [mark(.link, href: "javascript:x"), mark(.link, href: "https://example.com")])
        #expect(safeInside.link == URL(string: "https://example.com"))
    }

    @Test func runsFromParsedHTMLCarryTheirStyle() throws {
        let doc = try NoteHTMLParser.parse(
            #"<p><a href="https://example.com"><em><strong>all three</strong></em></a><mark></mark><strong></strong><a href="https://example.com">   </a>x<blink>kept</blink></p>"#
        )
        guard case .paragraph(let p) = doc.blocks.first else {
            Issue.record("expected a paragraph")
            return
        }
        let runs = InlineRun.runs(for: p.content)
        #expect(runs.map(\.text) == ["all three", " ", "x", "kept"])
        #expect(runs[0].style.isBold && runs[0].style.isItalic && runs[0].style.link != nil)
        // A link around whitespace only keeps its space and stays a link.
        #expect(runs[1].style.link != nil)
        #expect(runs[3].style == InlineStyle())
    }
}

struct UnsafeLinksFixtureTests {
    @Test func onlyAllowedSchemesOpen() throws {
        let doc = try Fixture.document("unsafe-links")
        var opened: [String] = []
        var plain: [String] = []
        func visit(_ blocks: [NoteBlock]) {
            for block in blocks {
                switch block {
                case .paragraph(let p):
                    for run in InlineRun.runs(for: p.content) where run.marks.contains(where: { $0.kind == .link }) {
                        if let url = run.style.link { opened.append(url.absoluteString) } else { plain.append(run.text) }
                    }
                case .bulletList(let list): list.items.forEach { visit($0.blocks) }
                default: break
                }
            }
        }
        visit(doc.blocks)
        #expect(opened == ["https://example.com/safe", "http://example.com/plain-http", "mailto:someone@example.com"])
        #expect(plain.count == 13)
        #expect(plain.allSatisfy { !$0.isEmpty })
    }
}
