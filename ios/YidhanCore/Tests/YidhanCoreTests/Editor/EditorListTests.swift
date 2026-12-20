import Foundation
import Testing
@testable import YidhanCore

/// List editing (167-4). The web's result for each key and command is checked case by
/// case in `EditorListCorpusTests`; these test where the rules must not fire, the
/// shape every edit leaves, undo, and a long list.
@Suite("Editor lists: where they must not fire") struct EditorListShouldNotFireTests {
    // MARK: Keys outside lists do what they did

    @Test func returnInAParagraphAndAHeadingStillSplits() throws {
        let driver = try EditorDriver("<h2>TitleTwo</h2><p>abcd</p>")
        driver.at(5)
        driver.press(.returnKey)
        driver.at(driver.offset([2, 2]))
        driver.press(.returnKey)
        #expect(driver.saved == "<h2>Title</h2><h2>Two</h2><p>ab</p><p>cd</p>")
    }

    @Test func backspaceInsideAnItemIsAnOrdinaryDelete() throws {
        let driver = try EditorDriver("<ul><li><p>abc</p></li><li><p>d</p></li></ul><p></p>")
        driver.at(2)
        #expect(driver.engine.press(.deleteBackward, at: NSRange(location: 2, length: 0)) == .system)
        driver.press(.deleteBackward)
        #expect(driver.saved == "<ul><li><p>ac</p></li><li><p>d</p></li></ul><p></p>")
    }

    @Test func backspaceInsideAParagraphAfterAListLeavesTheListAlone() throws {
        let driver = try EditorDriver("<ul><li><p>a</p></li></ul><p>bc</p>")
        driver.at(driver.offset([1, 1]))
        #expect(driver.engine.press(.deleteBackward, at: driver.selection) == .system)
        driver.press(.deleteBackward)
        #expect(driver.saved == "<ul><li><p>a</p></li></ul><p>c</p>")
    }

    @Test func backspaceAtTheStartOfASecondParagraphAfterAListJoinsOnlyTheParagraphs() throws {
        let driver = try EditorDriver("<ul><li><p>a</p></li></ul><p>b</p><p>c</p>")
        driver.at(driver.offset([2, 0]))
        driver.press(.deleteBackward)
        #expect(driver.saved == "<ul><li><p>a</p></li></ul><p>bc</p>")
    }

    @Test func backspaceAtTheStartOfTheNoteInAParagraphDoesNothing() throws {
        let driver = try EditorDriver("<p>a</p><ul><li><p>b</p></li></ul><p></p>")
        #expect(driver.engine.press(.deleteBackward, at: NSRange(location: 0, length: 0)) == .system)
        #expect(!driver.session.isChanged)
    }

    @Test func deleteAtTheEndOfTheNoteDoesNothing() throws {
        let driver = try EditorDriver("<ul><li><p>a</p></li></ul>")
        driver.at(1)
        #expect(driver.engine.press(.deleteForward, at: driver.selection) == .system)
        driver.press(.deleteForward)
        #expect(!driver.session.isChanged)
    }

    // MARK: Tab and Shift-Tab

    @Test(arguments: ["<p>ab</p>", "<h2>ab</h2>", "<p>a</p><h1>b</h1><p>c</p>"])
    func tabOutsideAListNeverChangesTheNote(html: String) throws {
        let driver = try EditorDriver(html)
        for location in 0...driver.engine.string.length {
            #expect(driver.engine.press(.tab, at: NSRange(location: location, length: 0)) == .unchanged)
        }
        #expect(driver.engine.press(.tab, at: NSRange(location: 0, length: driver.engine.string.length)) == .unchanged)
        #expect(!driver.session.isChanged)
    }

