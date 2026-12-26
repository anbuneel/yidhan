package com.yidhan.app.editor

import android.graphics.Bitmap
import android.graphics.Canvas
import android.view.KeyEvent
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.NoteOpening
import com.yidhan.core.editor.openNote
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind.BULLET
import com.yidhan.core.notehtml.ListKind.ORDERED
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Lists and pastes on a real `EditText`. The rules are tested in `core`. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h1300dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class EditorListViewTest {
    private fun ul(vararg items: String) = items.joinToString("", "<ul>", "</ul>") { "<li><p>$it</p></li>" }
    private fun ol(vararg items: String) = items.joinToString("", "<ol>", "</ol>") { "<li><p>$it</p></li>" }

    private fun editor(html: String, caret: Int) = editorWith(html).apply { setSelection(caret) }

    // Where nothing should happen

    @Test
    fun `tab, an empty paste and a key at a list's far edge change nothing`() {
        val view = editor("<p>x</p>${ul("a", "")}<p>z</p>", 1)
        var edits = 0
        view.onEdit = { edits++ }
        val keyboard = Keyboard(view)
        keyboard.key(KeyEvent.KEYCODE_TAB)
        keyboard.key(KeyEvent.KEYCODE_TAB, KeyEvent.META_SHIFT_ON)
        keyboard.paste("")
        keyboard.paste(" ", "<img src=x>")
        assertEquals(1, view.selectionStart)
        // Delete in an empty last item only moves the caret on.
        view.setSelection(4)
        keyboard.deleteForward()
        assertEquals(5, view.selectionStart)
        assertEquals(EditorSave.Unchanged, view.takeSave())
        assertFalse(view.canUndo)
        assertEquals(0, edits)
    }

    @Test
    fun `backspace over a selection that starts an item only deletes it`() {
        for (byKey in listOf(true, false)) {
            val view = editor("${ul("abc")}<p></p>", 0)
            view.setSelection(0, 2)
            if (byKey) Keyboard(view).key(KeyEvent.KEYCODE_DEL) else Keyboard(view).connection.commitText("", 1)
            assertEquals("${ul("c")}<p></p>", view.saved())
        }
    }

    // Keys

    @Test
    fun `return in an empty item ends the list, by key and by keyboard`() {
        for (byKey in listOf(true, false)) {
            val view = editor("${ol("a", "", "c")}<p></p>", 2)
            val keyboard = Keyboard(view)
            if (byKey) keyboard.key(KeyEvent.KEYCODE_ENTER) else keyboard.enter()
            assertEquals(2, view.selectionStart)
            assertEquals("${ol("a")}<p></p>${ol("c")}<p></p>", view.saved())
            assertSpansAreClean(view)
            Keyboard(view).run { compose("b"); finish() }
            assertEquals("${ol("a")}<p>b</p>${ol("c")}<p></p>", view.saved())
            view.undo()
            view.undo()
            assertEquals("${ol("a", "", "c")}<p></p>", view.saved())
            assertSpansAreClean(view)
        }
    }

    @Test
    fun `backspace at an item's start lifts it, whichever way it comes`() {
        val ways = listOf<(Keyboard) -> Unit>(
            { it.key(KeyEvent.KEYCODE_DEL) },
            { it.backspace() },
            { it.connection.deleteSurroundingTextInCodePoints(1, 0) },
        )
        for (way in ways) for (caret in listOf(0, 2)) {
            val view = editor("${ul("a", "b")}<p></p>", caret)
            way(Keyboard(view))
            settleLooper()
            assertEquals(caret, view.selectionStart)
            assertEquals(if (caret == 0) "<p>a</p>${ul("b")}<p></p>" else "${ul("a")}<p>b</p><p></p>", view.saved())
        }
    }

    @Test
    fun `backspace at an item's start while the keyboard holds its first word`() {
        val view = editor("${ul("one two")}<p></p>", 0)
        val keyboard = Keyboard(view)
        keyboard.connection.setComposingRegion(0, 3)
        keyboard.connection.deleteSurroundingText(1, 0)
        assertEquals("<p>one two</p><p></p>", view.saved())
    }

    @Test
    fun `delete at a list's edge, by key and by keyboard`() {
        for (byKey in listOf(true, false)) {
            val view = editor("<p>x</p>${ul("a")}<p>b</p>", 1)
            fun delete() = if (byKey) Keyboard(view).key(KeyEvent.KEYCODE_FORWARD_DEL) else Keyboard(view).deleteForward()
            delete()
            assertEquals("<p>x</p><p>a</p><p>b</p>", view.saved())
            delete()
            assertEquals("<p>xa</p><p>b</p>", view.saved())
            view.undo()
            view.undo()
            view.setSelection(3)
            delete()
            assertEquals("<p>x</p>${ul("a", "b")}<p></p>", view.saved())
        }
    }

    // Look

    @Test
    fun `items are numbered and spaced as in the reader, and again after an edit`() {
        val view = editor("${ol(*Array(9) { "item" })}<p>end</p>", 4)
        val indent = view.layout.getPrimaryHorizontal(0)
        val heights = view.layout.run { listOf(0, 8).map { getLineBottom(it) - getLineTop(it) } }
        assertEquals(1.65f * 17 + 17 * 4 / 19.2f, heights[0].toFloat(), 1.5f)
        assertEquals(1.65f * 17 + 17, heights[1].toFloat(), 1.5f)
        // A tenth item needs a wider column, in every item.
        Keyboard(view).enter()
        settleLooper()
        assertSpansAreClean(view)
        assertTrue(view.layout.getPrimaryHorizontal(0) > indent)
        assertLayoutIsFresh(view)
        view.undo()
        settleLooper()
        assertEquals(indent, view.layout.getPrimaryHorizontal(0))
        assertSpansAreClean(view)
    }

    @Test
    fun `a marker is drawn beside an item's first line only`() {
        val view = editor("${ul("a<br>b", "")}<p>c</p>", 0)
        settleLooper()
        val picture = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888).also { view.draw(Canvas(it)) }
        val column = (view.layout.getPrimaryHorizontal(0) - 4).toInt()
        fun isMarked(line: Int): Boolean {
            val top = view.layout.getLineTop(line)
            return (top until view.layout.getLineBottom(line)).any { y -> (0 until column).any { x -> picture.getPixel(x, y) ushr 24 > 128 } }
        }
        // The last paragraph has its letter at the left edge.
        assertEquals(listOf(true, false, true, true), (0..3).map(::isMarked))
    }

    // Paste

    @Test
    fun `paste reads HTML, and paste as plain text does not`() {
        val view = editor("<p>ab</p>", 1)
        Keyboard(view).paste("# x", "<h1>x</h1><p><b>y</b></p>")
        assertEquals("<p>ax</p><p><strong>y</strong>b</p>", view.saved())
        assertEquals(4, view.selectionStart)
        view.undo()
        assertEquals("<p>ab</p>", view.saved())
        view.onTextContextMenuItem(android.R.id.pasteAsPlainText)
        assertEquals("<p>a# xb</p>", view.saved())
        assertSpansAreClean(view)
    }

    @Test
    fun `a paste in the middle of a composing word, and Ctrl+V`() {
        val view = editor("${ul("a")}<p></p>", 1)
        val keyboard = Keyboard(view)
        keyboard.compose("b")
        keyboard.paste("x\r\ny")
        assertEquals("${ul("abx", "y")}<p></p>", view.saved())
        Keyboard(view).ctrl(KeyEvent.KEYCODE_V)
        assertEquals("${ul("abx", "yx", "y")}<p></p>", view.saved())
    }

    @Test
    fun `text with Windows line ends that a keyboard types has none in the note`() {
        val view = editor("<p></p>", 0)
        Keyboard(view).connection.commitText("one\r\ntwo\rthree", 1)
        assertEquals("<p>one</p><p>two</p><p>three</p>", view.saved())
        assertEquals(view.length(), view.selectionStart)
    }

    // Anything at all

    @Test
    fun `random keys, commands and pastes keep the spans, the layout and the undo steps whole`() {
        val html = "<h1>t</h1>${ul("one", "<strong>two</strong>", "")}${ol("three<br>four", "five")}${ol("six")}<p>end</p>"
        for (seed in 1..25) {
            val random = Random(seed)
            val view = editorWith(html)
            repeat(40) { step ->
                val a = random.nextInt(view.length() + 1)
                val b = if (random.nextInt(3) > 0) a else random.nextInt(view.length() + 1)
                view.setSelection(minOf(a, b), maxOf(a, b))
                val keyboard = Keyboard(view)
                when (random.nextInt(12)) {
                    0 -> keyboard.key(KeyEvent.KEYCODE_DEL)
                    1 -> if (a == b) keyboard.backspace() else keyboard.connection.commitText("", 1)
                    2 -> keyboard.key(KeyEvent.KEYCODE_FORWARD_DEL)
                    3 -> keyboard.enter()
                    4 -> keyboard.key(KeyEvent.KEYCODE_ENTER)
                    5 -> keyboard.compose("word")
                    6 -> view.toggleList(if (random.nextBoolean()) BULLET else ORDERED)
                    7 -> keyboard.key(KeyEvent.KEYCODE_TAB, KeyEvent.META_SHIFT_ON)
                    8 -> view.toggleHeading(HeadingLevel.TWO)
                    9 -> view.insertHardBreak()
                    10 -> view.undo()
                    else -> keyboard.paste("p", "<p>p</p><ul><li>q</li><li>r</li></ul>")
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
    fun `a long numbered list still types`() {
        val view = editorWith(ol(*Array(500) { "Item ${it + 1} with some words" }) + "<p></p>")
        fun time(what: String, run: () -> Unit) {
            val start = System.nanoTime()
            repeat(5) { run() }
            println("EDITOR 500 items, µs per $what: ${(System.nanoTime() - start) / 5000}")
        }
        val keyboard = Keyboard(view)
        view.setSelection(3)
        time("letter") { keyboard.connection.commitText("x", 1) }
        time("return") { keyboard.connection.commitText("\n", 1) }
        assertSpansAreClean(view)
    }
}
