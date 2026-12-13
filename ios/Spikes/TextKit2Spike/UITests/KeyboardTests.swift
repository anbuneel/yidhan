import XCTest

/// Types through the real software keyboard, the path a person uses: the keyboard asks
/// the delegate, applies autocorrect, autocapitalisation and smart punctuation. The
/// hosted unit tests cannot see any of that.
final class KeyboardTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    @MainActor
    func launch(_ sample: String, caret: Int, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-sample", sample, "-caret", String(caret)] + extra
        app.launch()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10), "keyboard did not come up")
        return app
    }

    @MainActor
    func html(_ app: XCUIApplication) -> String {
        app.staticTexts["html"].label
    }

    @MainActor
    func testReturnTypingAndReturnOnEmptyItemThroughTheKeyboard() {
        let app = launch("bulletList", caret: 13)
        app.typeText("\nFour\n\nend")
        let result = html(app)
        print("OBSERVED keyboard list editing: \(result)")
        // XCUITest's typeText skips autocapitalisation in the simulator, so "end" may or
        // may not be capitalised; the structure is what this checks.
        XCTAssertEqual(result.lowercased(), "<ul><li><p>one</p></li><li><p>two</p></li><li><p>three</p></li><li><p>four</p></li></ul><p>end</p><p></p>")
    }

    @MainActor
    func testBackspaceAtItemStartThroughTheKeyboard() {
        let app = launch("bulletList", caret: 4)
        app.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(html(app), "<ul><li><p>One</p></li></ul><p>Two</p><ul><li><p>Three</p></li></ul><p></p>")
    }

    @MainActor
    func testReturnInsideAnOrderedItemThroughTheKeyboard() {
        let app = launch("orderedList", caret: 3) // "Fir|st"
        app.typeText("\n")
        XCTAssertEqual(html(app), "<ol><li><p>Fir</p></li><li><p>st</p></li><li><p>Second</p></li><li><p>Third</p></li></ol><p></p>")
    }

    @MainActor
    func testHardBreakButtonInAListItem() {
        let app = launch("bulletList", caret: 3)
        app.buttons["hardBreak"].tap()
        app.typeText("x")
        XCTAssertEqual(html(app), "<ul><li><p>One<br>x</p></li><li><p>Two</p></li><li><p>Three</p></li></ul><p></p>")
    }

    /// Smart punctuation with the text view's defaults. The web's SmartTypography (on by
    /// default) makes “ ” ‘ ’ — and …; record what iOS makes. Observed on iOS 27.2: typeText
    /// in the simulator applies no substitutions even with the defaults on, so this is a
    /// device check.
    @MainActor
    func testSmartPunctuationDefault() {
        let app = launch("emptyParagraphDoc", caret: 0)
        app.typeText("\"Hi\" it's a -- b... ")
        print("OBSERVED smart punctuation default: \(html(app))")
    }

    @MainActor
    func testSmartPunctuationOff() {
        let app = launch("emptyParagraphDoc", caret: 0, extra: ["-smartPunctuation", "off"])
        app.typeText("\"Hi\" it's a -- b... ")
        print("OBSERVED smart punctuation off: \(html(app))")
        XCTAssertTrue(html(app).contains("\"Hi\" it's a -- b..."))
    }

    @MainActor
    func testUnicodeItemTypingThroughTheKeyboard() {
        // "café cafe\u{301}": offset 9 sits between "e" and its combining accent, 10 is the
        // end. UITextView takes a programmatic caret at 9 and types inside the grapheme
        // (observed: "cafe!\u{301}"), so the editor must snap any caret it sets.
        let app = launch("unicode", caret: 10)
        app.typeText("!")
        XCTAssertTrue(html(app).hasPrefix("<ul><li><p>caf\u{00E9} cafe\u{0301}!</p></li>"), html(app))
    }

    @MainActor
    func testNoOpsThroughTheUIDoNotMarkChanged() {
        let app = launch("demo", caret: 5)
        let editor = app.textViews["editor"]
        editor.tap()
        editor.swipeUp()
        editor.swipeDown()
        editor.doubleTap() // selects a word
        editor.tap()
        XCTAssertEqual(app.staticTexts["status"].label, "editable · unchanged")
    }
}
