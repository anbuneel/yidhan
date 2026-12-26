package com.yidhan.app.editor

import android.graphics.Bitmap
import android.graphics.Canvas
import android.text.Spanned
import android.view.KeyEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.widget.EditText
import com.yidhan.app.R
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.NoteTextAlign
import kotlin.math.abs
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** List items with more than a paragraph, alignment and smart typography, in the real text view (K8-5). */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h1300dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class EditorItemBlocksViewTest {
    private fun NoteEditText.leftOf(text: String) = layout.run { getLineLeft(getLineForOffset(this@leftOf.text.indexOf(text))) }
    private fun NoteEditText.span(text: String) = this.text.indexOf(text).let { at -> this.text.getSpans(at, at + 1, BlockSpan::class.java).single() }

    // Where nothing should happen

    @Test
    fun `opening, tapping and moving in a long item changes nothing`() {
        val view = editorWith("<ul><li><p style=\"text-align: center;\">one</p><p>two</p><blockquote><p>three</p></blockquote><hr><pre><code>four</code></pre></li></ul><p>--\"'...</p>")
        for (at in 0..view.length()) view.setSelection(at)
        for (line in 0 until view.lineCount) view.tap(200f, view.totalPaddingTop + view.layout.getLineBaseline(line).toFloat())
        assertEquals(EditorSave.Unchanged, view.takeSave())
        assertFalse(view.canUndo)
        assertSpansAreClean(view)
    }

    @Test
    fun `quotes and dashes stay as they are in code, in a paste and while a word is composing`() {
        val code = editorWith("<pre><code></code></pre><p></p>")
        Keyboard(code).commit("\"a\"--b...")
        assertEquals("<pre><code>\"a\"--b...</code></pre><p></p>", code.saved())

        val pasted = editorWith("<p></p>")
        Keyboard(pasted).paste("\"a\" -- b... 'c'")
        assertEquals("<p>\"a\" -- b... 'c'</p>", pasted.saved())

        val composing = editorWith("<p></p>")
        Keyboard(composing).run { compose("don"); compose("don'"); compose("don't"); space("don't") }
        assertEquals("<p>don't&nbsp;</p>", composing.saved())
    }

    // Smart typography

    @Test
    fun `quotes, dashes and dots change as they are typed, and Backspace right after brings them back`() {
        val view = editorWith("<p></p>")
        Keyboard(view).commit("\"so\" -- it's... ")
        assertEquals("<p>“so” — it’s…&nbsp;</p>", view.saved())
        assertSpansAreClean(view)

        for (press in listOf<(NoteEditText) -> Unit>({ Keyboard(it).backspace() }, { Keyboard(it).key(KeyEvent.KEYCODE_DEL) })) {
            val undone = editorWith("<p>a</p>")
            undone.setSelection(1)
            Keyboard(undone).commit("--")
            assertEquals("<p>a—</p>", undone.saved())
            press(undone)
            assertEquals("<p>a--</p>", undone.saved())
            assertEquals(3, undone.selectionStart)
            Keyboard(undone).commit("b")
            assertEquals("<p>a--b</p>", undone.saved())
        }
    }

    // Alignment

    @Test
    fun `the button centres and clears, the keys set each side, and the lines move`() {
        val view = editorWith("<p>ab</p><h2>cd</h2><pre><code>ef</code></pre><p></p>")
        assertTrue(view.canAlign && !view.typingState.isCentred)
        view.toggleCenter()
        assertTrue(view.typingState.isCentred)
        val middle = view.layout.run { (getLineLeft(0) + getLineRight(0)) / 2 }
        assertTrue(abs(middle - view.layout.width / 2f) < 1.5f, "$middle of ${view.layout.width}")
        view.setSelection(4)
        Keyboard(view).ctrl(KeyEvent.KEYCODE_R, KeyEvent.META_SHIFT_ON)
        assertTrue(abs(view.layout.getLineRight(1) - view.layout.width) < 1.5f)
        assertEquals("<p style=\"text-align: center;\">ab</p><h2 style=\"text-align: right;\">cd</h2><pre><code>ef</code></pre><p></p>", view.saved())
        Keyboard(view).ctrl(KeyEvent.KEYCODE_J, KeyEvent.META_SHIFT_ON)
        assertEquals(NoteTextAlign.JUSTIFY, view.typingState.block.align)
        Keyboard(view).ctrl(KeyEvent.KEYCODE_L, KeyEvent.META_SHIFT_ON)
        assertEquals(0f, view.leftOf("cd"))
        view.setSelection(0)
        view.toggleCenter()
        assertEquals("<p>ab</p><h2 style=\"text-align: left;\">cd</h2><pre><code>ef</code></pre><p></p>", view.saved())
        assertEquals(0f, view.leftOf("ab"))
        view.setSelection(view.text.indexOf("ef"))
        assertFalse(view.canAlign)
        assertSpansAreClean(view)
        assertLayoutIsFresh(view)
    }

    @Test
    fun `an alignment stays with its own paragraph as text is typed, split and joined`() {
        val view = editorWith("<p>a</p><p style=\"text-align: center;\">b</p><p></p>")
        view.setSelection(3)
        Keyboard(view).run { commit("c"); enter(); commit("d") }
        val centred = "<p style=\"text-align: center;\">"
        assertEquals("<p>a</p>${centred}bc</p>${centred}d</p><p></p>", view.saved())
        assertSpansAreClean(view)
        assertLayoutIsFresh(view)
        view.setSelection(2)
        Keyboard(view).backspace()
        assertEquals("<p>abc</p>${centred}d</p><p></p>", view.saved())
        assertEquals(0f, view.leftOf("abc"))
        assertSpansAreClean(view)
        while (view.canUndo) view.undo()
        assertEquals("<p>a</p>${centred}b</p><p></p>", view.saved())
        assertSpansAreClean(view)
    }

    /** Android would give the paragraph before an empty last one its alignment. */
    @Test
    fun `an empty last paragraph does not align the one before it`() {
        val view = editorWith("<p>a</p><p style=\"text-align: center;\"></p>")
        assertEquals(0f, view.leftOf("a"))
        view.setSelection(2)
        Keyboard(view).commit("b")
        assertTrue(view.leftOf("b") > 100f && view.leftOf("a") == 0f)
        assertEquals("<p>a</p><p style=\"text-align: center;\">b</p>", view.saved())
    }

    @Test
    fun `left and right are the same sides for text that runs from the right`() {
        val hebrew = "\u05E9\u05DC\u05D5\u05DD"
        val view = editorWith("<p style=\"text-align: left;\">$hebrew</p><p style=\"text-align: right;\">$hebrew</p>")
        assertTrue(abs(view.layout.getLineLeft(0)) < 1.5f)
        assertTrue(abs(view.layout.getLineRight(1) - view.layout.width) < 1.5f)
    }

    // Items

    private val long = "<ul><li><p>one</p><p>two</p><blockquote><p>three</p><ol><li><p>four</p></li></ol></blockquote></li><li><p>five</p></li></ul><p>six</p>"

    @Test
    fun `what is in an item stands under its text, a quote and a list in it further in`() {
        val view = editorWith(long)
        val one = view.span("one").place.indent
        assertEquals(one, view.span("two").place.indent)
        assertEquals(one, view.span("five").place.indent)
        val quote = view.span("three").place
        assertEquals(listOf(one), quote.bars, "the bar is at the item's text")
        assertTrue(quote.indent > one)
        assertTrue(view.span("four").place.indent > quote.indent)
        assertEquals(1, view.span("three").place.quotesBelow)
        assertEquals(0, view.span("four").place.quotesBelow)
        // Paragraphs of one item sit together, as on the web.
        assertEquals(0, view.span("one").place.gap)
        assertSpansAreClean(view)
    }

    @Test
    fun `only an item's first paragraph has a marker`() {
        fun inkBeside(html: String, text: String): Int {
            val view = editorWith(html)
            val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
            view.draw(Canvas(bitmap))
            val line = view.layout.getLineForOffset(view.text.indexOf(text))
            val rows = view.totalPaddingTop + view.layout.getLineTop(line) until view.totalPaddingTop + view.layout.getLineBottom(line)
            return rows.sumOf { y -> (0 until view.span(text).place.indent - 1).count { bitmap.getPixel(it, y) ushr 24 != 0 } }
        }
        for (open in listOf("<ul>", "<ol>")) {
            val html = "$open<li><p>one</p><p>two</p></li></${open.drop(1)}<p></p>"
            assertTrue(inkBeside(html, "one") > 5, open)
            assertEquals(0, inkBeside(html, "two"), open)
        }
    }

    @Test
    fun `a ticked item fades all that is in it, and Check reaches it from any of its paragraphs`() {
        val view = editorWith("${tl(done("a", "<p>b</p><blockquote><p>c</p>${tl(task("d"))}</blockquote>"), task("e", lists = "<p>f</p>"))}<p></p>")
        assertEquals(listOf(1, 1, 1, 1, 0, 0), listOf("a", "b", "c", "d", "e", "f").map { view.span(it).ticked })
        view.setSelection(view.text.indexOf("f"))
        assertEquals(ListKind.TASK, view.typingState.block.innerList)
        assertTrue(view.performAccessibilityAction(R.id.toggle_task, null))
        assertEquals(1, view.span("f").ticked)
        view.setSelection(view.text.indexOf("b"))
        val info = view.createAccessibilityNodeInfo()
        assertTrue(info.actionList.any { it.id == R.id.toggle_task && it.label == "Uncheck" }, "${info.actionList.map(AccessibilityNodeInfo.AccessibilityAction::getLabel)}")
        assertSpansAreClean(view)
    }

    @Test
    fun `return, backspace, tab and a rule in an item`() {
        val view = editorWith(long)
        view.setSelection(view.text.indexOf("two") + 1)
        view.insertRule()
        assertTrue(view.saved().startsWith("<ul><li><p>one</p><p>t</p><hr><p>wo</p>"))
        view.undo()
        Keyboard(view).enter()
        assertTrue(view.saved().startsWith("<ul><li><p>one</p><p>t</p></li><li><p>wo</p><blockquote>"))
        Keyboard(view).backspace()
        assertTrue(view.typingState.block is EditorBlock.Paragraph)
        view.undo()
        view.undo()
        assertEquals(long, view.saved())
        view.setSelection(view.text.indexOf("six"))
        Keyboard(view).key(KeyEvent.KEYCODE_TAB)
        assertEquals(long.replace("<p>five</p></li></ul><p>six</p>", "<p>five</p><p>six</p></li></ul><p></p>"), view.saved())
        assertSpansAreClean(view)
        assertLayoutIsFresh(view)
    }

    // What Android gets wrong during an edit (`QuietEditable`)

    private fun lineStarts(view: EditText) = (0 until view.lineCount).map(view.layout::getLineStart)

    /**
     * While an edit is under way a block can start in the middle of a paragraph. The layout went on from
     * there, and lost what was before it on that line, and with the next change the line above.
     */
    @Test
    fun `a block that starts in the middle of a paragraph loses no line`() {
        val style = editorWith("<p></p>").style
        val view = showEditor { EditText(it).apply { setEditableFactory(QuietEditable.Factory) } }
        view.setText("one\ntwo\nthree\nfour")
        assertEquals(listOf(0, 4, 8, 14), lineStarts(view))
        val span = BlockSpan(EditorBlock.Paragraph(), style)
        view.text.setSpan(span, 5, 14, Spanned.SPAN_INCLUSIVE_EXCLUSIVE)
        view.text.insert(9, "x")
        assertEquals(listOf(0, 4, 8, 15), lineStarts(view))
        view.text.removeSpan(span)
        assertEquals(listOf(0, 4, 8, 15), lineStarts(view))
    }

    @Test
    fun `typing over several paragraphs loses no line`() {
        val html = "<p>first line</p><ol><li><p>one</p></li><li><p>two</p></li><li><p>three</p></li></ol><h2>five</h2><p>six</p><p>seven</p><ul><li><p></p></li></ul><p></p>"
        for (typed in listOf("x", "\n")) {
            val view = editorWith(html)
            view.setSelection(view.text.indexOf("wo"), view.text.indexOf("ven"))
            Keyboard(view).commit(typed)
            assertEquals(listOf(0) + view.text.indices.filter { view.text[it] == '\n' }.map { it + 1 }, lineStarts(view))
            assertLayoutIsFresh(view)
        }
    }

    /** Android's search for the paragraph's span missed it, and a save made the item a paragraph. */
    @Test
    fun `a letter typed in an empty item keeps the item`() {
        val html = "<h1></h1><p><br>ppp</p><ul><li><p>q</p><ol><li><p>word</p><ul><li><p></p><ol><li><p><u>s</u></p></li></ol></li><li><p><u>r</u></p></li></ul></li></ol></li><li><p>${a("<u>r</u>a.com")} <u>qword</u>s</p><ul><li><p></p><ul><li><p>r<u>f</u></p></li></ul></li></ul></li></ul><p></p>"
        val empty = editorWith(html).text.let { text -> text.indices.filter { text[it] == '\n' && it > 0 && text[it - 1] == '\n' } }
        assertTrue(empty.size > 2)
        for (at in empty) {
            val view = editorWith(html)
            view.setSelection(at)
            Keyboard(view).commit("x")
            assertEquals(html, view.html().replace(">x<", "><"), "at $at")
        }
    }
}
