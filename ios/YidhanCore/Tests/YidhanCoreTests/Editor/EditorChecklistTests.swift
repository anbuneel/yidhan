import Foundation
import Testing
@testable import YidhanCore

/// Checklists (178-2). What each key, command and box tap stores is checked against the
/// web case by case in `EditorListCorpusTests` (the `checklist/` cases); these test where
/// the rules must not fire, undo, and the text form of a tick.
@Suite("Editor lists: checklists") struct EditorChecklistTests {
    static func item(_ text: String, checked: Bool = false, _ lists: String = "") -> String {
        NoteHTMLSerializer.taskItemOpen(checked: checked) + "<p>\(text)</p>\(lists)</div></li>"
    }

    static func checklist(_ items: String...) -> String { "<ul data-type=\"taskList\">\(items.joined())</ul>" }

    // MARK: Inside a ticked item

    /// `tickedAncestors` for kinds written in the text form ("tl 1/x", "tl 1/ul 2"), or "p".
    static func tickedAncestors(_ kinds: String...) -> [Int] {
        EditorBlockKind.tickedAncestors(kinds.map { $0 == "p" ? .paragraph : EditorBlockKind(attributeValue: $0)! })
    }

    @Test func everythingNestedInATickedItemIsInsideIt() {
        // A ticked item, a task item and a bullet item nested in it, two levels down, then
        // the next item of the outer list.
        #expect(Self.tickedAncestors("tl 1/x", "tl 1/tl 2", "tl 1/tl 2/ul 3", "tl 1/ul 4", "tl 1") == [0, 1, 1, 1, 0])
        // Ticked two levels up, with an unticked item in between.
        #expect(Self.tickedAncestors("tl 1/x", "tl 1/tl 2", "tl 1/tl 2/tl 3") == [0, 1, 1])
        // A ticked item nested in an unticked one: only its own children.
        #expect(Self.tickedAncestors("tl 1", "tl 1/tl 2/x", "tl 1/tl 2/tl 3", "tl 1/tl 4") == [0, 0, 1, 0])
    }

    /// A block inside an item (171-4) is inside the item: the item's own tick fades it,
    /// as the web fades all of `li[data-checked="true"] > div`.
    @Test func aBlockInsideATickedItemIsFadedByItsTick() {
        #expect(Self.tickedAncestors("tl 1/x", "tl 1/p", "tl 1/pre 2", "tl 1") == [0, 1, 1, 0])
        // Not by a ticked item it is not in: an earlier sibling, or one nested in it.
        #expect(Self.tickedAncestors("tl 1/x", "tl 1", "tl 1/p") == [0, 0, 0])
        #expect(Self.tickedAncestors("tl 1", "tl 1/tl 2/x", "tl 1/p") == [0, 0, 0])
        // Inside a ticked nested item: faded once for each ticked item it is in.
        #expect(Self.tickedAncestors("tl 1/x", "tl 1/tl 2/x", "tl 1/tl 2/p", "tl 1/p") == [0, 1, 2, 1])
    }

    @Test func aTickedItemInsideATickedItemCountsTwice() {
        // The web's opacity compounds: what sits in two ticked items is faded twice.
        #expect(Self.tickedAncestors("tl 1/x", "tl 1/tl 2/x", "tl 1/tl 2/tl 3", "tl 1/tl 2/tl 3/ul 4", "tl 1/tl 2") == [0, 1, 2, 2, 1])
    }

    @Test func tickedAncestorsDoesNotFireOutsideATickedItem() {
        // An item's own tick: its own box is not faded.
        #expect(Self.tickedAncestors("tl 1/x") == [0])
        // Nested in an unticked item beside a ticked one.
        #expect(Self.tickedAncestors("tl 1/x", "tl 1", "tl 1/tl 2") == [0, 0, 0])
        // Back out of a ticked item, then into a new unticked one.
        #expect(Self.tickedAncestors("tl 1/x", "tl 1/tl 2", "tl 1", "tl 1/tl 3") == [0, 1, 0, 0])
        // A paragraph ends the run; a ticked item before it fades nothing after it.
        #expect(Self.tickedAncestors("tl 1/x", "p", "tl 2", "tl 2/tl 3") == [0, 0, 0, 0])
        // Bullet and numbered lists have no ticks.
        #expect(Self.tickedAncestors("ul 1", "ul 1/ol 2", "p") == [0, 0, 0])
    }

    // MARK: Opening

    @Test func aChecklistOpensEditableAndRoundTripsByteForByte() throws {
        let html = Self.checklist(Self.item("a"), Self.item("b", checked: true, Self.checklist(Self.item("c", checked: true))), Self.item(""))
            + "<ul><li><p>d</p>\(Self.checklist(Self.item("e")))</li></ul><p></p>"
        guard case .editable(let document) = FidelityGate.check(html) else {
            Issue.record("not editable")
            return
        }
        #expect(NoteHTMLSerializer.serialize(document) == html)
        let driver = try EditorDriver(html)
        #expect(driver.saved == html)
        #expect(!driver.session.isChanged)
    }

