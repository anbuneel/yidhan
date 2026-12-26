package com.yidhan.app.editor

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.view.KeyEvent
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.NoteOpening
import com.yidhan.core.editor.openNote
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Quotes, code blocks and rules on a real `EditText`. The rules are tested in `core`. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h1300dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class EditorBlocksViewTest {
    private val note = "<p>a</p><blockquote><p>b</p></blockquote><pre><code>c\n\td</code></pre><hr><p>e</p>"

    // Where nothing should happen

    @Test
    fun `a tap on a quote, code or a rule changes nothing, and no letter lands on the rule`() {
        val view = editorWith(note)
        for (at in listOf(2, 4, 9)) {
            val line = view.layout.getLineForOffset(at)
            view.tap(200f, view.totalPaddingTop + view.layout.getLineBaseline(line).toFloat())
            assertFalse(view.typingState.block is EditorBlock.Rule, "at $at")
        }
        assertEquals(EditorSave.Unchanged, view.takeSave())
        Keyboard(view).commit("x")
        assertEquals(note.replace("<p>e", "<p>xe"), view.saved())
    }

    @Test
    fun `marks, a link, tab and an alignment do nothing in code`() {
        val view = editorWith("<pre><code>ab</code></pre><ul><li><p>c</p></li></ul><p></p>")
        view.setSelection(1)
        for (mark in EditableMark.entries) view.toggleMark(mark)
        view.linkTarget().let { view.setLink("https://a.example", it) }
        Keyboard(view).key(KeyEvent.KEYCODE_TAB)
        assertFalse(view.canAlign)
        view.toggleCenter()
        Keyboard(view).ctrl(KeyEvent.KEYCODE_R, KeyEvent.META_SHIFT_ON)
        assertEquals(EditorSave.Unchanged, view.takeSave())
        assertFalse(view.canUndo)
    }

    @Test
    fun `Ctrl+B is bold and Ctrl+Shift+B a quote, and Ctrl+Alt+C code`() {
        val view = editorWith("<p>ab</p>")
        view.setSelection(0, 2)
        Keyboard(view).ctrl(KeyEvent.KEYCODE_B)
        assertEquals("<p><strong>ab</strong></p>", view.saved())
        Keyboard(view).ctrl(KeyEvent.KEYCODE_B, KeyEvent.META_SHIFT_ON)
        assertEquals("<blockquote><p><strong>ab</strong></p></blockquote><p></p>", view.saved())
        assertTrue(view.typingState.isQuoted)
        Keyboard(view).ctrl(KeyEvent.KEYCODE_C, KeyEvent.META_ALT_ON)
        assertEquals("<blockquote><pre><code>ab</code></pre></blockquote><p></p>", view.saved())
        assertSpansAreClean(view)
    }

    // Typing

    @Test
    fun `a marker typed as a composing word, or in one call, makes the block, and the keyboard lets go`() {
        for ((typed, saved) in listOf("> " to "<blockquote><p>x</p></blockquote><p></p>", "```js " to "<pre><code>x</code></pre><p></p>", "---" to "<hr><p>x</p>")) {
            for (type in listOf<(Keyboard) -> Unit>({ it.type(typed) }, { it.commit(typed) }, { it.connection.commitText(typed, 1) })) {
                val view = editorWith("<p></p>")
                type(Keyboard(view))
                Keyboard(view).run { compose("x"); finish() }
                assertEquals(saved, view.saved(), typed)
                assertSpansAreClean(view)
                assertLayoutIsFresh(view)
            }
        }
    }

    @Test
    fun `backspace right after a marker brings the text back, by key and by keyboard`() {
        for (press in listOf<(Keyboard) -> Unit>({ it.backspace() }, { it.key(KeyEvent.KEYCODE_DEL) })) {
            val view = editorWith("<p></p>")
            Keyboard(view).commit("---")
            press(Keyboard(view))
            Keyboard(view).commit("x")
            assertEquals("<p>—-x</p>", view.saved(), "the first two dashes were one by then")
        }
    }

    @Test
    fun `composing, autocorrect and several lines in one call stay code`() {
        val view = editorWith("<pre><code>teh</code></pre><p></p>")
        Keyboard(view).run { adopt(0, 3); space("the") }
        assertEquals("<pre><code>the </code></pre><p></p>", view.saved())
        Keyboard(view).connection.commitText("a\n\tb\nc", 1)
        assertEquals("<pre><code>the a\n\tb\nc</code></pre><p></p>", view.saved())
        assertSpansAreClean(view)
        assertLayoutIsFresh(view)
    }

    // Drawing

    private fun NoteEditText.painted(color: Int): List<Pair<Int, Int>> {
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        draw(Canvas(bitmap))
        return (0 until height).flatMap { y -> (0 until width).filter { bitmap.getPixel(it, y) == color }.map { it to y } }
    }

    @Test
    fun `a bar goes down a whole quote, and stops with it`() {
        val view = editorWith("<p>a</p><blockquote><p>b</p><h2>c</h2><p>d</p></blockquote><p>e</p>")
        fun bar() = view.painted(Color.MAGENTA).map { it.second }.distinct()
        val bar = bar()
        assertEquals((bar.first()..bar.last()).toList(), bar, "in one piece")
        assertTrue(bar.first() > view.layout.getLineBaseline(0) && bar.first() < view.layout.getLineBaseline(1))
        assertTrue(bar.last() > view.layout.getLineBaseline(3) && bar.last() < view.layout.getLineBaseline(4))
        // The middle one leaves the quote, and with it the bar has a gap.
        view.setSelection(4)
        view.toggleQuote()
        settleLooper()
        assertTrue(bar().zipWithNext().any { (a, b) -> b > a + 1 })
        view.setSelection(0, view.length())
        view.toggleQuote()
        view.toggleQuote()
        settleLooper()
        assertSpansAreClean(view)
    }

    @Test
    fun `a code block's box grows with its lines, and a rule is one short line in the middle`() {
        val view = editorWith("<pre><code>a</code></pre><p>b</p><hr><p>c</p>")
        fun box() = view.painted(Color.LTGRAY).map { it.second }.let { it.max() - it.min() }
        val one = box()
        view.setSelection(1)
        Keyboard(view).enter()
        settleLooper()
        assertEquals(view.layout.getLineBaseline(1) - view.layout.getLineBaseline(0), box() - one)
        view.setSelection(view.length())
        val rule = view.painted(Color.GREEN).filter { (_, y) -> y > view.layout.getLineBaseline(2) }
        assertEquals(1, rule.map { it.second }.distinct().size)
        assertEquals(96, rule.size)
        assertEquals(view.width / 2f, (rule.minOf { it.first } + rule.maxOf { it.first } + 1) / 2f, 1f)
    }

    @Test
    fun `the gaps are the reader's`() {
        val view = editorWith("<p>a</p><blockquote><p>b</p><p>c</p></blockquote><p>d</p><hr><p>e</p>")
        val em = view.style.em
        fun line(i: Int) = view.layout.getLineBaseline(i).toFloat()
        // Quoted paragraphs sit together: one line of 1.54 em of 19sp.
        assertEquals(19 * 1.54f, line(2) - line(1), 1.5f)
        // A paragraph's line, and 40/19.2 em on each side of a hairline of no height.
        assertEquals((1.65f + 2 * 40 / 19.2f) * em, line(5) - line(3), 2.5f)
        assertLayoutIsFresh(view)
    }

    // Everything at once

    @Test
    fun `random keys, commands and pastes keep the spans, the layout and the undo steps whole`() {
        val notes = listOf(
            note, "<hr><blockquote><ul><li><p>a</p></li></ul><blockquote><pre><code></code></pre></blockquote></blockquote><p>b<br>c</p>",
            "<pre><code>a\nb</code></pre><pre><code>c</code></pre><blockquote><h2>d</h2><hr><p></p></blockquote><p></p>",
        )
        repeat(45) { seed ->
            val random = Random(seed)
            val html = notes[seed % notes.size]
            val view = editorWith(html)
            repeat(40) { step ->
                val a = random.nextInt(view.length() + 1)
                val b = if (random.nextInt(3) > 0) a else random.nextInt(view.length() + 1)
                view.setSelection(minOf(a, b), maxOf(a, b))
                val keyboard = Keyboard(view)
                when (random.nextInt(20)) {
                    0 -> keyboard.key(KeyEvent.KEYCODE_DEL)
                    1 -> if (a == b) keyboard.backspace() else keyboard.connection.commitText("", 1)
                    2 -> keyboard.key(KeyEvent.KEYCODE_FORWARD_DEL)
                    3, 4 -> keyboard.enter()
                    5 -> keyboard.compose("word")
                    6 -> view.toggleList(ListKind.entries.random(random))
                    7, 8 -> view.toggleQuote()
                    9, 10 -> view.toggleCodeBlock()
                    11, 12 -> view.insertRule()
                    13 -> view.toggleHeading(HeadingLevel.TWO)
                    14 -> view.insertHardBreak()
                    15 -> view.undo()
                    16 -> if (a != b) { keyboard.cut(); view.setSelection(random.nextInt(view.length() + 1)); keyboard.paste() }
                    17 -> keyboard.commit(listOf("> ", "``` ", "---", "a.com ").random(random))
                    18 -> view.toggleMark(EditableMark.entries.random(random))
                    else -> keyboard.paste("p\n\tq", "<p>p</p><blockquote><p>q</p><pre>r\n\ts</pre></blockquote><hr>".takeIf { random.nextBoolean() })
                }
                assertSpansAreClean(view)
                view.settle()
                val save = view.takeSave()
                if (save is EditorSave.Html) assertTrue(openNote(save.html) is NoteOpening.Editable, "seed $seed step $step ${save.html}")
            }
            assertLayoutIsFresh(view)
            while (view.canUndo) view.undo()
            assertEquals(html, view.saved().let { if (it == EditorSave.Unchanged.toString()) html else it }, "seed $seed")
            assertSpansAreClean(view)
        }
    }

    @Test
    fun `a long code block and a long quote still type`() {
        val view = editorWith("<pre><code>${"some code on a line\n".repeat(1000)}</code></pre><blockquote>${"<p>quoted words</p>".repeat(1000)}</blockquote><p></p>")
        val keyboard = Keyboard(view)
        fun time(at: Int): Long {
            view.setSelection(at)
            keyboard.commit("x")
            val start = System.nanoTime()
            keyboard.commit("xxxxxxxxxx")
            return (System.nanoTime() - start) / 10_000
        }
        // Recorded, not asserted: this computer is not a phone.
        println("EDITOR 1000 lines of code, 1000 quoted, µs per letter: ${time(10)} at the start of the code, ${time(19_000)} at its end, ${time(27_000)} in the quote")
        assertSpansAreClean(view)
    }
}