    /// The first item of a list has no item before it to go into, at any depth. Nor does
    /// a selection that starts in one.
    @Test(arguments: [
        ("<ul><li><p>a</p></li><li><p>b</p></li></ul><p></p>", [0]),
        ("<ol><li><p>a</p></li><li><p>b</p></li></ol><p></p>", [0]),
        ("<ul><li><p>a</p><ol><li><p>b</p></li><li><p>c</p></li></ol></li></ul><p></p>", [0, 1]),
    ])
    func tabInAFirstItemNeverChangesTheNote(html: String, firstItems: [Int]) throws {
        let driver = try EditorDriver(html)
        for first in firstItems {
            for offset in 0...1 {
                #expect(driver.engine.press(.tab, at: NSRange(location: driver.offset([first, offset]), length: 0)) == .unchanged)
            }
        }
        #expect(driver.engine.press(.tab, at: NSRange(location: 0, length: driver.engine.string.length)) == .unchanged)
        #expect(!driver.session.isChanged)
    }

    /// A selection from a paragraph into a list, or across two top-level lists, is in no
    /// one list, so Tab does nothing, as `sinkListItem` finds no range.
    @Test(arguments: [
        "<p>q</p><ul><li><p>a</p></li><li><p>b</p></li></ul><p></p>",
        "<ul><li><p>a</p></li><li><p>b</p></li></ul><ol><li><p>c</p></li><li><p>d</p></li></ol><p></p>",
    ])
    func tabOverASelectionInNoOneListChangesNothing(html: String) throws {
        let driver = try EditorDriver(html)
        let paragraphs = EditorText.paragraphs(in: driver.engine.string)
        let range = NSRange(location: 0, length: NSMaxRange(paragraphs[paragraphs.count - 2].content))
        #expect(driver.engine.press(.tab, at: range) == .unchanged)
        #expect(!driver.session.isChanged)
    }

    @Test func shiftTabInAParagraphOrHeadingDoesNothing() throws {
        let driver = try EditorDriver("<h1>t</h1><p>b</p><ul><li><p>c</p></li></ul><p></p>")
        #expect(driver.engine.press(.shiftTab, at: NSRange(location: 0, length: 3)) == .unchanged)
        #expect(!driver.session.isChanged)
    }

    @Test func shiftTabLiftsOnlyTheSelectedItems() throws {
        let driver = try EditorDriver("<p>x</p><ol><li><p>a</p></li><li><p>b</p></li><li><p>c</p></li></ol><p></p>")
        driver.select(NSRange(location: 0, length: driver.offset([2, 1])))
        driver.press(.shiftTab)
        #expect(driver.saved == "<p>x</p><p>a</p><p>b</p><ol><li><p>c</p></li></ol><p></p>")
    }

    // MARK: Commands change only the selected blocks

    @Test func aListCommandInAHeadingChangesOnlyThatHeading() throws {
        let driver = try EditorDriver("<p>a</p><h2>b</h2><p>c</p><ol><li><p>d</p></li></ol><p></p>")
        driver.at(driver.offset([1, 1]))
        driver.command("bulletList")
        #expect(driver.saved == "<p>a</p><ul><li><p>b</p></li></ul><p>c</p><ol><li><p>d</p></li></ol><p></p>")
    }

    @Test func aHeadingCommandOverAnItemAndAParagraphChangesOnlyTheParagraph() throws {
        let driver = try EditorDriver("<ul><li><p>a</p></li></ul><p>b</p>")
        driver.select(NSRange(location: 0, length: driver.engine.string.length))
        driver.command("heading2")
        #expect(driver.saved == "<ul><li><p>a</p></li></ul><h2>b</h2><p></p>")
    }

    @Test func aListCommandOverASelectionEndingAfterANewlineLeavesTheNextBlockAlone() throws {
        let driver = try EditorDriver("<p>ab</p><p>cd</p>")
        // A triple tap on "ab" selects it with its newline.
        driver.select(NSRange(location: 0, length: 3))
        driver.command("orderedList")
        #expect(driver.saved == "<ol><li><p>ab</p></li></ol><p>cd</p>")
    }