    @Test func aTickIsPartOfTheKindAndSurvivesTheTextForm() throws {
        let kind = EditorBlockKind.taskItem(list: 3, checked: true)
        #expect(kind.attributeValue == "tl 3/x")
        #expect(EditorBlockKind(attributeValue: "tl 3/x") == kind)
        #expect(EditorBlockKind(attributeValue: "tl 3") == .taskItem(list: 3))
        // A tick is only ever read on a task item.
        #expect(EditorBlockKind(attributeValue: "ul 3/x") == nil)
        var lifted = EditorListPath([EditorListLevel(kind: .bullet, number: 1)], checked: true)
        #expect(EditorBlockKind.listItem(lifted).attributeValue == "ul 1", "a bullet item never writes a tick")
        lifted.checked = false
        #expect(EditorBlockKind.listItem(lifted).attributeValue == "ul 1")
    }

    // MARK: Ticking

    @Test func tickingChangesOnlyTheItemAndNotTheText() throws {
        let other = "<ol><li><p>x</p>\(Self.checklist(Self.item("y", checked: true)))</li></ol>"
        let html = "\(other)<p>q</p>\(Self.checklist(Self.item("a"), Self.item("b")))<p>r</p>\(other)<p></p>"
        let driver = try EditorDriver(html)
        let text = driver.engine.string as String
        driver.select(NSRange(location: 1, length: 3))
        #expect(driver.tick(4))
        #expect(driver.engine.string as String == text, "a tick changes no character")
        #expect(driver.selection == NSRange(location: 1, length: 3), "a tick leaves the selection")
        #expect(driver.saved == "\(other)<p>q</p>\(Self.checklist(Self.item("a"), Self.item("b", checked: true)))<p>r</p>\(other)<p></p>")
    }

    @Test func aTickIsOneUndoStep() throws {
        let html = Self.checklist(Self.item("a"), Self.item("b", checked: true)) + "<p></p>"
        let driver = try EditorDriver(html)
        let before = driver.engine.snapshot()
        driver.tick(0)
        #expect(driver.session.isChanged)
        driver.engine.restore(before)
        driver.session.contentDidChange()
        #expect(!driver.session.isChanged)
        #expect(driver.saved == html)
    }

    @Test func aTickOnTheLastParagraphKeepsItsKind() throws {
        let html = Self.checklist(Self.item("a"), Self.item(""))
        let driver = try EditorDriver(html)
        driver.tick(1)
        #expect(driver.engine.lastBlock.isChecked)
        #expect(driver.saved == Self.checklist(Self.item("a"), Self.item("", checked: true)) + "<p></p>")
    }

    @Test(arguments: [
        "<p>a</p><p></p>",
        "<h2>a</h2><p></p>",
        "<ul><li><p>a</p></li></ul><p></p>",
        "<ol><li><p>a</p>\(checklist(item("b")))</li></ol><p></p>",
    ])
    func aTickOutsideATaskItemChangesNothing(html: String) throws {
        let driver = try EditorDriver(html)
        #expect(!driver.tick(0))
        #expect(!driver.session.isChanged)
        #expect(driver.saved == NoteHTMLSerializer.serializeForSave(try #require(model(html))))
    }

    @Test func aTickNeverMakesAReadOnlyNoteEditable() throws {
        // A note with a checklist and a link the web would not write stays read-only, so
        // it never reaches an editor session, and nothing can tick it there.
        let html = Self.checklist(Self.item("a")) + "<p><a target=\"_blank\" rel=\"noopener noreferrer\" href=\"javascript:alert(1)\">l</a></p>"
        #expect(FidelityGate.check(html) == .readOnly(.link))
        guard case .readOnly = FidelityGate.open(html) else {
            Issue.record("opened editable")
            return
        }
    }

    // MARK: A tick through structural edits

    @Test func aTickStaysWithItsItemThroughTabAndShiftTab() throws {
        let driver = try EditorDriver(Self.checklist(Self.item("a"), Self.item("b", checked: true)) + "<p></p>")
        driver.at(driver.offset([1, 0]))
        driver.press(.tab)
        #expect(driver.saved == Self.checklist(Self.item("a", Self.checklist(Self.item("b", checked: true)))) + "<p></p>")
        driver.press(.shiftTab)
        #expect(driver.saved == Self.checklist(Self.item("a"), Self.item("b", checked: true)) + "<p></p>")
    }

    @Test func aTickDoesNotComeBackWhenAListBecomesAChecklistAgain() throws {
        let driver = try EditorDriver(Self.checklist(Self.item("a", checked: true)) + "<p></p>")
        driver.at(0)
        driver.command("bulletList")
        #expect(driver.saved == "<ul><li><p>a</p></li></ul><p></p>")
        driver.command("taskList")
        #expect(driver.saved == Self.checklist(Self.item("a")) + "<p></p>")
    }

