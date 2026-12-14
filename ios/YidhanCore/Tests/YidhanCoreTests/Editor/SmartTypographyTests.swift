import Foundation
import Testing
@testable import YidhanCore

/// Smart typography (167-5). The web's results for the same typing are the `typing/`
/// corpus cases; these check where the rules must not fire.
@Suite struct SmartTypographyTests {
    @Test(arguments: [
        ("wait..", ".", "wait…"),
        ("a-", "-", "a—"),
        ("", "\"", "“"),
        ("a ", "\"", "a “"),
        ("(", "\"", "(“"),
        ("a", "\"", "a”"),
        ("", "'", "‘"),
        ("don", "'", "don’"),
    ])
    func eachRule(before: String, typed: String, expected: String) throws {
        let driver = try EditorDriver(before.isEmpty ? "<p></p>" : "<p>\(before)</p>")
        driver.at((before as NSString).length)
        driver.typeKeys(typed)
        #expect(driver.engine.string as String == expected)
    }

    @Test func otherCharactersNeverRunARule() throws {
        let session = try EditorKit.session("<p>a--</p>")
        for typed in ["x", " ", "—", "“", "1", "é", "👩‍💻"] {
            #expect(session.engine.smartTypographyMatch(typing: typed, over: NSRange(location: 3, length: 0)) == nil, "\(typed)")
        }
    }

    /// Opening a note runs no rule: the storage holds the stored text, straight quotes,
    /// double hyphens and three dots included, and the note reads unchanged.
    @Test func openingANoteNeverRewritesItsText() throws {
        let html = "<p>\"quoted\" -- it's ... '</p><h2>a--b</h2><ul><li><p>5'10\"</p></li></ul><p></p>"
        let session = try EditorKit.session(html)
        #expect(session.engine.string as String == "\"quoted\" -- it's ... '\na--b\n5'10\"\n")
        #expect(!session.isChanged)
        #expect(session.takeSave() == nil)
    }

    /// A paste is never typing: its characters stay as pasted.
    @Test func aPasteNeverRunsARule() throws {
        let driver = try EditorDriver("<p></p>")
        driver.paste(.pasteText("\"a\" -- b... 'c'", marks: []))
        #expect(driver.engine.string as String == "\"a\" -- b... 'c'")
        // Nor does typing a non-trigger right after it rewrite what was pasted.
        driver.typeKeys("x")
        #expect(driver.engine.string as String == "\"a\" -- b... 'c'x")
        driver.paste(.html("<p>wait..</p>"))
        driver.typeKeys("z")
        #expect(driver.engine.string as String == "\"a\" -- b... 'c'xwait..z")
    }

    @Test func backspaceUndoesARuleOnlyStraightAfterIt() throws {
        let driver = try EditorDriver("<p></p>")
        driver.typeKeys("a--")
        #expect(driver.engine.string as String == "a—")
        driver.at(1)
        driver.at(2)
        // The caret moved away and back: Backspace deletes as usual.
        driver.press(.deleteBackward)
        #expect(driver.engine.string as String == "a")
    }

    @Test func aRuleNeverReachesAcrossAParagraph() throws {
        let driver = try EditorDriver("<p>a-</p><p></p>")
        driver.at(3)
        driver.typeKeys("-")
        #expect(driver.engine.string as String == "a-\n-")
    }
}