    @Test func aListCommandFarAwayLeavesOtherListsByteForByte() throws {
        let lists = "<ul><li><p>one</p></li><li><p><strong>two</strong><br>more</p></li><li><p></p></li></ul><ol><li><p>first</p></li></ol><ul><li><p>adjacent</p></li></ul>"
        let driver = try EditorDriver("\(lists)<p>far</p><p>away</p>")
        driver.at(driver.offset([6, 1]))
        driver.command("orderedList")
        #expect(driver.saved == "\(lists)<p>far</p><ol><li><p>away</p></li></ol><p></p>")
    }

    // MARK: Marks and breaks

    @Test func returnKeepsEachHalfsOwnMarksAndTheNewlineCarriesNone() throws {
        let driver = try EditorDriver("<ul><li><p><strong>ab</strong>cd</p></li></ul><p></p>")
        driver.at(2)
        driver.press(.returnKey)
        #expect(driver.saved == "<ul><li><p><strong>ab</strong></p></li><li><p>cd</p></li></ul><p></p>")
        #expect(driver.engine.storage.attribute(.yidhanMarks, at: 2, effectiveRange: nil) == nil)
        // Once the caret has moved away and back, typing at the new item's start takes
        // that item's own (plain) text, not the bold of the item above.
        driver.at(0)
        driver.at(3)
        driver.type("x")
        #expect(driver.saved == "<ul><li><p><strong>ab</strong></p></li><li><p>xcd</p></li></ul><p></p>")
    }

    @Test func aHardBreakInAnItemStaysInThatItem() throws {
        let driver = try EditorDriver("<ol><li><p>ab</p></li><li><p>c</p></li></ol><p></p>")
        driver.engine.insertHardBreak(replacing: NSRange(location: 1, length: 0))
        driver.session.contentDidChange()
        #expect(driver.saved == "<ol><li><p>a<br>b</p></li><li><p>c</p></li></ol><p></p>")
        // Backspace right after it removes the break and nothing else.
        driver.at(2)
        driver.press(.deleteBackward)
        #expect(driver.saved == "<ol><li><p>ab</p></li><li><p>c</p></li></ol><p></p>")
    }

    // MARK: Marked text

    @Test func markedTextInAnEmptyItemIsNotPartOfTheNoteButTheItemStays() throws {
        let driver = try EditorDriver("<ul><li><p>a</p></li><li><p></p></li></ul><p></p>")
        // An input method composes in the empty item.
        EditorKit.type("\u{304B}", at: 2, in: driver.session)
        driver.session.markedRange = NSRange(location: 2, length: 1)
        #expect(!driver.session.isChanged)
        // Committed: one item with the text. Return now splits, it does not leave.
        driver.session.markedRange = nil
        driver.at(3)
        driver.press(.returnKey)
        #expect(driver.saved == "<ul><li><p>a</p></li><li><p>\u{304B}</p></li><li><p></p></li></ul><p></p>")
    }

    // MARK: Unchanged notes stay unchanged

    @Test(arguments: WebNoteCorpus.loaded.cases.filter { $0.source == "edit" })
    func everyListEditInputOpensUnchanged(entry: WebNoteCorpus.Case) throws {
        let driver = try EditorDriver(entry.stored)
        #expect(!driver.session.isChanged)
        #expect(driver.session.takeSave() == nil)
    }

    @Test func aCommandUndoneByItsOppositeReadsUnchanged() throws {
        let html = "<ul><li><p>a</p></li><li><p>b</p></li></ul><p></p>"
        let driver = try EditorDriver(html)
        driver.at(2)
        driver.command("orderedList")
        #expect(driver.session.isChanged)
        driver.command("bulletList")
        #expect(!driver.session.isChanged)
    }
}

