import Foundation
import Testing
@testable import YidhanCore

/// Quotes, code blocks and rules (171-3), where they should not fire. The web's own
/// behaviour is in the corpus (`quoteEdit/`, `codeEdit/`, `ruleEdit/`, `blockPaste/`);
/// these cover what the corpus cannot say: what never happens.
@Suite("Editor blocks: where they should not fire")
struct EditorBlockTests {
    static let code = "<pre><code>ab cd</code></pre><p>z</p>"

    static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    // MARK: Inside code

    @Test func boldDoesNothingInCode() throws {
        let driver = try EditorDriver(Self.code)
        driver.select(NSRange(location: 0, length: 2))
        driver.toggleMark(.bold)
        #expect(driver.saved == Self.code)
        driver.at(1)
        driver.toggleMark(.italic)
        driver.type("x")
        #expect(driver.saved == "<pre><code>axb cd</code></pre><p>z</p>")
    }

    @Test func aLinkIsNeverSetInCode() throws {
        let driver = try EditorDriver(Self.code)
        driver.select(NSRange(location: 0, length: 2))
        driver.link("https://example.com")
        #expect(!driver.saved.contains("<a "))
    }

    @Test func anAddressTypedInCodeIsNotLinked() throws {
        let driver = try EditorDriver("<pre><code>a</code></pre><p>z</p>")
        driver.at(1)
        driver.typeKeys(" https://example.com ")
        #expect(driver.saved == "<pre><code>a https://example.com </code></pre><p>z</p>")
    }

    @Test(arguments: ["\"", "'", "--", "...", "(c)", "->"])
    func smartTypographyDoesNothingInCode(text: String) throws {
        let driver = try EditorDriver("<pre><code>a </code></pre><p>z</p>")
        driver.at(2)
        driver.typeKeys(text)
        #expect(driver.saved == "<pre><code>a \(Self.escaped(text))</code></pre><p>z</p>")
    }

    @Test(arguments: ["> ", "```", "---", "- ", "1. ", "# ", "**b**"])
    func inputRulesDoNothingInCode(text: String) throws {
        let driver = try EditorDriver("<pre><code></code></pre><p>z</p>")
        driver.at(0)
        driver.typeKeys(text)
        #expect(driver.saved == "<pre><code>\(Self.escaped(text))</code></pre><p>z</p>")
    }

    @Test func pastedHTMLInCodeIsTextOnly() throws {
        let driver = try EditorDriver(Self.code)
        driver.at(2)
        driver.paste(PasteHTMLReader.slice(fromHTML: "<p><strong>x</strong></p><blockquote><p>q</p></blockquote><hr>", preserveWhitespace: false))
        #expect(driver.saved == "<pre><code>abx\nq cd</code></pre><p>z</p>")
    }

    /// A paste with the caret on a rule replaces the rule. With only the empty last
    /// paragraph after it, it read the rule's quotes past the end of the text and crashed
    /// (review of PR 393, item M).
    @Test(arguments: [
        ("<p>a</p><hr><p></p>", 2, "<p>a</p><p>x</p><p></p>"),
        ("<blockquote><p>a</p><hr></blockquote><p></p>", 2, "<blockquote><p>a</p><p>x</p></blockquote><p></p>"),
    ])
    func aPasteOnARuleBeforeTheLastParagraphReplacesIt(stored: String, rule: Int, expected: String) throws {
        let driver = try EditorDriver(stored)
        driver.at(rule)
        driver.paste(PasteHTMLReader.slice(fromHTML: "<p>x</p>", preserveWhitespace: false))
        #expect(driver.saved == expected)
    }

    /// The toolbar's active list and heading inside an item's later blocks (review of PR
    /// 393, item K).
    @Test func aBlockInsideAnItemKnowsItsListAndHeading() {
        let levels = [EditorListLevel(kind: .ordered, number: 1)]
        #expect(EditorBlockKind.inItem(levels: levels, leaf: .paragraph).enclosingListKind == .ordered)
        #expect(EditorBlockKind.inItem(levels: levels, leaf: .heading(.two)).leafKind == .heading(.two))
        #expect(EditorBlockKind.listItem(EditorListPath(levels)).enclosingListKind == .ordered)
        #expect(EditorBlockKind.paragraph.enclosingListKind == nil)
    }

    /// Delete at the end of a quote inside an item, before a list nested in the item: the
    /// web makes a list in a quote in an item, which the editor cannot hold. Nothing
    /// changes, and it says so, so no empty undo step is made (second review of PR 393).
    @Test func deleteBeforeANestedListAfterAQuoteInAnItemChangesNothing() throws {
        let stored = "<ul><li><p>a</p><blockquote><p>b</p></blockquote><ul><li><p>c</p></li></ul></li></ul><p></p>"
        let driver = try EditorDriver(stored)
        #expect(driver.engine.press(.deleteForward, at: NSRange(location: driver.offset([1, 1]), length: 0)) == .unchanged)
        #expect(driver.saved == stored)
    }

