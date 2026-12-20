import Foundation
import Testing
@testable import YidhanCore

/// Links (171-2) where they should not change anything. What they should do is in the
/// corpus (`linkEdit/`, `autolink/`, `linkPaste/`), replayed by `EditorListCorpusTests`.
@Suite struct EditorLinkTests {
    static func a(_ href: String, _ text: String) -> String {
        "<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"\(href)\">\(text)</a>"
    }

    static let link = a("https://example.com/", "l")

    /// A link does not make a note editable that was not: each of these stays read-only.
    @Test(arguments: [
        ("<blockquote class=\"x\"><p>\(link)</p></blockquote>", ReadOnlyReason.notStoredForm),
        ("<pre class=\"x\"><code>x</code></pre><p>\(link)</p>", .notStoredForm),
        ("<hr class=\"x\"><p>\(link)</p>", .notStoredForm),
        ("<p style=\"text-align:center;\">\(link)</p>", .textAlign),
        ("<ul><li><p>\(link)</p><blockquote><ul><li><p>second</p></li></ul></blockquote></li></ul><p></p>", .listItemContent),
    ])
    func aNoteOutsideTheSubsetStaysReadOnlyWithALink(html: String, reason: ReadOnlyReason) {
        #expect(FidelityGate.check(html) == .readOnly(reason))
    }

    /// A link the web would not write stays read-only, and is never made editable.
    @Test(arguments: [
        "<p><a target=\"_blank\" rel=\"noopener noreferrer\" href=\"javascript:alert(1)\">x</a></p>",
        "<p><a target=\"_blank\" rel=\"noopener noreferrer\" href=\"JavaScript:alert(1)\">x</a></p>",
        "<p><a target=\"_blank\" rel=\"noopener noreferrer\" href=\"java&#9;script:alert(1)\">x</a></p>",
        "<p><a target=\"_blank\" rel=\"noopener noreferrer\" href=\"data:text/html,x\">x</a></p>",
        "<p><a target=\"_blank\" rel=\"noopener noreferrer\" href=\"vbscript:x\">x</a></p>",
        "<p><a target=\"_blank\" rel=\"noopener noreferrer\" href=\"\">x</a></p>",
        "<p><a target=\"_blank\" rel=\"noopener noreferrer\">x</a></p>",
        "<p><a target=\"_blank\" rel=\"noopener noreferrer\" href=\" https://example.com/\">x</a></p>",
        "<p><a target=\"_blank\" rel=\"noopener noreferrer\" href=\"https://example.com/\" title=\"t\">x</a></p>",
        "<p><a target=\"_blank\" rel=\"noopener noreferrer\" href=\"https://example.com/\" class=\"c\">x</a></p>",
        "<p><a target=\"_blank\" rel=\"noopener noreferrer\" href=\"https://example.com/\" data-x=\"1\">x</a></p>",
        "<p><a target=\"_self\" rel=\"noopener noreferrer\" href=\"https://example.com/\">x</a></p>",
        "<p><a target=\"_blank\" rel=\"noopener noreferrer nofollow\" href=\"https://example.com/\">x</a></p>",
        "<p><a href=\"https://example.com/\" target=\"_blank\" rel=\"noopener noreferrer\">x</a></p>",
        "<p><code><a target=\"_blank\" rel=\"noopener noreferrer\" href=\"https://example.com/\">x</a></code></p>",
    ])
    func aLinkTheWebWouldNotWriteStaysReadOnly(html: String) {
        guard case .readOnly = FidelityGate.check(html) else {
            Issue.record("opened editable: \(html)")
            return
        }
    }

