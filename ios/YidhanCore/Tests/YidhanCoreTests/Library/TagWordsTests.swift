import Foundation
import Testing
@testable import YidhanCore

// Tags are words, not chips (DESIGN.md, Tags; DECISIONS.md, 2026-11-26). The app target's
// tag views have no fill, border or capsule. The web checks its buttons the same way, by
// reading the source (src/test/buttonShape.test.ts). This fails if the pills come back.

@Suite("Tags are words")
struct TagWordsTests {
    private static let app = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Yidhan")

    /// The source of one top-level `struct`, up to the `}` that closes it at column 0.
    private func structSource(_ name: String, in file: String) throws -> String {
        let text = try String(contentsOf: Self.app.appending(path: file), encoding: .utf8)
        let start = try #require(text.range(of: "struct \(name):"))
        let end = try #require(text.range(of: "\n}\n", range: start.upperBound..<text.endIndex))
        return String(text[start.lowerBound..<end.upperBound])
    }

    @Test(arguments: ["TagFilterBar", "NoteTagLine"])
    func aTagViewHasNoChipShape(_ name: String) throws {
        let source = try structSource(name, in: "Library/NoteActionViews.swift")
        for word in ["Capsule", "RoundedRectangle", "strokeBorder", ".border(", ".background(Theme.accent", "Theme.onAccent"] {
            #expect(!source.contains(word), "\(name) uses \(word)")
        }
    }

    @Test func onlyTheActiveFilterTakesTheAccent() throws {
        let source = try structSource("TagFilterBar", in: "Library/NoteActionViews.swift")
        #expect(source.contains("selected ? Theme.accentText : Theme.textSecondary"))
    }

    /// Before a new note's first save the line is only its height: no action, and hidden
    /// from touch and VoiceOver. A read-only or locked note has neither.
    @Test func theEmptySpaceOfTheTagLineCannotBeUsed() throws {
        let screen = try structSource("SyncedNoteView", in: "Library/SyncedNotes.swift")
        #expect(screen.contains("case .emptySpace: NoteTagLine(tags: [], onTap: {}).hidden()"))
        #expect(screen.contains("NoteScreen(model: model) { if editable { tagLine } }"))
        #expect(screen.contains("if !notes.removedElsewhere(noteId) {\n            switch notes.actions.tagLine(noteId: noteId)"))
    }

    /// Where the rule must not fire: a capsule elsewhere in the app (the passphrase
    /// strength bars) is not a tag, and the struct reader finds the right struct.
    @Test func theReaderDoesNotReachPastItsStruct() throws {
        let bar = try structSource("TagFilterBar", in: "Library/NoteActionViews.swift")
        #expect(!bar.contains("struct NoteRowActions"))
        let setup = try String(contentsOf: Self.app.appending(path: "Session/SetupScreens.swift"), encoding: .utf8)
        #expect(setup.contains("Capsule()"))
    }
}

@Suite("Tags on a card")
struct CardTagLineTests {
    private func tags(_ names: String...) -> [LibraryTag] {
        names.enumerated().map { LibraryTag(id: "t\($0.offset)", name: $0.element) }
    }

    @Test func twoNamesThenTheRestAsACount() {
        #expect(TagCopy.cardLine(tags()) == "")
        #expect(TagCopy.cardLine(tags("Journal")) == "Journal")
        #expect(TagCopy.cardLine(tags("Journal", "Work")) == "Journal · Work")
        #expect(TagCopy.cardLine(tags("Journal", "Work", "Home")) == "Journal · Work +1")
        #expect(TagCopy.cardLine(tags("a", "b", "c", "d", "e")) == "a · b +3")
    }

    /// Names show as the user typed them: no case change, nothing read as markup.
    @Test func namesAreShownAsTyped() {
        #expect(TagCopy.cardLine(tags("iOS", "<b>x</b>")) == "iOS · <b>x</b>")
    }
}