    @Test func aTickedItemLiftedOutOfItsChecklistIsSavedWithoutATick() throws {
        // Shift-Tab in a ticked item nested in a bullet item makes it a second paragraph
        // of the bullet item, as the web does (171-4); its tick goes.
        let driver = try EditorDriver("<ul><li><p>a</p>\(Self.checklist(Self.item("b", checked: true)))</li></ul><p></p>")
        driver.at(driver.offset([1, 0]))
        driver.press(.shiftTab)
        #expect(driver.saved == "<ul><li><p>a</p><p>b</p></li></ul><p></p>")
        driver.press(.shiftTab)
        #expect(driver.saved == "<p>a</p><p>b</p><p></p>")
    }

    // MARK: A list command acts on the list the selection starts in

    /// Codex's finding on PR 376: ticked A holding bullets B and C, then ticked D. A
    /// selection from B to D is in the checklist too, but Tiptap's `toggleList` acts on
    /// the bullet list it starts in, so A and D keep their kind and their tick.
    @Test func aListCommandFromANestedListLeavesTheOuterChecklistAlone() throws {
        let html = Self.checklist(Self.item("a", checked: true, "<ul><li><p>b</p></li><li><p>c</p></li></ul>"), Self.item("d", checked: true)) + "<p></p>"
        let driver = try EditorDriver(html)
        let selection = NSRange(location: driver.offset([1, 0]), length: driver.offset([3, 1]) - driver.offset([1, 0]))

        // Bullet list on a bullet list lifts, but no bullet list holds both ends.
        #expect(!driver.engine.toggleList(.bullet, for: selection))
        driver.session.contentDidChange()
        #expect(driver.saved == html)
        #expect(!driver.session.isChanged)

        // Numbered list changes only the bullet list.
        #expect(driver.engine.toggleList(.ordered, for: selection))
        driver.session.contentDidChange()
        #expect(driver.saved == Self.checklist(Self.item("a", checked: true, "<ol><li><p>b</p></li><li><p>c</p></li></ol>"), Self.item("d", checked: true)) + "<p></p>")

        // Checklist converts only the nested list; A and D keep their ticks.
        let again = try EditorDriver(html)
        #expect(again.engine.toggleList(.task, for: selection))
        again.session.contentDidChange()
        #expect(again.saved == Self.checklist(Self.item("a", checked: true, Self.checklist(Self.item("b"), Self.item("c"))), Self.item("d", checked: true)) + "<p></p>")
    }

    // MARK: Note start

    @Test func aChecklistAsTheFirstBlockTicksAndLifts() throws {
        let driver = try EditorDriver(Self.checklist(Self.item("a"), Self.item("b")) + "<p></p>")
        driver.at(0)
        driver.tick(0)
        #expect(driver.saved == Self.checklist(Self.item("a", checked: true), Self.item("b")) + "<p></p>")
        #expect(driver.engine.press(.tab, at: NSRange(location: 0, length: 0)) == .unchanged, "the first item cannot nest")
        driver.press(.deleteBackward)
        #expect(driver.saved == "<p>a</p>" + Self.checklist(Self.item("b")) + "<p></p>")
    }

    @Test func aTaskSublistFirstInTheFirstItemAtNoteStart() throws {
        let html = Self.checklist(Self.item("", Self.checklist(Self.item("b", checked: true)))) + "<p></p>"
        let driver = try EditorDriver(html)
        #expect(driver.saved == html)
        driver.at(driver.offset([1, 0]))
        driver.press(.shiftTab)
        #expect(driver.saved == Self.checklist(Self.item(""), Self.item("b", checked: true)) + "<p></p>")
        driver.at(0)
        driver.command("bulletList")
        #expect(driver.saved == "<ul><li><p></p></li><li><p>b</p></li></ul><p></p>")
    }

    @Test func backspaceInABulletItemAtNoteStartDoesNotJoinAnything() throws {
        let driver = try EditorDriver("<ul><li><p>a</p></li></ul>" + Self.checklist(Self.item("b")) + "<p></p>")
        driver.at(0)
        driver.press(.deleteBackward)
        #expect(driver.saved == "<p>a</p>" + Self.checklist(Self.item("b")) + "<p></p>")
    }

    @Test func theChecklistButtonAtNoteStartJoinsOnlyTheListAfter() throws {
        let driver = try EditorDriver("<ul><li><p>a</p><ul><li><p>b</p></li></ul><ol><li><p>c</p></li></ol></li></ul>" + Self.checklist(Self.item("d", checked: true)) + "<p></p>")
        driver.at(0)
        driver.command("taskList")
        #expect(driver.saved == Self.checklist(Self.item("a", Self.checklist(Self.item("b")) + Self.checklist(Self.item("c"))), Self.item("d", checked: true)) + "<p></p>")
    }

    // MARK: Return

    @Test func returnInATickedEmptyItemWithChildrenSplitsAndTheNewItemIsUnticked() throws {
        let driver = try EditorDriver(Self.checklist(Self.item("", checked: true, Self.checklist(Self.item("b")))) + "<p></p>")
        driver.at(0)
        driver.press(.returnKey)
        #expect(driver.saved == Self.checklist(Self.item(""), Self.item("", checked: true, Self.checklist(Self.item("b")))) + "<p></p>")
    }

    private func model(_ html: String) -> EditableDocument? {
        if case .editable(let document) = FidelityGate.check(html) { return document }
        return nil
    }
}
