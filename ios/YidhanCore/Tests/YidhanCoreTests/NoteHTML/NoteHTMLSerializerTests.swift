import Testing
@testable import YidhanCore

// The serializer and the rules for what iOS saves. Every input is synthetic.

private func save(_ blocks: [EditableBlock]) -> String {
    NoteHTMLSerializer.serializeForSave(EditableDocument(blocks: blocks))
}

private func savedParagraph(_ content: [EditableInline]) -> String {
    save([.paragraph(content)])
}

@Suite struct NoteHTMLSerializerTests {
    @Test func writesMarksInSchemaOrderWhateverTheSetWasBuiltFrom() {
        let both: EditableMarks = [.italic, .bold]
        let document = EditableDocument(blocks: [.paragraph([.text("x", both)])])
        #expect(NoteHTMLSerializer.serialize(document) == "<p><strong><em>x</em></strong></p>")
    }

    @Test func keepsAMarkOpenAcrossNeighboursThatShareIt() {
        let document = EditableDocument(blocks: [.paragraph([
            .text("a", .bold), .text("b", [.bold, .italic]), .text("c", .italic), .text("d", []),
        ])])
        #expect(NoteHTMLSerializer.serialize(document) == "<p><strong>a<em>b</em></strong><em>c</em>d</p>")
    }

    @Test func joinsSplitRunsAndDropsEmptyText() {
        let document = EditableDocument(blocks: [.paragraph([
            .text("a", .bold), .text("", .italic), .text("b", .bold), .text("", []),
        ])])
        #expect(NoteHTMLSerializer.serialize(document) == "<p><strong>ab</strong></p>")
    }

    @Test func escapesOnlyAmpersandAnglesAndNoBreakSpace() {
        let document = EditableDocument(blocks: [.paragraph([.text("& < > \u{A0} \" ' © é", [])])])
        #expect(NoteHTMLSerializer.serialize(document) == "<p>&amp; &lt; &gt; &nbsp; \" ' © é</p>")
    }

    @Test func writesBreakWithoutSlashAndListItemsInParagraphs() {
        let document = EditableDocument(blocks: [
            .bulletList([EditableListItem(content: [.text("a", []), .hardBreak([]), .text("b", [])])]),
            .orderedList([EditableListItem(content: [])]),
        ])
        #expect(NoteHTMLSerializer.serialize(document) == "<ul><li><p>a<br>b</p></li></ul><ol><li><p></p></li></ol>")
    }
}

@Suite struct SaveRulesTests {
    // TrailingNode

    @Test(arguments: [
        ([EditableBlock.heading(.one, [.text("h", [])])], "<h1>h</h1><p></p>"),
        ([.bulletList([EditableListItem(content: [.text("a", [])])])], "<ul><li><p>a</p></li></ul><p></p>"),
        ([.orderedList([EditableListItem(content: [])])], "<ol><li><p></p></li></ol><p></p>"),
        ([], "<p></p>"),
    ])
    func everySaveEndsInAParagraph(blocks: [EditableBlock], expected: String) {
        #expect(save(blocks) == expected)
    }

    @Test func aDocumentThatAlreadyEndsInAParagraphGetsNoSecondOne() {
        #expect(save([.heading(.two, [.text("h", [])]), .paragraph([])]) == "<h2>h</h2><p></p>")
        #expect(save([.paragraph([.text("a", [])])]) == "<p>a</p>")
    }

    @Test func saveOnAnUneditedNoteEndingInAParagraphChangesNothing() throws {
        let html = "<h1>T</h1><p><strong>a</strong> <em>b</em><br>c&nbsp;d</p><ul><li><p>x</p></li></ul><p></p>"
        guard case .editable(let document) = FidelityGate.check(html) else {
            Issue.record("not editable")
            return
        }
        #expect(NoteHTMLSerializer.serializeForSave(document).utf8.elementsEqual(html.utf8))
        #expect(document.applyingSaveRules() == document)
    }

    // Spaces

    @Test(arguments: [
        ("a b", "<p>a b</p>"),
        ("a  b", "<p>a &nbsp;b</p>"),
        ("a   b", "<p>a &nbsp; b</p>"),
        (" a", "<p>&nbsp;a</p>"),
        ("a ", "<p>a&nbsp;</p>"),
        ("a  ", "<p>a &nbsp;</p>"),
        (" ", "<p>&nbsp;</p>"),
        ("  ", "<p>&nbsp;&nbsp;</p>"),
        ("a\tb", "<p>a b</p>"),
        ("a\nb", "<p>a b</p>"),
        ("a\r\nb", "<p>a &nbsp;b</p>"),
        ("a\u{2028}b", "<p>a b</p>"),
        ("a\u{A0} b", "<p>a&nbsp; b</p>"),
    ])
    func spacesAreWrittenSoTheWebKeepsThem(text: String, expected: String) {
        #expect(savedParagraph([.text(text, [])]) == expected)
    }

    @Test func spaceRulesCrossMarkBoundaries() {
        #expect(savedParagraph([.text("a ", .bold), .text(" b", [])]) == "<p><strong>a </strong>&nbsp;b</p>")
        #expect(savedParagraph([.text(" a", .bold)]) == "<p><strong>&nbsp;a</strong></p>")
        #expect(savedParagraph([.text("a", []), .text(" ", .italic)]) == "<p>a<em>&nbsp;</em></p>")
    }

    @Test func spaceRulesAroundHardBreaks() {
        // ProseMirror keeps a space before a break, and drops one after it.
        #expect(savedParagraph([.text("a ", []), .hardBreak([]), .text(" b", [])]) == "<p>a <br>&nbsp;b</p>")
        #expect(savedParagraph([.text("a", []), .hardBreak([]), .text(" ", [])]) == "<p>a<br>&nbsp;</p>")
        // A block that ends in a break keeps the space before it.
        #expect(savedParagraph([.text("a ", []), .hardBreak([])]) == "<p>a <br></p>")
    }

    @Test func spaceRulesApplyInHeadingsAndListItems() {
        #expect(save([.heading(.three, [.text(" h ", [])]), .paragraph([])]) == "<h3>&nbsp;h&nbsp;</h3><p></p>")
        #expect(save([.bulletList([EditableListItem(content: [.text("a  b", [])])]), .paragraph([])]) == "<ul><li><p>a &nbsp;b</p></li></ul><p></p>")
    }

    @Test func saveRulesAreIdempotent() {
        let document = EditableDocument(blocks: [
            .heading(.one, [.text("  a  ", .bold), .hardBreak(.bold), .text(" b\t", [])]),
            .bulletList([EditableListItem(content: [.text(" x ", .italic)])]),
        ])
        let once = document.applyingSaveRules()
        #expect(once.applyingSaveRules() == once)
        #expect(NoteHTMLSerializer.serializeForSave(once) == NoteHTMLSerializer.serialize(once))
    }

    @Test func aSavedDocumentOpensEditableAndUnchanged() throws {
        let document = EditableDocument(blocks: [
            .paragraph([.text("  lead and  double  ", .italic), .hardBreak([]), .text(" after", .bold)]),
            .heading(.two, [.text("end", [])]),
        ])
        let saved = NoteHTMLSerializer.serializeForSave(document)
        guard case .editable(let reopened) = FidelityGate.check(saved) else {
            Issue.record("a document iOS saved does not open editable: \(saved)")
            return
        }
        #expect(NoteHTMLSerializer.serialize(reopened).utf8.elementsEqual(saved.utf8))
        #expect(reopened == document.applyingSaveRules())
    }
}