    // MARK: Input rules mid-line

    @Test(arguments: ["> ", "---", "```"])
    func aBlockRuleMidLineDoesNothing(text: String) throws {
        let driver = try EditorDriver("<p>ab</p>")
        driver.at(1)
        driver.typeKeys(text)
        #expect(!driver.saved.contains("<blockquote>"))
        #expect(!driver.saved.contains("<hr>"))
        #expect(!driver.saved.contains("<pre>"))
    }

    /// In an item's first paragraph the web runs no quote or code rule: an item starts
    /// with a paragraph (171-4). The rule rule does run there (the corpus records it).
    @Test(arguments: ["> ", "``` "])
    func aQuoteOrCodeRuleInAListItemDoesNothing(typed: String) throws {
        let driver = try EditorDriver("<ul><li><p></p></li></ul>")
        driver.at(0)
        driver.typeKeys(typed)
        // A trailing space is stored as `&nbsp;`, as the web stores it.
        let escaped = typed.replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: " ", with: "&nbsp;")
        #expect(driver.saved == "<ul><li><p>\(escaped)</p></li></ul><p></p>")
    }

    // MARK: Rules

    /// A rule in a list item goes inside the item, after its first paragraph (171-4).
    @Test func theRuleCommandGoesInsideAListItem() throws {
        let driver = try EditorDriver("<ul><li><p>a</p></li></ul>")
        #expect(driver.engine.canInsertRule(at: NSRange(location: 1, length: 0)))
        driver.at(1)
        _ = driver.command("horizontalRule")
        #expect(driver.saved == "<ul><li><p>a</p><hr><p></p></li></ul><p></p>")
    }

    @Test func typingOnASelectedRuleReplacesIt() throws {
        let driver = try EditorDriver("<p>a</p><hr><p></p><p>z</p>")
        // Points count textblocks; a rule is not one.
        driver.at(driver.offset([1, 0]))
        driver.press(.deleteBackward)
        driver.type("X")
        #expect(driver.saved == "<p>a</p><p>X</p><p>z</p>")
    }

    // MARK: Undo

    @Test(arguments: ["blockquote", "codeBlock", "horizontalRule"])
    func everyBlockCommandUndoesInOneRestore(command: String) throws {
        let html = "<h2>h</h2><blockquote><p>q</p></blockquote><pre><code>c\nd</code></pre><ul><li><p>ab</p></li></ul><p>y</p>"
        let length = try EditorDriver(html).engine.string.length
        for start in stride(from: 0, through: length, by: 2) {
            for end in stride(from: start, through: length, by: 3) {
                let driver = try EditorDriver(html)
                let before = driver.engine.snapshot()
                driver.select(NSRange(location: start, length: end - start))
                if command == "horizontalRule", !driver.engine.canInsertRule(at: driver.selection) { continue }
                driver.command(command)
                driver.engine.restore(before)
                driver.session.contentDidChange()
                #expect(EditorKit.html(driver.session) == html, "\(command) over \(start)..<\(end)")
            }
        }
    }

    @Test(arguments: [EditorKey.returnKey, .deleteBackward, .deleteForward])
    func everyBlockKeyUndoesInOneRestore(key: EditorKey) throws {
        let html = "<p>x</p><blockquote><p>q</p><p></p></blockquote><pre><code>c\n\nd</code></pre><hr><p>y</p>"
        for location in 0...(try EditorDriver(html).engine.string.length) {
            let driver = try EditorDriver(html)
            let before = driver.engine.snapshot()
            driver.at(location)
            driver.press(key)
            driver.engine.restore(before)
            driver.session.contentDidChange()
            #expect(EditorKit.html(driver.session) == html, "\(key) at \(location)")
        }
    }

    // MARK: Read-only notes

    @Test(arguments: [
        "<p style=\"text-align:center;\">x</p><blockquote><p>q</p></blockquote>",
        "<ul><li><p>a</p><blockquote><ul><li><p>b</p></li></ul></blockquote></li></ul><pre><code>c</code></pre>",
        "<blockquote class=\"x\"><p>q</p></blockquote>",
        "<pre><code class=\"language-js\">c</code></pre>",
        "<pre>c</pre>",
        "<blockquote></blockquote>",
        "<hr class=\"x\"><p>b</p>",
    ])
    func formsTheWebWouldNotWriteStayReadOnly(html: String) {
        guard case .readOnly = FidelityGate.open(html) else {
            Issue.record("opened editable: \(html)")
            return
        }
    }
}
