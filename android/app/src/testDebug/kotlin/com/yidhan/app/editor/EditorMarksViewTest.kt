package com.yidhan.app.editor

import android.app.Activity
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.text.SpannableString
import android.text.Spanned
import android.text.TextPaint
import android.text.style.CharacterStyle
import android.text.style.StrikethroughSpan
import android.text.style.URLSpan
import android.text.style.UnderlineSpan
import android.view.KeyEvent
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.NoteOpening
import com.yidhan.core.editor.openNote
import com.yidhan.core.notehtml.EditableMark.BOLD
import com.yidhan.core.notehtml.EditableMark.CODE
import com.yidhan.core.notehtml.EditableMark.HIGHLIGHT
import com.yidhan.core.notehtml.EditableMark.STRIKE
import com.yidhan.core.notehtml.EditableMark.UNDERLINE
import com.yidhan.core.notehtml.HeadingLevel
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The marks of K8-3 and links, in the real text view. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h1300dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class EditorMarksViewTest {
    // Where nothing should happen

    @Test
    fun `the keyboard's own line under a word is never stored`() {
        fun underlined(text: String) = SpannableString(text).apply {
            setSpan(UnderlineSpan(), 0, length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE or Spanned.SPAN_COMPOSING)
            setSpan(UnderlineSpan(), 0, length, 0)
            setSpan(StrikethroughSpan(), 0, length, 0)
            setSpan(URLSpan("https://a.example"), 0, length, 0)
        }
        for (end in listOf<Keyboard.() -> Unit>({ finish() }, { connection.commitText(underlined("word"), 1) }, { enter() }, { space() })) {
            val view = editorWith("<p></p>")
            val keyboard = Keyboard(view)
            for (i in 1..4) keyboard.connection.setComposingText(underlined("word".take(i)), 1)
            // The line is there while the word is composing.
            assertTrue(view.text.getSpans(0, 4, UnderlineSpan::class.java).isNotEmpty())
            assertEquals(emptySet(), view.typingState.marks)
            assertNull(view.typingState.link)
            end(keyboard)
            view.settle()
            assertFalse(Regex("<[usa][ >]").containsMatchIn(view.saved()), view.text.toString())
            assertTrue(view.text.getSpans(0, 4, UnderlineSpan::class.java).isEmpty())
        }
    }

    @Test
    fun `a word taken over again keeps the line the writer chose, and gets no other`() {
        val html = "<p>one <u>two</u> three</p>"
        for (at in listOf(0 to 3, 4 to 7, 8 to 13)) {
            val view = editorWith(html)
            Keyboard(view).run { adopt(at.first, at.second); connection.setComposingText(view.text.substring(at.first, at.second), 1); finish() }
            assertEquals(EditorSave.Unchanged, view.takeSave())
        }
        // Switched on in the middle of a composing word, it takes only the letters after it.
        val view = editorWith("<p></p>")
        val keyboard = Keyboard(view)
        keyboard.compose("on")
        view.toggleMark(UNDERLINE)
        keyboard.compose("ce")
        keyboard.finish()
        assertEquals("<p>on<u>ce</u></p>", view.saved())
    }

    @Test
    fun `a tap on a link opens nothing and changes nothing`() {
        val view = editorWith("<p>${a("a link long enough to tap")}</p>")
        view.tap(view.totalPaddingLeft + view.layout.getPrimaryHorizontal(8), view.totalPaddingTop + view.layout.getLineBaseline(0) - 4f)
        settleLooper()
        assertNull(shadowOf(view.context as Activity).nextStartedActivity)
        assertEquals(EditorSave.Unchanged, view.takeSave())
    }

    @Test
    fun `a save of the dialog changes nothing once the note behind it is another`() {
        val view = editorWith("<p>${a("old")} words</p>")
        view.setSelection(1)
        val target = view.linkTarget()
        view.replaceNote((openNote("<p>x</p>") as NoteOpening.Editable).note)
        view.setLink("https://b.example/", target)
        view.setLink(null, target)
        assertEquals("x", view.text.toString())
        assertEquals(EditorSave.Unchanged, view.takeSave())
    }

    /** The caret is at the start of a note just shown, so a link there looks like the one the dialog is for. */
    @Test
    fun `nor when the other note has a link of the same address in the same place`() {
        val view = editorWith("<p>${a("one")} words</p>")
        val target = view.linkTarget()
        view.replaceNote((openNote("<p>${a("two")} words</p>") as NoteOpening.Editable).note)
        view.setLink("https://b.example/", target)
        view.setLink(null, target)
        assertEquals(EditorSave.Unchanged, view.takeSave())
        view.setLink("https://b.example/", view.linkTarget())
        assertEquals("<p>${a("two", "https://b.example/")} words</p>", view.saved())
    }

    @Test
    fun `a word that ends for the dialog can be saved, though the dialog changes nothing`() {
        val view = editorWith("<p></p>")
        Keyboard(view).compose("word")
        var edits = 0
        view.onEdit = { edits++ }
        view.linkTarget()
        assertEquals(1, edits)
        assertEquals("<p>word</p>", view.saved())
        view.linkTarget()
        assertEquals(1, edits)
    }

    @Test
    fun `the right arrow is a plain arrow anywhere but after code or a link that ends a paragraph`() {
        val view = editorWith("<p>${a("ab")}c</p><p><code>d</code></p>")
        for (at in listOf(0, 1, 2, 3)) {
            view.setSelection(at)
            Keyboard(view).key(KeyEvent.KEYCODE_DPAD_RIGHT)
            assertEquals(at + 1, view.selectionStart)
        }
        assertEquals(EditorSave.Unchanged, view.takeSave())
        view.setSelection(5)
        Keyboard(view).run { key(KeyEvent.KEYCODE_DPAD_RIGHT); commit("x") }
        assertEquals("<p>${a("ab")}c</p><p><code>d</code> x</p>", view.saved())
    }

    // Editing

    @Test
    fun `the keys of the web's editor switch marks and open the dialog`() {
        val view = editorWith("<p>word</p>")
        view.selectAll()
        fun saved(key: Int, meta: Int = 0) = Keyboard(view).ctrl(key, meta).let { view.saved() }
        assertEquals("<p><u>word</u></p>", saved(KeyEvent.KEYCODE_U))
        assertEquals("<p><s><u>word</u></s></p>", saved(KeyEvent.KEYCODE_S, KeyEvent.META_SHIFT_ON))
        assertEquals("<p><s><u><mark>word</mark></u></s></p>", saved(KeyEvent.KEYCODE_H, KeyEvent.META_SHIFT_ON))
        assertEquals(setOf(UNDERLINE, STRIKE, HIGHLIGHT), view.typingState.marks)
        assertEquals("<p><code>word</code></p>", saved(KeyEvent.KEYCODE_E))
        var opened = 0
        view.onLinkKey = { opened++ }
        Keyboard(view).ctrl(KeyEvent.KEYCODE_K)
        assertEquals(1, opened)
        repeat(4) { view.undo() }
        assertEquals("<p>word</p>", view.saved())
        assertSpansAreClean(view)
    }

    @Test
    fun `an address links itself after a space the keyboard sends, alone or with the word`() {
        for (send in listOf<Keyboard.() -> Unit>(
            { type("example.com x"); finish() }, { commit("example.com x") }, { compose("example.co"); connection.commitText("example.com ", 1); commit("x") },
        )) {
            val view = editorWith("<p></p>")
            send(Keyboard(view))
            assertEquals("<p>${a("example.com", "http://example.com")} x</p>", view.saved())
            assertSpansAreClean(view)
        }
    }

    @Test
    fun `neighbouring links and a new address inside one stay whole`() {
        val view = editorWith("<p>${a("one")}${a("two", "https://b.example")}</p>")
        view.setSelection(1)
        assertEquals("https://a.example", view.linkTarget().href)
        view.setLink("https://c.example/", view.linkTarget())
        assertEquals("<p>${a("one", "https://c.example/")}${a("two", "https://b.example")}</p>", view.saved())
        assertSpansAreClean(view)
        view.setSelection(2, 5)
        view.setLink("https://d.example/", view.linkTarget())
        assertEquals("<p>${a("on", "https://c.example/")}${a("etw", "https://d.example/")}${a("o", "https://b.example")}</p>", view.saved())
        assertSpansAreClean(view)
        view.undo()
        view.undo()
        assertEquals("<p>${a("one")}${a("two", "https://b.example")}</p>", view.saved())
    }

    // Drawing

    /** The paint Android draws the character at [at] with: the view's, then each span in Android's order. */
    private fun NoteEditText.paintAt(at: Int) = TextPaint(paint).also { paint ->
        paint.color = currentTextColor
        text.getSpans(at, at + 1, CharacterStyle::class.java).forEach { it.updateDrawState(paint) }
    }

    @Test
    fun `a mark adds to what a ticked item and a heading set, whichever came first`() {
        val view = editorWith("${tl(done("a ${a("b")} <u>c</u> <s>d</s>"))}<h1><code>e</code> ${a("f")}</h1><p></p>")
        val plain = view.paintAt(0)
        assertTrue(plain.isStrikeThruText)
        val faded = plain.alpha
        assertTrue(faded in 150..155)
        fun check() {
            val link = view.paintAt(2)
            assertTrue(link.isStrikeThruText && link.isUnderlineText)
            assertEquals(faded, link.alpha)
            assertEquals(view.style.colors.link and 0xFFFFFF, link.color and 0xFFFFFF)
            assertTrue(view.paintAt(4).run { isUnderlineText && isStrikeThruText && color == plain.color })
            assertEquals((faded * 0.7f).toInt(), view.paintAt(6).alpha, "struck once more by the writer")
            val heading = view.paintAt(9)
            assertEquals(view.style.colors.heading, heading.color)
            assertEquals(heading.textSize * 0.9f, view.paintAt(8).textSize, 0.01f)
            assertEquals(view.style.colors.link, view.paintAt(10).color)
        }
        check()
        // A block put on again comes after the marks in Android's own order.
        view.setSelection(0)
        view.toggleTask(0)
        view.toggleTask(0)
        view.setSelection(8)
        view.setParagraph()
        view.toggleHeading(HeadingLevel.ONE)
        check()
    }

    @Test
    fun `the colour behind highlighted words and code is as tall as the letters, and moves with them`() {
        val view = editorWith("<p>a <mark>b</mark></p><p><code>c</code> d</p>")
        fun painted(color: Int): List<Int> {
            val bitmap = Bitmap.createBitmap(view.width, view.height, Bitmap.Config.ARGB_8888)
            view.draw(Canvas(bitmap))
            return (0 until view.height).filter { y -> (0 until view.width).any { bitmap.getPixel(it, y) == color } }
        }
        fun letters(line: Int) = (view.totalPaddingTop + view.layout.getLineBaseline(line)).let { it + view.style.line(EditorBlock.Paragraph()).ascent until it + view.style.line(EditorBlock.Paragraph()).descent }
        assertEquals(letters(0).toList(), painted(Color.YELLOW))
        assertEquals(letters(1).toList(), painted(Color.LTGRAY))
        view.setSelection(0)
        Keyboard(view).enter()
        settleLooper()
        assertEquals(letters(1).toList(), painted(Color.YELLOW))
        view.setSelection(3, 4)
        view.toggleMark(HIGHLIGHT)
        settleLooper()
        assertEquals(emptyList(), painted(Color.YELLOW))
    }

    @Test
    fun `many marks in a long note do not slow the caret`() {
        val view = editorWith("<p>some <mark>highlighted</mark> words and <code>code</code> in a line that wraps on to a second one</p>".repeat(400))
        val canvas = Canvas(Bitmap.createBitmap(view.width, 600, Bitmap.Config.ARGB_8888))
        fun time(times: Int, run: () -> Unit) = System.nanoTime().let { start -> repeat(times) { run() }; (System.nanoTime() - start) / 1000 / times }
        view.draw(canvas)
        view.setSelection(3)
        val keyboard = Keyboard(view)
        val blink = time(50) { view.draw(canvas) }
        val letter = time(20) { keyboard.commit("x"); view.draw(canvas) }
        // Recorded, not asserted: this computer is not a phone.
        println("EDITOR 800 marks, µs per draw: caret $blink, letter $letter")
    }

    @Test
    fun `code and a link do not change the height of a line`() {
        fun heights(html: String) = editorWith(html).layout.run { (0 until lineCount).map { getLineBottom(it) - getLineTop(it) } }
        assertEquals(heights("<p>a</p><h1>b</h1><p>c</p>"), heights("<p><code>a</code></p><h1>${a("b")}</h1><p><mark>c</mark></p>"))
    }

    @Test
    fun `cut and paste keep links and marks`() {
        val html = "<p>x ${a("on<strong>e</strong>")} <s>two</s> <code>c</code></p>"
        val view = editorWith(html)
        view.setSelection(2, view.length())
        Keyboard(view).run { cut(); paste() }
        assertEquals(EditorSave.Unchanged, view.takeSave())
        assertSpansAreClean(view)
        view.setSelection(0, 1)
        Keyboard(view).paste("https://b.example/x")
        assertEquals("<p>${a("x", "https://b.example/x")} ${html.substringAfter("<p>x ")}", view.saved())
        assertEquals(0 to 1, view.selectionStart to view.selectionEnd)
        view.toggleMark(BOLD)
        view.toggleMark(CODE)
        assertTrue(view.saved().startsWith("<p><code>x</code> "))
    }
}
