import Foundation
import Testing
@testable import YidhanCore

/// Nested lists (178). What each key and command stores is checked against the web case
/// by case in `EditorListCorpusTests` (the `nested/` cases); these test where the rules
/// must not fire, the repair pass, and undo.
@Suite("Editor lists: nesting") struct EditorNestedListTests {
    static let editable = WebNoteCorpus.loaded.cases.filter { $0.expect == "editable" && $0.source != "edit" }

    /// Opening a note never changes it, so the repair that runs after every structural
    /// edit must leave a stored note alone: no number, no kind, no byte.
    @Test(arguments: editable)
    func repairChangesNothingInAStoredNote(entry: WebNoteCorpus.Case) throws {
        let driver = try EditorDriver(entry.stored)
        let before = NSAttributedString(attributedString: driver.engine.storage)
        let lastBlock = driver.engine.lastBlock
        driver.engine.repairNesting()
        #expect(driver.engine.storage.isEqual(to: before))
        #expect(driver.engine.lastBlock == lastBlock)
        #expect(!driver.session.isChanged)
    }

    @Test func eachNestedListOpensWithItsOwnNumber() throws {
        let driver = try EditorDriver("<ul><li><p>a</p><ul><li><p>b</p></li></ul><ul><li><p>c</p></li></ul></li></ul><p></p>")
        let paths = EditorText.paragraphs(in: driver.engine.string).compactMap { driver.engine.blockKind(of: $0).listPath }
        #expect(paths.map(\.depth) == [1, 2, 2])
        #expect(paths[1].list != paths[2].list, "two neighbouring bullet lists in one item stay two lists")
        #expect(driver.saved == "<ul><li><p>a</p><ul><li><p>b</p></li></ul><ul><li><p>c</p></li></ul></li></ul><p></p>")
    }

    // MARK: Where it must not fire

    /// Two lists that touch are two lists, and the list button joins only the list it
    /// made with the ones right before and after it, as Tiptap's `joinListBackwards` and
    /// `joinListForwards` do. Lists inside its items stay as they are.
    @Test func theListButtonLeavesTwoNestedListsThatTouchApart() throws {
        let inner = "<ol><li><p>b</p></li></ol><ol><li><p>c</p></li></ol>"
        let driver = try EditorDriver("<ul><li><p>a</p>\(inner)</li></ul><p></p>")
        driver.at(0)
        #expect(driver.command("orderedList"))
        #expect(driver.saved == "<ol><li><p>a</p>\(inner)</li></ol><p></p>")
    }

    @Test func theListButtonInALaterItemLeavesListsInEarlierItemsApart() throws {
        let inner = "<ul><li><p>b</p></li></ul><ul><li><p>c</p></li></ul>"
        let driver = try EditorDriver("<ol><li><p>a</p>\(inner)</li><li><p>d</p></li></ol><p></p>")
        driver.at(driver.offset([3, 0]))
        #expect(driver.command("bulletList"))
        #expect(driver.saved == "<ul><li><p>a</p>\(inner)</li><li><p>d</p></li></ul><p></p>")
    }

    /// A paragraph made into an item takes the list after it in, whole. The two lists
    /// that touch inside that list are not joined.
    @Test func wrappingAParagraphLeavesListsThatTouchInTheNextListApart() throws {
        let list = "<ul><li><p>a</p><ol><li><p>b</p></li></ol><ol><li><p>c</p></li></ol></li></ul>"
        let driver = try EditorDriver("<p>p</p>\(list)<p></p>")
        driver.select(NSRange(location: 0, length: 3))
        #expect(driver.command("bulletList"))
        #expect(driver.saved == "<ul><li><p>p</p>\(list)</li></ul><p></p>")
    }

    /// Two lists that touch after the one the button changed: it joins the first of them
    /// and no more.
    @Test func theListButtonJoinsTheNextListOnly() throws {
        let driver = try EditorDriver("<ul><li><p>a</p></li></ul><ol><li><p>b</p></li></ol><ol><li><p>c</p></li></ol><p></p>")
        driver.at(0)
        #expect(driver.command("orderedList"))
        #expect(driver.saved == "<ol><li><p>a</p></li><li><p>b</p></li></ol><ol><li><p>c</p></li></ol><p></p>")
    }

    @Test func shiftTabInAParagraphBetweenNestedListsDoesNothing() throws {
        let html = "<ul><li><p>a</p><ul><li><p>b</p></li></ul></li></ul><p>q</p><ol><li><p>c</p><ol><li><p>d</p></li></ol></li></ol><p></p>"
        let driver = try EditorDriver(html)
        #expect(driver.engine.press(.shiftTab, at: NSRange(location: driver.offset([2, 0]), length: 0)) == .unchanged)
        #expect(!driver.session.isChanged)
    }

