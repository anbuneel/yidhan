package com.yidhan.app.editor

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.text.TextPaint
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.accessibility.AccessibilityNodeInfo
import com.yidhan.app.R
import com.yidhan.core.editor.EditorCommandCopy
import com.yidhan.core.editor.EditorSave
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Task boxes on a real `EditText`: touch, look and the screen reader. The rules are tested in `core`. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h1300dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class EditorChecklistViewTest {
    private val long = "words that run on ".repeat(5) + "end"

    // Where a touch must not tick

    @Test
    fun `a touch anywhere but on a box ticks nothing`() {
        val html = "<p>x</p>${tl(task(long), done("b"))}<ul><li><p>c</p></li></ul><p>end</p>"
        val view = editorWith(html)
        var edits = 0
        view.onEdit = { edits++ }
        val (x, y) = view.box(2)
        val words = view.layout.getPrimaryHorizontal(2) + view.totalPaddingLeft
        view.tap(words + 1, y)
        assertTrue(view.selectionStart in 2..3, "the caret goes to the words")
        // Beside the item's second line, the paragraph above, the bullet below and the empty page.
        val second = view.layout.getLineBaseline(view.layout.getLineForOffset(2) + 1).toFloat() + view.totalPaddingTop
        view.tap(x, second)
        view.tap(x, view.totalPaddingTop + 5f)
        view.tap(x, view.box(view.text.indexOf("c\n")).second)
        view.tap(x, view.height - 2f)
        // Down on a box and up on the next one, or on the words. Down on the words and up on a box.
        view.tap(x, y, view.box(view.text.indexOf("b\n")))
        view.tap(x, y, words + 30 to y)
        view.tap(words + 30, y, x to y)
        // The page scrolls away under the finger.
        view.tap(x, y, x to y + 3, last = MotionEvent.ACTION_CANCEL)
        assertEquals(EditorSave.Unchanged, view.takeSave())
        assertFalse(view.canUndo)
        assertEquals(0, edits)
    }

    @Test
    fun `the space under the last item is not its box`() {
        val view = editorWith("${tl(task("a"))}<h1>b</h1>")
        val (x, _) = view.box(0)
        view.tap(x, view.totalPaddingTop + view.layout.getLineBottom(0) - 2f)
        assertEquals(EditorSave.Unchanged, view.takeSave())
    }

    // Ticking

    @Test
    fun `a tap on a box ticks it, and moves neither the caret nor the focus`() {
        val view = editorWith("${tl(task("a", lists = tl(done("b"))), task("c"))}<p>end</p>")
        view.setSelection(6, 8)
        view.clearFocus()
        val focused = view.isFocused
        view.tapBox(2)
        view.tapBox(4)
        assertEquals("${tl(task("a", lists = tl(task("b"))), done("c"))}<p>end</p>", view.saved())
        assertEquals(6 to 8, view.selectionStart to view.selectionEnd)
        assertEquals(focused, view.isFocused)
        assertSpansAreClean(view)
        assertLayoutIsFresh(view)
        view.undo()
        assertEquals("${tl(task("a", lists = tl(task("b"))), task("c"))}<p>end</p>", view.saved())
        assertEquals(6 to 8, view.selectionStart to view.selectionEnd)
    }

    @Test
    fun `the target reaches the edge of the page`() {
        val view = editorWith("${tl(task("a"))}<p></p>").apply { setPadding(20, 24, 20, 24) }
        settleLooper()
        view.tap(8f, view.box(0).second)
        assertEquals("${tl(done("a"))}<p></p>", view.saved())
    }

    @Test
    fun `return after a ticked item and typing go on in one with an empty box`() {
        val view = editorWith("${tl(done("a"))}<p></p>").apply { setSelection(1) }
        Keyboard(view).run { enter(); type("b"); finish() }
        assertEquals("${tl(done("a"), task("b"))}<p></p>", view.saved())
        assertSpansAreClean(view)
    }

    @Test
    fun `backspace takes a bullet into the checklist above, and the caret with it`() {
        for (byKey in listOf(true, false)) {
            val view = editorWith("${tl(done("ab"))}<ul><li><p>cd</p></li></ul><p></p>").apply { setSelection(3) }
            if (byKey) Keyboard(view).key(KeyEvent.KEYCODE_DEL) else Keyboard(view).backspace()
            assertEquals("${tl(done("abcd"))}<p></p>", view.saved())
            assertEquals(2, view.selectionStart)
            assertSpansAreClean(view)
            view.undo()
            assertEquals("${tl(done("ab"))}<ul><li><p>cd</p></li></ul><p></p>", view.saved())
        }
    }

    // Look

    private fun NoteEditText.paint(at: Int) = TextPaint().also { paint ->
        paint.color = Color.BLACK
        text.getSpans(at, at + 1, BlockSpan::class.java).single().updateDrawState(paint)
    }

    @Test
    fun `ticked words are struck through and faded, once for each ticked item they are in`() {
        val view = editorWith("${tl(done("a", tl(done("b", "<ul><li><p>c</p></li></ul>"), task("d"))), task("e"))}<p>f</p>")
        fun look() = (0..10 step 2).map { view.paint(it).run { isStrikeThruText to alpha } }
        assertEquals(listOf(true to 153, true to 92, true to 92, true to 153, false to 255, false to 255), look())
        view.tapBox(0)
        assertEquals(listOf(false to 255, true to 153, true to 153, false to 255, false to 255, false to 255), look())
        assertSpansAreClean(view)
    }

    @Test
    fun `a box is filled when ticked, and drawn again after a tap`() {
        val view = editorWith("${tl(task("a"))}<p></p>")
        fun middle(): Int {
            settleLooper()
            val picture = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888).also { view.draw(Canvas(it)) }
            // Left of the check, inside the outline.
            return view.box(0).let { (x, y) -> picture.getPixel((x - view.style.boxSize * 0.32f).toInt(), (y - view.style.boxSize * 0.2f).toInt()) }
        }
        assertEquals(0, middle() ushr 24)
        view.tapBox(0)
        assertEquals(EditorSelfCheck.COLORS.accent, middle())
    }

    /** `ListViews.kt`: a box of 17.6 and a gap of 8 in 19.2, a checklist in a checklist set in by 20 more. */
    @Test
    fun `items are set in and spaced as in the reader`() {
        val view = editorWith("${tl(task("a", lists = tl(task("b"), task("c"))), task("d", lists = "<ul><li><p>e</p></li></ul>"), task("f"))}<p>g</p>")
        val em = view.style.em
        fun left(at: Int) = view.layout.getPrimaryHorizontal(at)
        assertEquals(em * 25.6f / 19.2f, left(0), 1.5f)
        assertEquals(em * (2 * 25.6f + 20) / 19.2f, left(2), 2.5f)
        assertEquals(em * 45.6f / 19.2f, left(8), 2.5f)
        fun gap(line: Int) = view.layout.run { getLineBottom(line) - getLineTop(line) } - 1.65f * em
        for ((line, gap) in listOf(4f, 5.6f, 5.6f, 12f, 12f, 19.2f).withIndex()) assertEquals(em * gap / 19.2f, gap(line), 1.5f, "line $line")
    }

    // The screen reader

    private fun NoteEditText.taskAction() = AccessibilityNodeInfo.obtain().let { info ->
        onInitializeAccessibilityNodeInfo(info)
        info.actionList.singleOrNull { it.id == R.id.toggle_task }?.label?.toString()
    }

    @Test
    fun `the screen reader can tick the item with the caret, and nothing else`() {
        val view = editorWith("<p>x</p>${tl(task("a"))}<ul><li><p>b</p></li></ul><p></p>")
        assertNull(view.taskAction())
        view.setSelection(4)
        assertNull(view.taskAction())
        view.setSelection(2)
        assertEquals(EditorCommandCopy.CHECK, view.taskAction())
        assertTrue(view.performAccessibilityAction(R.id.toggle_task, null))
        assertEquals(EditorCommandCopy.UNCHECK, view.taskAction())
        assertEquals("<p>x</p>${tl(done("a"))}<ul><li><p>b</p></li></ul><p></p>", view.saved())
    }
}