    @Test func removingALinkChangesNoCharacter() throws {
        let driver = try EditorDriver("<p>a\(Self.a("https://example.com/", "<strong>b</strong>c"))d</p>")
        let before = driver.engine.string as String
        driver.at(2)
        driver.unlink()
        #expect(driver.engine.string as String == before)
        #expect(driver.saved == "<p>a<strong>b</strong>cd</p>")
    }

    /// The engine never stores a target its own gate would refuse, whatever it is handed.
    @Test(arguments: ["javascript:alert(1)", "data:text/html,x", " https://example.com/", "https://a.com/<b>", ""])
    func applyLinkRefusesATargetTheGateRefuses(href: String) throws {
        let driver = try EditorDriver("<p>abcd</p>")
        let target = driver.engine.linkTarget(for: NSRange(location: 1, length: 2))
        driver.engine.applyLink(href, at: target)
        driver.engine.applyLink(href, at: driver.engine.linkTarget(for: NSRange(location: 0, length: 0)))
        driver.session.contentDidChange()
        #expect(driver.saved == "<p>abcd</p>")
        #expect(!driver.session.isChanged)
    }

    @Test func linkingOnlyInlineCodeChangesNothing() throws {
        let driver = try EditorDriver("<p><code>ab</code></p>")
        driver.select(NSRange(location: 0, length: 2))
        driver.link("https://example.com")
        #expect(driver.saved == "<p><code>ab</code></p>")
    }

    @Test func noLinkMeansNoSheetLinkToRemove() throws {
        let driver = try EditorDriver("<p>ab \(Self.a("https://example.com/", "c"))</p>")
        #expect(driver.engine.linkTarget(for: NSRange(location: 1, length: 0)).href == nil)
        #expect(driver.engine.linkTarget(for: NSRange(location: 0, length: 2)).href == nil)
        // Part plain, part linked: not "on a link", as the web's isActive says.
        #expect(driver.engine.linkTarget(for: NSRange(location: 1, length: 3)).href == nil)
        #expect(driver.engine.linkTarget(for: NSRange(location: 3, length: 0)).href == "https://example.com/")
    }

    /// Autolink runs only after whitespace or a split, never inside code, never over an
    /// existing link, and never on a delete.
    @Test(arguments: [
        ("<p>z</p>", [0, 0], "example.com", "<p>example.comz</p>"),
        ("<p><code>a</code>z</p>", [0, 1], "example.com ", "<p><code>aexample.com </code>z</p>"),
        ("<p>\(a("https://x.org/", "example.com"))z</p>", [0, 11], " ", "<p>\(a("https://x.org/", "example.com")) z</p>"),
    ] as [(String, [Int], String, String)])
    func autolinkDoesNotFire(html: String, at point: [Int], typed: String, expected: String) throws {
        let driver = try EditorDriver(html)
        driver.at(driver.offset(point))
        driver.typeKeys(typed)
        #expect(driver.saved == expected)
    }

    @Test func aDeleteNeverLinks() throws {
        let driver = try EditorDriver("<p>example.com xz</p>")
        driver.at(13)
        driver.press(.deleteBackward)
        #expect(driver.saved == "<p>example.com z</p>")
    }

    /// ArrowRight steps out of a link only at the very end of its paragraph.
    @Test func exitMarkOnlyAtTheEndOfAParagraph() throws {
        let driver = try EditorDriver("<p>\(Self.a("https://example.com/", "ab"))c</p><p>\(Self.a("https://example.com/", "d"))</p>")
        #expect(driver.engine.exitMark(at: NSRange(location: 1, length: 0)) == nil)
        #expect(driver.engine.exitMark(at: NSRange(location: 2, length: 0)) == nil)
        #expect(driver.engine.exitMark(at: NSRange(location: 3, length: 0)) == nil)
        #expect(driver.engine.exitMark(at: NSRange(location: 4, length: 1)) == nil)
        #expect(driver.engine.canExitMark(at: NSRange(location: 5, length: 0)))
    }

    /// A paste into code never links, and link-on-paste over a selection of code only is
    /// an ordinary paste.
    @Test func pasteIntoCodeNeverLinks() throws {
        let driver = try EditorDriver("<p><code>abcd</code></p>")
        driver.select(NSRange(location: 1, length: 2))
        driver.paste(.pasteText("https://example.com/", marks: driver.engine.pasteContextMarks(at: driver.selection)))
        #expect(driver.saved == "<p><code>ahttps://example.com/d</code></p>")
    }

    /// Two runs with different links are two links, and a link next to plain text does
    /// not merge into it: `EditableMarks` equality includes the link.
    @Test func marksWithDifferentLinksAreNotEqual() {
        #expect(EditableMarks.link("a") != EditableMarks.link("b"))
        #expect(EditableMarks.link("a") != EditableMarks())
        #expect(EditableMarks.bold.withLink("a") != EditableMarks.bold)
        #expect(Set([EditableMarks.link("a"), .link("b"), .link("a")]).count == 2)
    }
}
