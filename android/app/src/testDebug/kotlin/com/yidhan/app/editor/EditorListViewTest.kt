package com.yidhan.app.editor

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContextWrapper
import android.graphics.Bitmap
import android.graphics.Canvas
import android.text.Spanned
import android.view.KeyEvent
import android.view.View
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.NoteOpening
import com.yidhan.core.editor.openNote
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind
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
        val view = editor("<p>x</p>${ul("a", "")}<p>z</p>", 2)
        Keyboard(view).key(KeyEvent.KEYCODE_TAB)
        assertFalse(view.canIndent)
        view.setSelection(1)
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

    @Test
    fun `tab and shift+tab, and the same from a toolbar`() {
        val view = editor("${ol("a", "b", "c")}<p></p>", 2)
        assertTrue(view.canIndent)
        Keyboard(view).key(KeyEvent.KEYCODE_TAB)
        assertEquals("<ol><li><p>a</p>${ol("b")}</li><li><p>c</p></li></ol><p></p>", view.saved())
        assertEquals(2, view.selectionStart)
        assertSpansAreClean(view)
        view.setSelection(4)
        view.indent()
        assertEquals("<ol><li><p>a</p>${ol("b", "c")}</li></ol><p></p>", view.saved())
        assertSpansAreClean(view)
        Keyboard(view).key(KeyEvent.KEYCODE_TAB, KeyEvent.META_SHIFT_ON)
        view.outdent()
        assertEquals("<ol><li><p>a</p>${ol("b")}</li></ol><p>c</p><p></p>", view.saved())
        assertSpansAreClean(view)
        repeat(4) { view.undo() }
        assertEquals("${ol("a", "b", "c")}<p></p>", view.saved())
        assertSpansAreClean(view)
    }

    // Copy

    private fun clip(view: NoteEditText) = view.context.getSystemService(ClipboardManager::class.java).primaryClip!!.getItemAt(0)

    @Test
    fun `a copy or cut with nothing selected leaves the clipboard and the note alone`() {
        val view = editor("<p>ab</p>", 1)
        view.context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("test", "before"))
        Keyboard(view).run { copy(); cut(); ctrl(KeyEvent.KEYCODE_C); ctrl(KeyEvent.KEYCODE_X) }
        assertEquals("before", clip(view).text)
        assertEquals(EditorSave.Unchanged, view.takeSave())
        assertFalse(view.canUndo)
    }

    @Test
    fun `a copy gives other apps the selected words and no more, and no spans`() {
        val view = editor("<h1>secret</h1><ul><li><p>one <strong>two</strong></p></li></ul><p>three</p>", 0)
        view.setSelection(9, 13)
        Keyboard(view).copy()
        assertEquals("e tw", clip(view).text)
        assertTrue(clip(view).text !is Spanned)
        assertEquals("e tw", clip(view).htmlText!!.replace(Regex("<[^>]*>"), ""))
        assertEquals(EditorSave.Unchanged, view.takeSave())
    }

    @Test
    fun `cut and paste move a nested list with its marks, one undo step each`() {
        val html = "<p>x</p><ul><li><p>a</p>${ol("<strong>b</strong>  *c*".replace("  ", " &nbsp;"), "d")}</li></ul><p></p>"
        for (byKey in listOf(true, false)) {
            val view = editor(html, 0)
            view.setSelection(2, 12)
            Keyboard(view).run { if (byKey) ctrl(KeyEvent.KEYCODE_X) else cut() }
            assertEquals("<p>x</p><p></p>", view.saved())
            assertSpansAreClean(view)
            assertEquals(2, view.selectionStart)
            Keyboard(view).run { if (byKey) ctrl(KeyEvent.KEYCODE_V) else paste() }
            assertEquals(html, view.saved())
            assertSpansAreClean(view)
            assertLayoutIsFresh(view)
            view.undo()
            assertEquals("<p>x</p><p></p>", view.saved())
            view.undo()
            assertEquals(html, view.saved())
            assertFalse(view.canUndo)
        }
    }

    @Test
    fun `a cut the clipboard refuses keeps the words`() {
        val note = (openNote("<p>keep me</p>") as NoteOpening.Editable).note
        val view = showEditor { context ->
            EditorSelfCheck.newEditor(object : ContextWrapper(context) {
                override fun getSystemService(name: String): Any? =
                    if (name == CLIPBOARD_SERVICE) throw IllegalStateException("too large") else super.getSystemService(name)
            }, note)
        }
        view.setSelection(0, 4)
        Keyboard(view).cut()
        assertEquals("keep me", "${view.text}")
        assertFalse(view.canUndo)
    }

    // Look

    @Test
    fun `each level is set in by its own list's markers, and the gaps are the reader's`() {
        val html = "<ul><li><p>a</p>${ol(*Array(100) { "i" })}</li><li><p>b</p></li></ul>${ul("c")}<p>d</p>"
        val view = editor(html, 0)
        assertSpansAreClean(view)
        fun left(at: Int) = view.layout.getPrimaryHorizontal(at)
        val one = left(0)
        assertTrue(left(2) > 2 * one, "a column for three digits")
        assertEquals(one, left(202))
        fun gap(line: Int) = view.layout.run { getLineBottom(line) - getLineTop(line) } - 1.65f * 17
        assertEquals(17 * 12 / 19.2f, gap(0), 1.5f)
        assertEquals(17 * 4 / 19.2f, gap(1), 1.5f)
        assertEquals(17 * 12 / 19.2f, gap(100), 1.5f)
        assertEquals(17f, gap(101), 1.5f)
    }

    @Test
    fun `the deepest item keeps room for its words, at another width too`() {
        val depth = 40
        val view = editor("${"<ul><li><p>some words</p>".repeat(depth)}${"</li></ul>".repeat(depth)}<p></p>", 0)
        val last = 11 * (depth - 1)
        assertEquals(view.layout.width - 96f, view.layout.getPrimaryHorizontal(last), 1f)
        val scroll = view.parent as View
        scroll.layoutParams = scroll.layoutParams.apply { width = 250 }
        settleLooper()
        assertTrue(view.layout.width <= 250)
        assertEquals(view.layout.width - 96f, view.layout.getPrimaryHorizontal(last), 1f)
        assertLayoutIsFresh(view)
    }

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
        assertEquals("<ul><li><p>abx</p><p>y</p></li></ul><p></p>", view.saved())
        Keyboard(view).ctrl(KeyEvent.KEYCODE_V)
        assertEquals("<ul><li><p>abx</p><p>yx</p><p>y</p></li></ul><p></p>", view.saved())
    }

    @Test
    fun `text with Windows line ends that a keyboard types has none in the note`() {
        val view = editor("<p></p>", 0)
        Keyboard(view).connection.commitText("one\r\ntwo\rthree", 1)
        assertEquals("<p>one</p><p>two</p><p>three</p>", view.saved())
        assertEquals(view.length(), view.selectionStart)
    }

    /** Android's layout lost the first line here (`QuietEditable`). */
    @Test
    fun `a paste over several paragraphs loses no line`() {
        val view = editor("<p>t</p>${ul("on")}<p><strong>t</strong><br></p>${ul("", "nd")}<p></p>", 0)
        view.setSelection(3, 8)
        Keyboard(view).paste("p", "<p>p</p><ul><li>q<ol><li>s</li></ol></li><li>r</li></ul>")
        assertEquals(0, view.layout.getLineStart(0))
        assertLayoutIsFresh(view)
    }

    // Anything at all

    @Test
    fun `random keys, commands and pastes keep the spans, the layout and the undo steps whole`() {
        val html = "<h1>t</h1>${ul("one", "<strong>two</strong>", "")}${ol("three<br>four", "five")}<ol><li><p>six</p>${ul("seven", "")}</li></ol>${tl(done("eight", tl(done("nine"), task(""))), task("ten"))}<p>${a("e<s>n</s>d")} <code>code</code></p>"
        for (seed in 1..25) {
            val random = Random(seed)
            val view = editorWith(html)
            repeat(40) { step ->
                val a = random.nextInt(view.length() + 1)
                val b = if (random.nextInt(3) > 0) a else random.nextInt(view.length() + 1)
                view.setSelection(minOf(a, b), maxOf(a, b))
                val keyboard = Keyboard(view)
                when (random.nextInt(21)) {
                    0 -> keyboard.key(KeyEvent.KEYCODE_DEL)
                    1 -> if (a == b) keyboard.backspace() else keyboard.connection.commitText("", 1)
                    2 -> keyboard.key(KeyEvent.KEYCODE_FORWARD_DEL)
                    3 -> keyboard.enter()
                    4 -> keyboard.key(KeyEvent.KEYCODE_ENTER)
                    5 -> keyboard.compose("word")
                    6 -> view.toggleList(ListKind.entries.random(random))
                    7 -> keyboard.key(KeyEvent.KEYCODE_TAB, KeyEvent.META_SHIFT_ON)
                    8 -> view.toggleHeading(HeadingLevel.TWO)
                    9 -> view.insertHardBreak()
                    10 -> view.undo()
                    11, 12 -> keyboard.key(KeyEvent.KEYCODE_TAB)
                    13 -> if (a != b) { keyboard.cut(); view.setSelection(random.nextInt(view.length() + 1)); keyboard.paste() }
                    16 -> view.toggleMark(EditableMark.entries.random(random))
                    17 -> view.linkTarget().let { view.setLink(listOf(null, "https://b.example/").random(random), it) }
                    18 -> keyboard.commit("a.com ")
                    19 -> keyboard.key(KeyEvent.KEYCODE_DPAD_RIGHT)
                    14, 15 -> view.toggleTask(random.nextInt(view.length() + 1))
                    else -> keyboard.paste("p", "<p>p</p><ul><li>q<ol><li>s</li></ol></li><li>r</li></ul>")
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
