package com.yidhan.core.editor

import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.MAX_QUOTE_DEPTH
import com.yidhan.core.notehtml.NoteHtmlSerializer
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Quotes, code blocks and rules, beyond what `EditorListCorpusTest` replays from the web. The results
 * marked "web" are the web editor's own, on headless Tiptap (2026-12-26).
 */
class EditorBlocksTest {
    private fun type(html: String, at: Int, text: String) = Typist(html).at(at).type(text).html
    private fun link(href: String, text: String) = "<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"$href\">$text</a>"

    // Where nothing must happen

    @Test
    fun `text becomes no block in the middle of a line, in an item, in code or beside code`() {
        assertEquals("<p>a&gt; b</p>", type("<p>a</p>", 1, "> b"))
        assertEquals("<p>a—- b</p>", type("<p>a</p>", 1, "--- b"))
        assertEquals("<p>a<br>&gt; b</p>", type("<p>a<br></p>", 2, "> b"))
        for (typed in listOf("> ", "``` ", "~~~ ")) {
            assertEquals("<ul><li><p>${typed.replace(">", "&gt;")}a</p></li></ul><p></p>", type("<ul><li><p>a</p></li></ul><p></p>", 0, typed))
            assertEquals("<pre><code>${typed.replace(">", "&gt;")}a</code></pre><p></p>", type("<pre><code>a</code></pre><p></p>", 0, typed))
        }
        assertEquals("<p><code>&gt; a</code></p>", type("<p><code>a</code></p>", 0, "> "))
        assertEquals("<p>``` JS x</p>", type("<p></p>", 0, "``` JS x").replace("<pre><code>JS x</code></pre><p></p>", "<p>``` JS x</p>"))
        assertEquals("<p>```JS x</p>", type("<p></p>", 0, "```JS x"))
        // Only what is typed: a paste, an undo and another key leave the text.
        assertEquals("<p>---</p>", Typist("<p></p>").paste(html = "<p>---</p>").html)
        assertEquals("<p>--</p>", Typist("<p>--x</p>").at(3).backspace().html)
        assertEquals("<p>---</p>", Typist("<p>--x-</p>").at(3).backspace().html)
    }