    @Test func tabInANestedItemLeavesTheOtherListsByteForByte() throws {
        let other = "<ol><li><p>x</p><ul><li><p>y</p></li></ul></li></ol>"
        let driver = try EditorDriver("\(other)<p>q</p><ul><li><p>a</p></li><li><p>b</p></li></ul><p>r</p>\(other)<p></p>")
        driver.at(driver.offset([4, 0]))
        driver.press(.tab)
        #expect(driver.saved == "\(other)<p>q</p><ul><li><p>a</p><ul><li><p>b</p></li></ul></li></ul><p>r</p>\(other)<p></p>")
    }

    @Test func returnInAnEmptyItemWithNestedItemsSplitsInsteadOfLifting() throws {
        let driver = try EditorDriver("<ul><li><p></p><ul><li><p>b</p></li></ul></li></ul><p></p>")
        driver.at(0)
        driver.press(.returnKey)
        #expect(driver.saved == "<ul><li><p></p></li><li><p></p><ul><li><p>b</p></li></ul></li></ul><p></p>")
    }

    @Test func aHeadingCommandOnAnItemWithNestedItemsChangesNothing() throws {
        let driver = try EditorDriver("<ul><li><p>a</p><ul><li><p>b</p></li></ul></li></ul><p></p>")
        #expect(!driver.engine.setTextBlock(.heading(.one), for: NSRange(location: 0, length: 0)))
        #expect(!driver.session.isChanged)
    }

    /// The deepest the web nests is the deepest iOS keeps: no level is lost on the way
    /// through the text view.
    @Test func aDeepListRoundTrips() throws {
        var html = "<p>end</p>"
        for depth in (1...12).reversed() {
            html = "<li><p>\(depth)</p>\(html == "<p>end</p>" ? "" : html)</li>"
            html = depth.isMultiple(of: 2) ? "<ol>\(html)</ol>" : "<ul>\(html)</ul>"
        }
        html += "<p></p>"
        guard case .editable = FidelityGate.check(html) else {
            Issue.record("not editable: \(html)")
            return
        }
        let driver = try EditorDriver(html)
        #expect(driver.saved == html)
        let paths = EditorText.paragraphs(in: driver.engine.string).compactMap { driver.engine.blockKind(of: $0).listPath }
        #expect(paths.map(\.depth) == Array(1...12))
    }

    // MARK: Undo

    @Test(arguments: [EditorKey.returnKey, .deleteBackward, .deleteForward, .tab, .shiftTab])
    func everyKeyInANestedListUndoesInOneRestore(key: EditorKey) throws {
        let html = "<p>x</p><ul><li><p>ab</p><ol><li><p>c</p></li><li><p></p></li></ol></li><li><p>d</p><ul><li><p>e</p></li></ul></li></ul><p>y</p>"
        for location in 0...EditorDriver(try EditorKit.session(html)).engine.string.length {
            let driver = try EditorDriver(html)
            let before = driver.engine.snapshot()
            driver.at(location)
            driver.press(key)
            driver.engine.restore(before)
            driver.session.contentDidChange()
            #expect(EditorKit.html(driver.session) == html, "\(key) at \(location)")
            #expect(!driver.session.isChanged)
        }
    }

    // MARK: The model

    @Test func theTextViewKeepsTheTreeOfEveryEditableCorpusNote() throws {
        for entry in Self.editable {
            guard case .editable(let document) = FidelityGate.check(entry.stored) else { continue }
            let content = EditorText.content(for: document)
            let rebuilt = EditorText.document(from: content.text, lastBlock: content.lastBlock, lastQuotes: content.lastQuotes, lastAlign: content.lastAlign, emptyIsNoBlocks: content.emptyIsNoBlocks)
            #expect(rebuilt == document, "\(entry.name)")
        }
    }

    /// A path that hangs from nothing cannot come from the engine, but the model built
    /// from one is still one the serializer writes and the gate opens.
    @Test func anOrphanedPathStillBuildsAWritableModel() throws {
        let text = NSMutableAttributedString()
        let orphan = EditorBlockKind.listItem(EditorListPath([EditorListLevel(kind: .bullet, number: 1), EditorListLevel(kind: .ordered, number: 2)]))
        text.append(NSAttributedString(string: "p", attributes: [.yidhanBlock: "p"]))
        text.append(NSAttributedString(string: "\n", attributes: [.yidhanBlock: "p"]))
        text.append(NSAttributedString(string: "x", attributes: [.yidhanBlock: orphan.attributeValue]))
        let document = EditorText.document(from: text, lastBlock: orphan, lastQuotes: [], lastAlign: nil, emptyIsNoBlocks: false)
        let html = NoteHTMLSerializer.serializeForSave(document)
        guard case .editable = FidelityGate.check(html) else {
            Issue.record("not editable: \(html)")
            return
        }
    }
}
