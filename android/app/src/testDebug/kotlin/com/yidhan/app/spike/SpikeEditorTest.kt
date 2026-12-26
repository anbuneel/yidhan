package com.yidhan.app.spike

import android.graphics.Rect
import android.graphics.Typeface
import android.text.Selection
import android.text.SpannableString
import android.text.style.StyleSpan
import android.text.style.UnderlineSpan
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.CorrectionInfo
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h1300dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SpikeEditorTest {
    private fun SpikeEditText.html() = document.html()

    // Where nothing should happen

    @Test
    fun `loading, tapping, selecting and scrolling change nothing`() {
        val document = SpikeDocument.of("# Title", "one *two* _three_", "- a", "- b|c", "1. x", "")
        val view = showEditor { SpikeEditText(it) }.apply { load(document) }
        for (i in 0..view.length()) view.setSelection(i)
        view.selectAll()
        view.clearFocus()
        view.requestFocus()
        assertEquals(document, view.document)
    }

    @Test
    fun `adopting a word and finishing it changes nothing`() {
        val view = editorWith("he*llo* world")
        val before = view.document
        val keyboard = Keyboard(view)
        keyboard.adopt(0, 5)
        keyboard.connection.setComposingText("hello", 1)
        keyboard.finish()
        assertEquals(before, view.document)
    }

    @Test
    fun `a composing word is not saved, and is once it is settled`() {
        val view = editorWith("one ")
        view.setSelection(4)
        val keyboard = Keyboard(view)
        keyboard.compose("tw")
        assertNull(view.htmlToSave())
        view.settle()
        assertEquals("<p>one tw</p>", view.htmlToSave())
        keyboard.connection.commitText(" ", 1)
        assertEquals("<p>one tw </p>", view.htmlToSave())
    }

    @Test
    fun `the keyboard's own spans never become marks`() {
        val view = editorWith("")
        val styled = SpannableString("hi").apply {
            setSpan(StyleSpan(Typeface.BOLD), 0, 2, 0)
            setSpan(UnderlineSpan(), 0, 2, 0)
        }
        Keyboard(view).connection.commitText(styled, 1)
        assertEquals("<p>hi</p>", view.html())
        assertEquals(0, view.text.getSpans(0, 2, StyleSpan::class.java).size)
    }

    @Test
    fun `backspace inside an item deletes a letter and does not lift`() {
        val view = editorWith("- ab", "")
        view.setSelection(1)
        Keyboard(view).backspace()
        assertEquals("<ul><li><p>b</p></li></ul><p></p>", view.html())
    }

    // Composing across a span boundary

    @Test
    fun `composing across a boundary keeps each letter's mark`() {
        val view = editorWith("he*llo* world")
        val keyboard = Keyboard(view)
        keyboard.adopt(0, 5)
        keyboard.compose("s")
        assertEquals("<p>he<strong>llos</strong> world</p>", view.html())
        keyboard.connection.setComposingText("hel", 1)
        keyboard.space("hel")
        assertEquals("<p>he<strong>l </strong> world</p>", view.html())
    }

    @Test
    fun `composing from bold into plain`() {
        val view = editorWith("*he*llo")
        val keyboard = Keyboard(view)
        keyboard.adopt(0, 5)
        keyboard.compose("s")
        assertEquals("<p><strong>he</strong>llos</p>", view.html())
    }

    @Test
    fun `bold switched on in the middle of a composing word`() {
        val view = editorWith("")
        val keyboard = Keyboard(view)
        keyboard.compose("he")
        view.toggle(Mark.BOLD)
        keyboard.compose("llo")
        view.toggle(Mark.BOLD)
        keyboard.compose("s")
        keyboard.space()
        assertEquals("<p>he<strong>llo</strong>s </p>", view.html())
    }

    @Test
    fun `a bold switched on and then left behind does not apply elsewhere`() {
        val view = editorWith("one two")
        view.setSelection(3)
        view.toggle(Mark.BOLD)
        view.setSelection(7)
        Keyboard(view).compose("s")
        assertEquals("<p>one twos</p>", view.html())
    }

    // Autocorrect

    @Test
    fun `autocorrect keeps a bold word bold and its neighbours plain`() {
        val view = editorWith("see  now")
        view.setSelection(4)
        view.toggle(Mark.BOLD)
        val keyboard = Keyboard(view)
        keyboard.compose("teh")
        keyboard.connection.commitCorrection(CorrectionInfo(4, "teh", "the"))
        keyboard.connection.commitText("the", 1)
        assertEquals("<p>see <strong>the</strong> now</p>", view.html())
    }

    @Test
    fun `autocorrect of a half bold word`() {
        val view = editorWith("te*h*")
        val keyboard = Keyboard(view)
        keyboard.adopt(0, 3)
        keyboard.connection.commitText("the", 1)
        // "t" is unchanged. "he" replaces "eh", and takes the mark of its first letter.
        assertEquals("<p>the</p>", view.html())
    }

    @Test
    fun `a longer or shorter correction, in one call with its space`() {
        val view = editorWith("*recieve*", "_definately_")
        val keyboard = Keyboard(view)
        keyboard.adopt(0, 7)
        keyboard.connection.commitText("receive ", 1)
        keyboard.adopt(9, 19)
        keyboard.connection.commitText("definitely", 1)
        assertEquals("<p><strong>receive </strong></p><p><em>definitely</em></p>", view.html())
    }

    @Test
    @Config(sdk = [35], qualifiers = "w400dp-h1300dp-mdpi")
    fun `autocorrect after the fact, through replaceText`() {
        val view = editorWith("a *teh* b *c*")
        view.setSelection(view.length())
        Keyboard(view).connection.replaceText(2, 5, "the", 1, null)
        assertEquals("<p>a <strong>the</strong> b <strong>c</strong></p>", view.html())
    }

    // Select all, then type

    @Test
    fun `select all then type leaves one block of the first kind`() {
        val view = editorWith("# Title", "one *two*", "- a|b", "1. c", "")
        view.selectAll()
        val keyboard = Keyboard(view)
        keyboard.compose("new")
        keyboard.space()
        assertEquals("<h2>new </h2><p></p>", view.html())
        assertSpansAreClean(view)
    }

    @Test
    fun `select all then type in a bold note, then undo`() {
        val view = editorWith("*all bold*", "- a", "- b", "")
        val before = view.document
        view.selectAll()
        Keyboard(view).compose("x")
        assertEquals("<p><strong>x</strong></p>", view.html())
        view.undo()
        assertEquals(before, view.document)
    }

    @Test
    fun `select all then delete`() {
        val view = editorWith("one *two*", "- a", "")
        view.selectAll()
        Keyboard(view).key(KeyEvent.KEYCODE_DEL)
        assertEquals("<p></p>", view.html())
        Keyboard(view).compose("x")
        assertEquals("<p>x</p>", view.html())
    }

    // Lists and hard breaks

    @Test
    fun `a hard break stays in its item and draws one marker`() {
        val view = editorWith("- one", "- two", "")
        view.setSelection(3)
        view.insertBreak()
        val keyboard = Keyboard(view)
        keyboard.compose("more")
        keyboard.finish()
        assertEquals("<ul><li><p>one<br>more</p></li><li><p>two</p></li></ul><p></p>", view.html())
        view.layoutIn(600)
        assertEquals(4, view.lineCount)
        // The second line is indented with its item.
        assertEquals(view.layout.getPrimaryHorizontal(0), view.layout.getPrimaryHorizontal(4))
        assertEquals(1, view.text.getSpans(0, 8, BlockSpan::class.java).size)
    }

    @Test
    fun `a hard break replaces a selection across blocks`() {
        val view = editorWith("- one", "two", "1. three", "")
        view.setSelection(2, 10)
        view.insertBreak()
        assertEquals("<ul><li><p>on<br>ree</p></li></ul><p></p>", view.html())
        assertSpansAreClean(view)
        while (view.canStepBack) view.undo()
        assertEquals(SpikeDocument.of("- one", "two", "1. three", ""), view.document)
    }

    @Test
    fun `a bullet or a break on the last line still draws its indent`() {
        val bullet = editorWith("one", "")
        bullet.setSelection(4)
        bullet.toggle(Block.BULLET)
        val broken = editorWith("one", "- two")
        broken.setSelection(7)
        broken.insertBreak()
        assertEquals("<p>one</p><ul><li><p></p></li></ul><p></p>", bullet.html())
        assertEquals("<p>one</p><ul><li><p>two<br></p></li></ul><p></p>", broken.html())
        for ((view, line) in listOf(bullet to 1, broken to 2)) {
            view.layoutIn(600)
            assertTrue(view.layout.getParagraphLeft(line) > 0)
            assertEquals(line, view.layout.getLineForOffset(view.selectionStart))
        }
    }

    @Test
    fun `marks and blocks apply to a selection made backwards`() {
        val view = editorWith("one", "two")
        Selection.setSelection(view.text, 6, 1)
        view.toggle(Mark.BOLD)
        view.toggle(Block.BULLET)
        assertEquals(
            "<ul><li><p>o<strong>ne</strong></p></li><li><p><strong>tw</strong>o</p></li></ul><p></p>", view.html(),
        )
    }

    @Test
    fun `an empty commit at the start of a note, then a letter`() {
        val view = editorWith("")
        val keyboard = Keyboard(view)
        keyboard.connection.setComposingText("", 1)
        keyboard.connection.commitText("", 1)
        keyboard.compose("a")
        assertEquals("<p>a</p>", view.html())
    }

    @Test
    fun `backspace over a hard break joins the lines`() {
        val view = editorWith("- one|two", "")
        view.setSelection(4)
        Keyboard(view).backspace()
        assertEquals("<ul><li><p>onetwo</p></li></ul><p></p>", view.html())
    }

    @Test
    fun `shift return on a hardware keyboard is a hard break`() {
        val view = editorWith("- ab", "")
        view.setSelection(1)
        Keyboard(view).key(KeyEvent.KEYCODE_ENTER, KeyEvent.META_SHIFT_ON)
        assertEquals("<ul><li><p>a<br>b</p></li></ul><p></p>", view.html())
    }

    @Test
    fun `composing over the word before a hard break leaves the break alone`() {
        val view = editorWith("- one|two", "")
        val keyboard = Keyboard(view)
        keyboard.adopt(0, 3)
        keyboard.compose("s")
        keyboard.finish()
        assertEquals("<ul><li><p>ones<br>two</p></li></ul><p></p>", view.html())
    }

    @Test
    fun `return splits an item, renumbers, and leaves the list from an empty one`() {
        val view = editorWith("1. one", "1. two", "1. three", "")
        view.setSelection(3)
        val keyboard = Keyboard(view)
        keyboard.enter()
        keyboard.compose("x")
        assertEquals(listOf("1.", "2.", "3.", "4."), view.markers())
        keyboard.enter()
        keyboard.enter()
        assertEquals(
            "<ol><li><p>one</p></li><li><p>x</p></li></ol><p></p><ol><li><p>two</p></li><li><p>three</p></li></ol><p></p>",
            view.html(),
        )
        assertEquals(listOf("1.", "2.", "1.", "2."), view.markers())
    }

    @Test
    fun `return as a key event does the same`() {
        val view = editorWith("- one", "")
        view.setSelection(3)
        val keyboard = Keyboard(view)
        keyboard.key(KeyEvent.KEYCODE_ENTER)
        assertEquals("<ul><li><p>one</p></li><li><p></p></li></ul><p></p>", view.html())
        keyboard.key(KeyEvent.KEYCODE_ENTER)
        assertEquals("<ul><li><p>one</p></li></ul><p></p><p></p>", view.html())
        assertEquals(4, view.selectionStart)
    }

    @Test
    fun `a list at the end of a note gets a paragraph after it on the first edit`() {
        val view = editorWith("- one")
        assertEquals("<ul><li><p>one</p></li></ul>", view.html())
        view.setSelection(3)
        Keyboard(view).enter()
        assertEquals("<ul><li><p>one</p></li><li><p></p></li></ul><p></p>", view.html())
        assertEquals(4, view.selectionStart)
        view.layoutIn(600)
        assertTrue(view.layout.getParagraphLeft(1) > 0, "the empty item is indented")
    }

    @Test
    fun `backspace at an item start lifts it, by either route`() {
        for (byKey in listOf(false, true)) {
            val view = editorWith("1. one", "1. two", "1. three", "")
            view.setSelection(4)
            val keyboard = Keyboard(view)
            if (byKey) keyboard.key(KeyEvent.KEYCODE_DEL) else keyboard.backspace()
            assertEquals(
                "<ol><li><p>one</p></li></ol><p>two</p><ol><li><p>three</p></li></ol><p></p>", view.html(),
            )
            assertEquals(listOf("1.", "1."), view.markers())
        }
    }

    @Test
    fun `return at the end of a heading starts a paragraph`() {
        val view = editorWith("# Title", "")
        view.setSelection(5)
        Keyboard(view).enter()
        assertEquals("<h2>Title</h2><p></p><p></p>", view.html())
    }

    // Undo

    @Test
    fun `undo takes back a correction, then the word, and redo returns them`() {
        val view = editorWith("one ")
        view.setSelection(4)
        view.toggle(Mark.BOLD)
        val keyboard = Keyboard(view)
        keyboard.compose("teh")
        keyboard.space("the")
        val typed = view.html()
        assertEquals("<p>one <strong>the </strong></p>", typed)
        view.undo()
        assertEquals("<p>one <strong>teh</strong></p>", view.html())
        view.undo()
        assertEquals("<p>one </p>", view.html())
        view.redo()
        view.redo()
        assertEquals(typed, view.html())
    }

    @Test
    fun `undo from the keyboard's button and from Ctrl+Z keeps marks and blocks`() {
        val start = arrayOf("one *two*", "- a|b", "- c", "")
        for (byKey in listOf(false, true)) {
            val view = editorWith(*start)
            view.setSelection(4, 11)
            val keyboard = Keyboard(view)
            keyboard.connection.commitText("", 1)
            assertTrue(view.document != SpikeDocument.of(*start))
            if (byKey) keyboard.ctrl(KeyEvent.KEYCODE_Z)
            else keyboard.connection.performContextMenuAction(android.R.id.undo)
            assertEquals(SpikeDocument.of(*start).html(), view.html())
            assertEquals(SpikeDocument.of(*start), view.document)
        }
    }

    @Test
    fun `undo in the middle of a composing word leaves nothing composing`() {
        val view = editorWith("one ")
        view.setSelection(4)
        Keyboard(view).compose("two")
        view.undo()
        assertEquals("<p>one </p>", view.htmlToSave())
        // Android gives the keyboard a new connection after restartInput.
        Keyboard(view).compose("x")
        assertEquals("<p>one x</p>", view.html())
    }

    // Unicode

    @Test
    fun `emoji and combining letters stay whole`() {
        val view = editorWith("a👍🏽 cafe\u0301")
        val keyboard = Keyboard(view)
        view.setSelection(view.length())
        keyboard.key(KeyEvent.KEYCODE_DEL)
        view.setSelection(5)
        keyboard.key(KeyEvent.KEYCODE_DEL)
        assertEquals("a cafe", view.text.toString())
        keyboard.connection.setSelection(1, 1)
        keyboard.connection.setComposingText("👍", 1)
        view.toggle(Mark.BOLD)
        keyboard.connection.setComposingText("👎", 1)
        assertEquals("<p>a👎 cafe</p>", view.html())
    }

    // Long notes

    private val long = Array(400) { if (it % 5 == 0) "- item *$it*" else "Line $it of a long note, with some words in it." }

    @Test
    fun `the caret stays visible when the keyboard opens and while typing`() {
        val view = showEditor(height = 1200) { SpikeEditText(it) }.apply { load(SpikeDocument.of(*long)) }
        for (at in listOf(view.length(), view.length() / 2)) {
            view.layoutIn(1200)
            view.setSelection(at)
            view.assertCaretVisible("caret set")
            view.layoutIn(400)
            view.assertCaretVisible("keyboard open")
            val keyboard = Keyboard(view)
            repeat(12) { keyboard.compose("typing"); keyboard.space() }
            view.assertCaretVisible("typed")
            repeat(6) { keyboard.enter() }
            view.assertCaretVisible("new lines")
        }
    }

    @Test
    fun `typing in a long note, timed`() {
        val view = editorWith(*long)
        view.setSelection(view.length() / 2)
        val keyboard = Keyboard(view)
        repeat(30) { keyboard.compose("warm"); keyboard.space() }
        val start = System.nanoTime()
        repeat(50) { keyboard.compose("word"); keyboard.space() }
        val plain = showEditor { EditText(it) }.apply { setText(view.text.toString()) }
        plain.setSelection(plain.length() / 2)
        val other = Keyboard(plain)
        repeat(30) { other.compose("warm"); other.space() }
        val plainStart = System.nanoTime()
        repeat(50) { other.compose("word"); other.space() }
        val end = System.nanoTime()
        // Recorded for the results file, not asserted: this computer is not a phone.
        println(
            "SPIKE long note: ${view.length()} characters, µs per change: " +
                "spike ${(plainStart - start) / 300_000}, plain EditText ${(end - plainStart) / 300_000}",
        )
    }

    @Test
    fun `the layout is right after edits near the top of a long styled note`() {
        val view = editorWith(*long)
        val keyboard = Keyboard(view)
        view.setSelection(3)
        keyboard.compose("several words that wrap onto another line of the note")
        keyboard.enter()
        view.toggle(Block.HEADING)
        keyboard.compose("Heading")
        view.setSelection(20, 900)
        view.toggle(Mark.BOLD)
        keyboard.connection.setSelection(400, 700)
        keyboard.connection.commitText("", 1)
        view.undo()
        assertLayoutIsFresh(view)
    }

    // Anything at all

    @Test
    fun `random keyboard calls never lose or double text`() {
        for (seed in 1..40) {
            val random = Random(seed)
            val view = editorWith("one *two* th_ree_", "four *five|six* seven", "eight")
            val first = view.document
            val plain = showEditor { EditText(it) }.apply { setText(first.text) }
            val keyboards = listOf(view, plain).map { it.onCreateInputConnection(EditorInfo())!! }
            repeat(60) { step ->
                val a = random.nextInt(view.length() + 1)
                val b = random.nextInt(view.length() + 1)
                val word = listOf("a", "the", "teh ", "👍🏽", "word", "").random(random)
                val what = random.nextInt(6)
                for (it in keyboards) when (what) {
                    0 -> it.setSelection(a, a)
                    1 -> it.setSelection(minOf(a, b), maxOf(a, b))
                    2 -> it.setComposingRegion(a, minOf(a + 6, view.length()))
                    3 -> it.setComposingText(word, 1)
                    4 -> it.commitText(word, 1)
                    else -> it.deleteSurroundingText(random.nextInt(1, 2), 0)
                }
                assertEquals(plain.text.toString(), view.text.toString(), "seed $seed step $step")
                assertEquals(plain.selectionStart, view.selectionStart, "seed $seed step $step caret")
                assertSpansAreClean(view)
            }
            assertLayoutIsFresh(view)
            val last = view.document
            var undone = 0
            while (view.canStepBack) { view.undo(); undone++ }
            assertEquals(first, view.document, "seed $seed undone")
            repeat(undone) { view.redo() }
            assertEquals(last, view.document, "seed $seed redone")
        }
    }

    private fun SpikeEditText.markers() = text.paragraphStarts().mapNotNull {
        text.blockSpanAt(it)?.marker?.ifEmpty { null }
    }

    /** Every paragraph has one block span, exactly over it, and no mark span is left empty. */
    private fun assertSpansAreClean(view: SpikeEditText) {
        val text = view.text
        val starts = text.paragraphStarts()
        val spans = text.getSpans(0, text.length, BlockSpan::class.java)
        assertEquals(starts, spans.map(text::getSpanStart).sorted())
        spans.forEach { assertEquals(text.paragraphEnd(text.getSpanStart(it)), text.getSpanEnd(it)) }
        text.getSpans(0, text.length, MarkSpan::class.java).forEach {
            assertTrue(text.getSpanEnd(it) > text.getSpanStart(it))
        }
    }

    /** The layout that followed every edit must equal one built from the final text. */
    private fun assertLayoutIsFresh(view: SpikeEditText) {
        settleLooper()
        val fresh = showEditor { SpikeEditText(it) }.apply { load(view.document); settleLooper() }
        fun lines(of: SpikeEditText) = (0 until of.lineCount).map {
            listOf(of.layout.getLineStart(it), of.layout.getLineTop(it), of.layout.getLineWidth(it).toInt(), of.layout.getParagraphLeft(it))
        }
        assertEquals(lines(fresh), lines(view))
    }

    private fun SpikeEditText.assertCaretVisible(message: String) {
        drawFrames()
        val line = assertNotNull(layout).getLineForOffset(selectionStart)
        val caret = Rect(0, layout.getLineTop(line), 1, layout.getLineBottom(line))
        val scroll = parent as View
        val top = caret.top + totalPaddingTop + top - scroll.scrollY
        val bottom = caret.bottom + totalPaddingTop + this.top - scroll.scrollY
        assertTrue(top >= 0 && bottom <= scroll.height, "$message: caret $top..$bottom in ${scroll.height}")
    }
}