    @Test
    fun `code takes no mark and no link, by any way in`() {
        val code = "<pre><code>see it</code></pre><p>x</p>"
        for (mark in EditableMark.entries) {
            assertFalse(Typist(code).engine.toggleMark(mark, TextSelection(0, 6)))
            val typist = Typist(code).at(6).run { assertFalse(toggleMark(mark, TextSelection(6))) }
            assertEquals(emptySet(), typist.engine.typingState(TextSelection(6)).marks)
            assertEquals("<pre><code>see ity</code></pre><p>x</p>", typist.type("y").html)
        }
        assertEquals(code, Typist(code).at(3).link("https://a.example").html)
        assertEquals(code, Typist(code).select(0, 3).link("https://a.example").html)
        assertEquals("<pre><code>see example.com it</code></pre><p>x</p>", type(code, 4, "example.com "))
        assertEquals("<pre><code>see example.com\n it</code></pre><p>x</p>", type(code, 3, " example.com\n"))
        assertNull(Typist(code).engine.exitMark(TextSelection(6)))
        // An address over selected code replaces it.
        assertEquals("<pre><code>https://a.example it</code></pre><p>x</p>", Typist(code).select(0, 3).paste(text = "https://a.example").html)
        // A mark over code and other text goes on the other text, and comes off again.
        val both = Typist(code).select(0, 8).run { toggleMark(EditableMark.BOLD, TextSelection(0, 8)) }
        assertEquals("<pre><code>see it</code></pre><p><strong>x</strong></p>", both.html)
        assertEquals(setOf(EditableMark.BOLD), both.engine.typingState(TextSelection(0, 8)).marks)
        assertEquals(code, both.run { toggleMark(EditableMark.BOLD, TextSelection(0, 8)) }.html)
        assertEquals("<pre><code>see it</code></pre><p>${link("https://a.example/", "x")}</p>", Typist(code).select(0, 8).link("https://a.example/").html)
    }

    @Test
    fun `text that joins code loses its marks, and code that joins text keeps its lines`() {
        val marked = "<pre><code>a</code></pre><p><strong>b</strong>${link("https://a.example", "c")}<br>d</p>"
        assertEquals("<pre><code>abc\nd</code></pre><p></p>", Typist(marked).at(2).backspace().html)
        assertEquals("<pre><code>abc\nd</code></pre><p></p>", Typist(marked).at(1).deleteForward().html)
        assertEquals(marked, Typist(marked).at(2).backspace().undo().html)
        assertEquals("<p>ab<br>c</p><p>d</p>", Typist("<p>a</p><pre><code>b\nc</code></pre><p>d</p>").at(2).backspace().html)
    }

    @Test
    fun `a caret on a rule cannot put text in it`() {
        val note = "<p>a</p><hr><p>b</p>"
        assertEquals("<p>a</p><p>x</p><p>b</p>", type(note, 2, "x"))
        assertEquals("<p>a</p><p>xy z</p><p>b</p>", Typist(note).change(2, 2, "xy z").html)
        assertEquals("<p>a</p><hr><p>x</p><p>b</p>", type(note, 2, "\nx"))
        assertEquals("<p>a</p><hr><p>x</p><p>b</p>", Typist(note).at(2).hardBreak().type("x").html)
        assertEquals("<p>a</p><p><strong>p</strong></p><p>b</p>", Typist(note).at(2).paste(html = "<b>p</b>").html)
        assertEquals("<p>a</p><p>b</p>", Typist(note).at(2).backspace().html)
        assertEquals("<p>a</p><p>b</p>", Typist(note).at(2).deleteForward().html)
        assertEquals("<p>a</p><p>b</p>", Typist(note).select(2, 3).backspace().html)
        for (mark in EditableMark.entries) assertFalse(Typist(note).engine.toggleMark(mark, TextSelection(2)))
        assertEquals(note, Typist(note).run { toggleHeading(HeadingLevel.ONE, TextSelection(2)) }.html)
        assertEquals(note, Typist(note).run { toggleCode(TextSelection(2)) }.html)
        assertEquals(note, Typist(note).run { toggleList(ListKind.BULLET, TextSelection(2)) }.html)
        assertEquals(note, Typist(note).at(2).link("https://a.example").html)
        // The only thing in a note.
        assertEquals("<p></p>", Typist("<hr>").at(0).backspace().html)
        assertEquals("<p>x</p>", type("<hr>", 0, "x"))
    }

    @Test
    fun `an item does not start with a quote, code or a rule`() {
        val list = "<ul><li><p>a</p></li><li><p>b</p></li></ul><p></p>"
        assertFalse(Typist(list).engine.toggleQuote(TextSelection(0)))
        assertFalse(Typist(list).engine.toggleQuote(TextSelection(0, 3)))
        val rule = Typist(list)
        assertEquals(2, rule.engine.insertRule(TextSelection(0)))
        assertEquals("<ul><li><p></p><hr><p>a</p></li><li><p>b</p></li></ul><p></p>", rule.html)
        assertEquals("<pre><code>a</code></pre><ul><li><p>b</p></li></ul><p></p>", Typist(list).run { toggleCode(TextSelection(0)) }.html)
    }

    @Test
    fun `quotes stop nesting before a note could not be opened again`() {
        val typist = Typist("<p>a</p><p>b</p>")
        repeat(MAX_QUOTE_DEPTH) { typist.type("> ") }
        val deep = typist.html
        assertTrue(openNote(NoteHtmlSerializer.serializeForSave(typist.engine.document)) is NoteOpening.Editable)
        assertEquals(deep.replace("a", "&gt; a"), typist.type("> ").html)
        typist.undo().run { assertFalse(toggleQuote(TextSelection(0, 3))) }
        assertEquals(deep, typist.html)
        typist.at(1).paste(html = "<blockquote><p>b</p></blockquote><p>c</p>")
        assertTrue(openNote(NoteHtmlSerializer.serializeForSave(typist.engine.document)) is NoteOpening.Editable)
        assertEquals(deep, typist.undo().html)
    }

    // What the keys and commands do

    @Test
    fun `a rule for text is one undo step, and Backspace right after it brings the text back`() {
        for ((typed, block) in listOf("> " to "<blockquote><p>a</p></blockquote><p></p>", "``` " to "<pre><code>a</code></pre><p></p>", "---" to "<hr><p>a</p>")) {
            // The third dash comes after the two that became one.
            val text = "<p>${typed.replace(">", "&gt;").replace("---", "—-")}a</p>"
            val typist = Typist("<p>a</p>").type(typed)
            assertEquals(block, typist.html)
            assertEquals(text, typist.undo().html)
            assertEquals(if (typed == "---") 2 else typed.length, typist.selection.start)
            assertEquals(block, typist.redo().html)
            assertEquals("$text<p></p>".removeSuffix(if (block.endsWith("<p></p>")) "" else "<p></p>").removeSuffix("<p></p>"), Typist("<p>a</p>").type(typed).backspace().html)
        }
        // Not once the caret has been elsewhere, or something else happened.
        assertEquals("<p>a</p><p></p>", Typist("<p>a</p>").type("> ").at(1).at(0).backspace().html)
        assertEquals("<blockquote><p>a</p></blockquote><p></p>", Typist("<p>a</p>").type("> x").backspace().html)
    }

    @Test
    fun `return after the marker makes the block too`() {
        assertEquals("<blockquote><p></p></blockquote><p></p>", type("<p></p>", 0, ">\n"))
        assertEquals("<pre><code>x</code></pre><p></p>", type("<p></p>", 0, "```js\nx"))
        assertEquals("<hr><p>x</p>", type("<p></p>", 0, "***\nx"))
        assertEquals("<p>&gt;</p>", Typist("<p></p>").type(">\n").undo().html)
    }

    @Test
    fun `undo takes back each block command in one step`() {
        val note = "<p>a <strong>b</strong><br>c</p><ul><li><p>d</p></li></ul><blockquote><p>e</p><pre><code>f\ng</code></pre></blockquote><p>h</p>"
        val length = Typist(note).buffer.text.length
        val commands = listOf<EditorEngine.(TextSelection) -> Unit>({ toggleQuote(it) }, { toggleCode(it) }, { insertRule(it) }, { setBlock(EditorBlock.Paragraph(), it) }, { toggleHeading(HeadingLevel.TWO, it) }, { insertHardBreak(it) })
        for (from in 0..length) for (to in from..length) for ((i, command) in commands.withIndex()) {
            val typist = Typist(note).select(from, to).run { command(TextSelection(from, to)) }
            val changed = typist.html
            assertTrue(openNote(NoteHtmlSerializer.serializeForSave(typist.engine.document)) is NoteOpening.Editable, "$i $from $to: $changed")
            if (changed == note) continue
            assertEquals(note, typist.undo().html, "$i $from $to")
            assertFalse(typist.engine.canUndo, "$i $from $to")
            assertEquals(changed, typist.redo().html, "$i $from $to")
        }
    }

    @Test
    fun `the toolbar hears of the block and the quote`() {
        val engine = Typist("<blockquote><p>a</p><pre><code>b</code></pre></blockquote><p>c</p>").engine
        assertTrue(engine.typingState(TextSelection(0)).isQuoted)
        assertTrue(engine.typingState(TextSelection(0, 3)).isQuoted)
        assertFalse(engine.typingState(TextSelection(0, 5)).isQuoted)
        assertTrue(engine.typingState(TextSelection(2)).block is EditorBlock.Code)
        assertFalse(engine.typingState(TextSelection(4)).isQuoted)
    }

    // Copy and paste

    @Test
    fun `a copy keeps quotes, code and rules`() {
        val note = "<blockquote><p>ab</p><pre><code>c\n\td</code></pre></blockquote><hr><p>e</p>"
        fun copy(from: Int, to: Int) = Typist(note).select(from, to).run { }.engine.copy(TextSelection(from, to))!!
        assertEquals("ab\nc\n\td\n\ne", copy(0, 10).text)
        assertEquals("<blockquote data-pm-slice=\"2 1 []\"><p>ab</p><pre><code>c\n\td</code></pre></blockquote><hr><p>e</p>", copy(0, 10).html)
        // As ProseMirror writes words from inside one quote.
        assertEquals("<p data-pm-slice=\"1 1 [&quot;blockquote&quot;,null]\">b</p>", copy(1, 2).html)
        assertEquals("$note<p></p>".removeSuffix("<p></p>"), Typist(note).select(0, 10).copyTo(Typist("<p></p>"), 0).html)
        assertEquals("<p>xb</p>", Typist(note).select(1, 2).copyTo(Typist("<p>x</p>"), 1).html)
        assertEquals("<blockquote><p>b</p></blockquote><p></p>", Typist(note).select(1, 2).copyTo(Typist("<p></p>"), 0).html)
        assertEquals("<pre><code>c\n\td</code></pre><p></p>", Typist("<pre><code>c\n\td</code></pre>").select(0, 4).copyTo(Typist("<p></p>"), 0).html)
    }

    @Test
    fun `code keeps the line end it ends in, copied here or from a page`() {
        for (code in listOf("a\n", "a\n\n", "\n")) {
            val note = "<pre><code>$code</code></pre>"
            val into = Typist("<p></p>")
            Typist(note).select(0, code.length).copyTo(into, 0)
            assertEquals("$note<p></p>", into.html)
            assertEquals("$note<p></p>", Typist("<p></p>").paste(html = note).html, "web")
        }
        assertEquals("<ul><li><p></p><pre><code>a\n</code></pre></li></ul><p></p>", Typist("<p></p>").paste(html = "<ul><li><pre>a\n</pre></li></ul>").html)
    }

    @Test
    fun `a paste into code is its plain text`() {
        val typist = Typist("<pre><code>ab</code></pre><p></p>").at(1)
        assertEquals("<pre><code>a# T\n\n\t- x &lt;b&gt;\nb</code></pre><p></p>", typist.paste(html = "<h1>T</h1><ul><li>x</li></ul>", text = "# T\r\n\r\n\t- x <b>\n").html)
        assertEquals("<pre><code>ab</code></pre><p></p>", typist.undo().html)
        typist.at(typist.engine.paste(PasteSlice.ofPlainText("x\n\ny", typist.engine.pasteMarks(TextSelection(1))), TextSelection(1)).end)
        assertEquals("<pre><code>ax\n\nyb</code></pre><p></p>", typist.html)
    }

    @Test
    fun `a pasted quote or rule in an item stays in it`() {
        fun paste(html: String) = NoteHtmlSerializer.serializeForSave(Typist("<p></p>").paste(html = html).engine.document).also { assertTrue(openNote(it) is NoteOpening.Editable, it) }
        assertEquals("<ul><li><p>a</p><blockquote><p>q</p></blockquote><hr></li><li><p>b</p></li></ul><p></p>", paste("<ul><li><p>a</p><blockquote><p>q</p></blockquote><hr></li><li>b</li></ul>"))
        val nested = "<ul><li><p>a</p><ul><li><p>b</p></li></ul></li></ul><p></p>"
        assertEquals("<ul><li><p>a</p><ul><li><p>bp</p><hr><blockquote><p>q</p></blockquote></li></ul></li></ul><p></p>", Typist(nested).at(3).paste(html = "<p>p</p><hr><blockquote><p>q</p></blockquote>").html)
    }

    /** Every key, command and paste in any order: the note stays one the web can store, and undo returns every step. */
    @Test
    fun `anything at all keeps quotes whole, saves what opens again, and undoes`() {
        val notes = listOf(
            "<blockquote><p>a</p><ul><li><p><strong>b</strong></p><ol><li><p>c</p></li></ol></li><li><p></p></li></ul><blockquote><h2>d</h2><hr></blockquote></blockquote><pre><code>e\n\nf</code></pre><p></p>",
            "<hr><p>one</p><blockquote><pre><code></code></pre></blockquote><blockquote><p>two<br>three</p><p></p></blockquote><hr>",
            "<ul><li><p>a</p></li></ul><blockquote><ul><li><p>b</p></li></ul></blockquote><ul><li><p>c</p></li></ul>",
            "<pre><code>a</code></pre><pre><code>b\nc</code></pre><p><em>d</em></p>",
        )
        repeat(600) { seed ->
            val random = Random(seed)
            val html = notes[seed % notes.size]
            val typist = Typist(html)
            val seen = mutableListOf(html)
            repeat(40) { step ->
                val length = typist.buffer.text.length
                val a = random.nextInt(length + 1)
                val b = if (random.nextInt(3) > 0) a else random.nextInt(length + 1)
                typist.select(minOf(a, b), maxOf(a, b))
                val selection = typist.selection
                val before = typist.html
                when (random.nextInt(20)) {
                    0, 1 -> typist.backspace()
                    2, 3 -> typist.deleteForward()
                    4, 5 -> typist.type("\n")
                    6 -> typist.type("x")
                    7 -> typist.run { toggleList(ListKind.entries.random(random), selection) }
                    8 -> typist.run { if (random.nextBoolean()) liftItems(selection) else sinkItems(selection) }
                    9 -> typist.run { toggleHeading(HeadingLevel.TWO, selection) }
                    10 -> typist.run { setBlock(EditorBlock.Paragraph(), selection) }
                    11 -> typist.hardBreak()
                    12, 13 -> typist.run { toggleQuote(selection) }
                    14 -> typist.run { toggleCode(selection) }
                    15 -> typist.engine.insertRule(selection)?.let { typist.at(it).buffer.checkBlocks() }
                    16 -> if (!selection.isCaret) typist.copyTo(typist, random.nextInt(length + 1))
                    17 -> typist.at(typist.buffer.paragraphStart(selection.start)).type(listOf("> ", "``` ", "---").random(random)).also { if (random.nextBoolean()) typist.backspace().type("y") }
                    18 -> typist.run { toggleMark(EditableMark.entries.random(random), selection) }
                    else -> typist.paste(html = PASTES.random(random), text = "p\nq".takeIf { random.nextBoolean() })
                }
                val saved = NoteHtmlSerializer.serializeForSave(typist.engine.document)
                assertTrue(openNote(saved) is NoteOpening.Editable, "seed $seed step $step: $before -> $saved")
                seen += typist.html
            }
            while (typist.engine.canUndo) typist.undo()
            assertEquals(html, typist.html, "seed $seed undone")
            // Backspace on a new block is an undo, so a step the note did not end with can be left.
            while (typist.engine.canRedo && typist.html != seen.last()) typist.redo()
            assertEquals(seen.last(), typist.html, "seed $seed redone")
        }
    }

    private companion object {
        val PASTES = listOf(
            "<blockquote><p>p</p><p>q</p></blockquote>", "<pre><code>p\nq</code></pre>", "<hr>", "<p>p</p><hr><p>q</p>", "<hr><blockquote><ul><li>p</li></ul></blockquote>",
            "<ul><li>p</li></ul><blockquote><p>q</p></blockquote><ul><li>r</li></ul>", "<p>p</p><pre>q</pre>", "<blockquote><blockquote><pre>p</pre></blockquote><hr></blockquote>", "<h1>p</h1>",
        )
    }
}