@Suite("Editor lists: undo") struct EditorListUndoTests {
    /// The app's undo is a snapshot taken before the edit and restored after it.
    @Test func undoAfterReturnInAnEmptyItemRestoresTheItemAndTheListByteForByte() throws {
        let html = "<ol><li><p>a</p></li><li><p></p></li><li><p>c</p></li></ol><p></p>"
        let driver = try EditorDriver(html)
        let before = driver.engine.snapshot()
        driver.at(2)
        driver.press(.returnKey)
        #expect(driver.saved == "<ol><li><p>a</p></li></ol><p></p><ol><li><p>c</p></li></ol><p></p>")
        driver.engine.restore(before)
        driver.session.contentDidChange()
        #expect(driver.engine.storage.isEqual(to: before.text))
        #expect(EditorKit.html(driver.session) == html)
        #expect(!driver.session.isChanged)
    }

    @Test(arguments: [EditorKey.returnKey, .deleteBackward, .deleteForward, .shiftTab])
    func everyListKeyUndoesInOneRestore(key: EditorKey) throws {
        let html = "<p>x</p><ul><li><p>ab</p></li><li><p></p></li><li><p>cd</p></li></ul><p>y</p>"
        for location in 0...EditorDriver(try EditorKit.session(html)).engine.string.length {
            let driver = try EditorDriver(html)
            let before = driver.engine.snapshot()
            driver.at(location)
            driver.press(key)
            driver.engine.restore(before)
            driver.session.contentDidChange()
            #expect(EditorKit.html(driver.session) == html, "\(key) at \(location)")
        }
    }

    @Test(arguments: ["bulletList", "orderedList", "paragraph", "heading1"])
    func everyCommandUndoesInOneRestore(command: String) throws {
        let html = "<h2>h</h2><ul><li><p>ab</p></li><li><p>cd</p></li></ul><ol><li><p>e</p></li></ol><p>y</p>"
        let length = try EditorDriver(html).engine.string.length
        for start in stride(from: 0, through: length, by: 2) {
            for end in stride(from: start, through: length, by: 3) {
                let driver = try EditorDriver(html)
                let before = driver.engine.snapshot()
                driver.select(NSRange(location: start, length: end - start))
                driver.command(command)
                driver.engine.restore(before)
                driver.session.contentDidChange()
                #expect(EditorKit.html(driver.session) == html)
            }
        }
    }
}

@Suite("Editor lists: every edit stays in the subset") struct EditorListPropertyTests {
    /// SplitMix64, so a failure names a seed that reproduces it.
    struct Random {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ bound: Int) -> Int { bound <= 0 ? 0 : Int(next() % UInt64(bound)) }
    }

    static let documents: [String] = WebNoteCorpus.loaded.cases.compactMap { entry in
        guard entry.expect == "editable", entry.stored.count < 3_000 else { return nil }
        return entry.stored
    }

    /// Random keys, typing and commands over every editable corpus note. After every
    /// step: the save passes the fidelity gate and serializes back to its own bytes,
    /// reopening it saves the same bytes, the paragraphs are a tree, and each list number
    /// covers one unbroken stretch. The gate refuses an item with two paragraphs, a
    /// paragraph after a nested list, an empty `<ul>` or `<ol>`, and item text outside
    /// one `<p>`, so passing it rules all of those out. The corpus notes include nested
    /// lists (178), so Tab and Shift-Tab run at every depth.
    @Test func randomListEditsAlwaysSaveAnEditableNote() throws {
        #expect(Self.documents.count > 200)
        let keys: [EditorKey] = [.returnKey, .deleteBackward, .deleteForward, .tab, .shiftTab]
        let commands = ["bulletList", "orderedList", "taskList", "paragraph", "heading1", "heading3"]
        var steps = 0
        // The checks on a save depend only on its bytes, so each distinct save is checked
        // once. A caret move or a selection leaves the save as it was, and edits often
        // come back to an earlier one. Since 178-2 the corpus holds four times the text,
        // and checking every step's save again held a test thread for tens of seconds on
        // CI, starving the timing tests that ran beside it.
        var checkedSaves: Set<String> = []
        for (index, html) in Self.documents.enumerated() {
            var random = Random(state: UInt64(index) &* 7919 &+ 167_4)
            let driver = try EditorDriver(html)
            for step in 0..<40 {
                let length = driver.engine.string.length
                switch random.below(10) {
                case 0, 1:
                    driver.at(random.below(length + 1))
                case 2:
                    let start = random.below(length + 1)
                    driver.select(NSRange(location: start, length: random.below(length - start + 1)))
                case 3, 4, 5:
                    driver.press(keys[random.below(keys.count)])
                case 6:
                    driver.type(["a", " ", "\u{E9}", "\u{2028}"][random.below(4)])
                case 7, 8:
                    driver.command(commands[random.below(commands.count)])
                default:
                    if random.below(2) == 0 {
                        driver.engine.toggleMark(.bold, at: driver.selection)
                        driver.session.contentDidChange()
                    } else {
                        // A tap on a box, or beside one: only a task item ticks (178-2).
                        let paragraphs = EditorText.paragraphs(in: driver.engine.string)
                        driver.tick(random.below(paragraphs.count))
                    }
                }
                steps += 1
                try Self.checkShape(driver, context: "document \(index), step \(step)", checkedSaves: &checkedSaves)
            }
        }
        #expect(steps > 8_000)
    }

    static func checkShape(_ driver: EditorDriver, context: String, checkedSaves: inout Set<String>) throws {
        let saved = driver.saved
        if checkedSaves.insert(saved).inserted {
            guard case .editable(let document) = FidelityGate.check(saved) else {
                Issue.record("\(context): the save is not editable: \(saved)")
                throw CancellationError()
            }
            #expect(NoteHTMLSerializer.serialize(document) == saved, "\(context)")
            for block in document.blocks {
                switch block {
                case .bulletList(let items), .orderedList(let items), .taskList(let items): #expect(!items.isEmpty, "\(context)")
                case .paragraph, .heading, .blockquote, .codeBlock, .horizontalRule: break
                }
            }
            let reopened = try EditorDriver(saved)
            #expect(reopened.saved == saved, "\(context): reopening changed the save")
        }
        // The paragraphs are a tree: an item opens at most one level past the item before
        // it. And each list number is one unbroken stretch, so a later join can never
        // merge two lists.
        var seen: Set<EditorListLevel> = []
        var open: [EditorListLevel] = []
        for paragraph in EditorText.paragraphs(in: driver.engine.string) {
            let kind = driver.engine.blockKind(of: paragraph)
            // A block inside an item (171-4) belongs to an open item, and closes the lists
            // nested deeper.
            if let levels = kind.itemLevels {
                #expect(levels == Array(open.prefix(levels.count)), "\(context): a block in \(levels) hangs from nothing")
                open = levels
                continue
            }
            guard let path = kind.listPath else { open = []; continue }
            let parents = Array(path.levels.dropLast())
            #expect(parents == Array(open.prefix(parents.count)), "\(context): \(path) hangs from nothing")
            for level in path.levels where !open.contains(level) {
                #expect(!seen.contains(level), "\(context): list \(level) is split in two")
            }
            seen.formUnion(path.levels)
            open = path.levels
        }
        #expect(driver.engine.lastListNumber >= (seen.map(\.number).max() ?? 0), "\(context): a list number can be handed out twice")
    }
}

@Suite("Editor lists: a long list") struct EditorLongListTests {
    @Test func returnAndBackspaceInTheMiddleOfTwoThousandItemsAreQuick() throws {
        let items = (1...2_000).map { "<li><p>Item \($0)</p></li>" }.joined()
        let driver = try EditorDriver("<ol>\(items)</ol><p></p>")
        let middle = driver.offset([1_000, 4])
        driver.at(middle)
        let started = Date()
        driver.press(.returnKey)
        driver.press(.returnKey)
        driver.press(.deleteBackward)
        let elapsed = Date().timeIntervalSince(started)
        #expect(elapsed < 1, "took \(elapsed) s")
        let document = driver.session.document
        #expect(document.blocks.count == 4)
        #expect(driver.caretPoint == [1_002, 0])
    }
}
