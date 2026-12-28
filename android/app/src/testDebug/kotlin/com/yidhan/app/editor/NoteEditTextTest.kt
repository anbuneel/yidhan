package com.yidhan.app.editor

import android.graphics.Typeface
import android.os.Bundle
import android.os.Parcelable
import android.text.Selection
import android.text.SpannableString
import android.text.style.BulletSpan
import android.text.style.StyleSpan
import android.text.style.UnderlineSpan
import android.util.SparseArray
import android.view.KeyEvent
import android.view.inputmethod.CorrectionInfo
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.NoteOpening
import com.yidhan.core.editor.openNote
import com.yidhan.core.notehtml.EditableMark.BOLD
import com.yidhan.core.notehtml.EditableMark.ITALIC
import com.yidhan.core.notehtml.HeadingLevel
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h1300dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class NoteEditTextTest {
    // Where nothing should happen

    @Test
    fun `loading, tapping, selecting and a mark with nothing typed change nothing and tell no one`() {
        val view = editorWith("<h2>Title</h2><p>one <strong>two</strong> <em>three</em></p><h1>end</h1>")
        var edits = 0
        view.onEdit = { edits++ }
        for (i in 0..view.length()) view.setSelection(i)
        view.toggleMark(BOLD)
        view.selectAll()
        view.clearFocus()
        view.requestFocus()
        view.settle()
        view.undo()
        assertEquals(EditorSave.Unchanged, view.takeSave())
        assertEquals(0, edits)
    }

    @Test
    fun `the note's words do not go into Android's saved state`() {
        val view = editorWith("<p>secret</p>").apply { id = 1 }
        Keyboard(view).compose("more")
        val state = SparseArray<Parcelable>()
        view.saveHierarchyState(state)
        assertEquals(0, state.size())
        assertFalse(Bundle().apply { putSparseParcelableArray("views", state) }.toString().contains("secret"))
    }

    @Test
    fun `a composing word is not saved, and is once it ends`() {
        val view = editorWith("<p>one x</p>")
        view.setSelection(4)
        val keyboard = Keyboard(view)
        keyboard.compose("two")
        assertEquals(EditorSave.Composing, view.takeSave())
        var edits = 0
        view.onEdit = { edits++ }
        // The same letters, committed. The text does not change, but it can be saved now.
        keyboard.connection.commitText("two", 1)
        assertEquals(1, edits)
        assertEquals("<p>one twox</p>", view.saved())
        assertEquals(EditorSave.Unchanged, view.takeSave())
    }

    @Test
    fun `the keyboard's own styles never become marks`() {
        val view = editorWith("<p></p>")
        val styled = SpannableString("hi").apply {
            setSpan(StyleSpan(Typeface.BOLD), 0, 2, 0)
            setSpan(UnderlineSpan(), 0, 2, 0)
            setSpan(BulletSpan(), 0, 2, 0)
        }
        Keyboard(view).connection.commitText(styled, 1)
        assertEquals("<p>hi</p>", view.saved())
        assertEquals(0, view.text.getSpans(0, 2, StyleSpan::class.java).size)
        assertEquals(0, view.text.getSpans(0, 2, BulletSpan::class.java).size)
    }

    // What the line over the note goes by

    @Test
    fun `the version goes up with what is on screen, and with nothing else`() {
        val view = editorWith("<p>one two</p>")
        val keyboard = Keyboard(view)
        fun changes(what: () -> Unit): Boolean {
            val before = view.version
            what()
            return view.version != before
        }
        for (what in listOf<() -> Unit>(
            { view.setSelection(3) },
            { view.setSelection(0, 3) },
            { view.setSelection(7) },
            { view.toggleMark(BOLD); view.toggleMark(BOLD) },
            // The keyboard takes over a word, sends it again and lets it go.
            { keyboard.adopt(4, 7); keyboard.connection.setComposingText("two", 1); keyboard.finish() },
            { view.settle() },
            { view.saved() },
        )) assertFalse(changes(what))
        for (what in listOf<() -> Unit>(
            { keyboard.commit("x") },
            { keyboard.compose("y") },
            { keyboard.space() },
            { keyboard.backspace() },
            // As long as before, and shorter with the same letters after it.
            { view.text.replace(0, 1, "O") },
            { view.text.replace(0, 7, "aaa") },
            { view.text.delete(0, 1) },
            { view.setSelection(0, 2); view.toggleMark(BOLD) },
            { view.toggleHeading(HeadingLevel.TWO) },
            { view.undo() },
            { view.redo() },
            { view.replaceNote((openNote("<p>new</p>") as NoteOpening.Editable).note) },
        )) assertTrue(changes(what))
    }

    // Composing, and autocorrect

    @Test
    fun `composing across a boundary keeps each letter's mark`() {
        val view = editorWith("<p>he<strong>llo</strong> world</p>")
        val keyboard = Keyboard(view)
        keyboard.adopt(0, 5)
        keyboard.compose("s")
        keyboard.connection.setComposingText("hel", 1)
        keyboard.space("hel")
        assertEquals("<p>he<strong>l </strong>&nbsp;world</p>", view.saved())
        val other = editorWith("<p><strong>he</strong>llo</p>")
        Keyboard(other).run { adopt(0, 5); compose("s"); finish() }
        assertEquals("<p><strong>he</strong>llos</p>", other.saved())
    }

    @Test
    fun `bold switched on in the middle of a composing word`() {
        val view = editorWith("<p></p>")
        val keyboard = Keyboard(view)
        keyboard.compose("he")
        view.toggleMark(BOLD)
        keyboard.compose("llo")
        view.toggleMark(BOLD)
        keyboard.compose("s")
        keyboard.space()
        assertEquals("<p>he<strong>llo</strong>s&nbsp;</p>", view.saved())
    }

    @Test
    fun `a bold switched on and then left behind does not apply elsewhere`() {
        val view = editorWith("<p>one two</p>")
        view.setSelection(3)
        view.toggleMark(BOLD)
        assertEquals(setOf(BOLD), view.typingState.marks)
        view.setSelection(7)
        Keyboard(view).run { compose("s"); finish() }
        assertEquals("<p>one twos</p>", view.saved())
    }

    @Test
    fun `return keeps bold on for a composed word in the new paragraph`() {
        val view = editorWith("<p><strong>bold</strong></p>")
        view.setSelection(4)
        Keyboard(view).run { enter(); compose("too"); finish() }
        assertEquals("<p><strong>bold</strong></p><p><strong>too</strong></p>", view.saved())
    }

    @Test
    fun `autocorrect keeps a bold word bold and its neighbours plain`() {
        val view = editorWith("<p>see &nbsp;now</p>")
        view.setSelection(4)
        view.toggleMark(BOLD)
        val keyboard = Keyboard(view)
        keyboard.compose("teh")
        keyboard.connection.commitCorrection(CorrectionInfo(4, "teh", "the"))
        keyboard.connection.commitText("the", 1)
        assertEquals("<p>see <strong>the</strong>&nbsp;now</p>", view.saved())
    }

    @Test
    fun `a correction that deletes the word and commits another keeps its marks, in one undo step`() {
        val view = editorWith("<p>see x</p>")
        view.setSelection(4)
        view.toggleMark(BOLD)
        val keyboard = Keyboard(view)
        keyboard.commit("teh")
        keyboard.correct("teh", "the")
        assertEquals("<p>see <strong>the </strong>x</p>", view.saved())
        view.undo()
        assertEquals("<p>see <strong>teh</strong>x</p>", view.saved())
        view.undo()
        assertEquals("<p>see x</p>", view.saved())
        view.redo()
        view.redo()
        assertEquals("<p>see <strong>the </strong>x</p>", view.saved())
    }

    @Test
    fun `a word deleted and another typed after it is not a correction`() {
        val view = editorWith("<p>see <strong>teh</strong></p>")
        view.setSelection(7)
        val keyboard = Keyboard(view)
        keyboard.connection.deleteSurroundingText(3, 0)
        keyboard.commit("x")
        assertEquals("<p>see x</p>", view.saved())
        view.undo()
        assertEquals("<p>see&nbsp;</p>", view.saved())
    }

    @Test
    fun `a delete and an insert in one batch are a replacement`() {
        val view = editorWith("<p>see <strong>teh</strong> x</p>")
        view.setSelection(7)
        Keyboard(view).connection.run {
            beginBatchEdit()
            deleteSurroundingText(3, 0)
            commitText("the", 1)
            endBatchEdit()
        }
        assertEquals("<p>see <strong>the</strong> x</p>", view.saved())
        view.undo()
        assertEquals(EditorSave.Html("<p>see <strong>teh</strong> x</p>"), view.takeSave())
    }

    @Test
    fun `a longer or shorter correction, in one call with its space`() {
        val view = editorWith("<p><strong>recieve</strong></p><p><em>definately</em></p>")
        val keyboard = Keyboard(view)
        keyboard.adopt(0, 7)
        keyboard.connection.commitText("receive ", 1)
        keyboard.adopt(9, 19)
        keyboard.connection.commitText("definitely", 1)
        assertEquals("<p><strong>receive&nbsp;</strong></p><p><em>definitely</em></p>", view.saved())
    }

    @Test
    @Config(sdk = [35], qualifiers = "w400dp-h1300dp-mdpi")
    fun `autocorrect after the fact, through replaceText`() {
        val view = editorWith("<p>a <strong>teh</strong> b <strong>c</strong></p>")
        view.setSelection(view.length())
        Keyboard(view).connection.replaceText(2, 5, "the", 1, null)
        assertEquals("<p>a <strong>the</strong> b <strong>c</strong></p>", view.saved())
    }

    // Blocks and hard breaks

    @Test
    fun `select all then type leaves one block of the first kind, and undo brings everything back`() {
        val html = "<h1>Title</h1><p>one <strong>two</strong><br>three</p><h2>c</h2><p></p>"
        val view = editorWith(html)
        view.selectAll()
        Keyboard(view).run { compose("new"); finish() }
        assertSpansAreClean(view)
        assertEquals("<h1>new</h1><p></p>", view.saved())
        view.undo()
        assertEquals(html, view.saved())
    }

    @Test
    fun `select all then delete, by key and by keyboard`() {
        for (byKey in listOf(true, false)) {
            val view = editorWith("<h1>one <strong>two</strong></h1><p>a</p>")
            view.selectAll()
            if (byKey) Keyboard(view).key(KeyEvent.KEYCODE_DEL) else Keyboard(view).connection.commitText("", 1)
            assertSpansAreClean(view)
            assertEquals("<p></p>", view.saved())
        }
    }

    @Test
    fun `return and shift return as key events`() {
        val view = editorWith("<h1>ab</h1><p></p>")
        view.setSelection(1)
        Keyboard(view).key(KeyEvent.KEYCODE_ENTER, KeyEvent.META_SHIFT_ON)
        assertEquals("<h1>a<br>b</h1><p></p>", view.saved())
        view.setSelection(3)
        Keyboard(view).key(KeyEvent.KEYCODE_ENTER)
        assertEquals("<h1>a<br>b</h1><p></p><p></p>", view.saved())
    }

    @Test
    fun `a hard break in the middle of a composing word`() {
        val view = editorWith("<p></p>")
        Keyboard(view).compose("one")
        view.insertHardBreak()
        Keyboard(view).run { compose("two"); finish() }
        assertEquals("<p>one<br>two</p>", view.saved())
    }

    @Test
    fun `backspace at a heading's start, and over a hard break`() {
        val view = editorWith("<p></p><h1>a<br>b</h1><p></p>")
        view.setSelection(1)
        Keyboard(view).backspace()
        assertEquals("<h1>a<br>b</h1><p></p>", view.saved())
        view.setSelection(2)
        Keyboard(view).backspace()
        assertEquals("<h1>ab</h1><p></p>", view.saved())
        assertSpansAreClean(view)
    }

    @Test
    fun `a heading made in an empty last paragraph is drawn as one`() {
        val view = editorWith("<p>a</p><p></p>")
        view.setSelection(2)
        view.layoutIn(600)
        val plain = view.layout.run { getLineBottom(1) - getLineTop(1) }
        view.toggleHeading(HeadingLevel.ONE)
        view.layoutIn(600)
        assertTrue(view.layout.run { getLineBottom(1) - getLineTop(1) } > plain * 1.3)
        assertEquals("<p>a</p><h1></h1><p></p>", view.saved())
    }

    @Test
    fun `marks apply to a selection made backwards`() {
        val view = editorWith("<p>one</p><p>two</p>")
        Selection.setSelection(view.text, 6, 1)
        view.toggleMark(BOLD)
        view.toggleHeading(HeadingLevel.TWO)
        assertEquals("<h2>o<strong>ne</strong></h2><h2><strong>tw</strong>o</h2><p></p>", view.saved())
    }

    // Undo

    @Test
    fun `undo takes back a correction, then the word, and redo returns them`() {
        val view = editorWith("<p>one x</p>")
        view.setSelection(4)
        view.toggleMark(BOLD)
        val keyboard = Keyboard(view)
        keyboard.compose("teh")
        keyboard.space("the")
        view.undo()
        assertEquals("<p>one <strong>teh</strong>x</p>", view.saved())
        view.undo()
        assertEquals("<p>one x</p>", view.saved())
        view.redo()
        view.redo()
        assertEquals("<p>one <strong>the </strong>x</p>", view.saved())
    }

    @Test
    fun `undo from the keyboard's button and from Ctrl+Z, and redo from Ctrl+Shift+Z`() {
        val html = "<p>one <strong>two</strong></p><h1>a<br>b</h1><p></p>"
        for (byKey in listOf(false, true)) {
            val view = editorWith(html)
            view.setSelection(4, 10)
            val keyboard = Keyboard(view)
            keyboard.connection.commitText("", 1)
            val deleted = view.saved()
            if (byKey) keyboard.ctrl(KeyEvent.KEYCODE_Z) else keyboard.connection.performContextMenuAction(android.R.id.undo)
            assertEquals(html, view.saved())
            assertEquals(4 to 10, view.selectionStart to view.selectionEnd)
            if (byKey) keyboard.ctrl(KeyEvent.KEYCODE_Z, KeyEvent.META_SHIFT_ON) else keyboard.connection.performContextMenuAction(android.R.id.redo)
            assertEquals(deleted, view.saved())
        }
    }

    @Test
    fun `undo in the middle of a composing word leaves nothing composing`() {
        val view = editorWith("<p>one</p>")
        view.setSelection(3)
        Keyboard(view).compose("two")
        view.undo()
        assertEquals(EditorSave.Unchanged, view.takeSave())
        // Android gives the keyboard a new connection after restartInput.
        Keyboard(view).run { compose("x"); finish() }
        assertEquals("<p>onex</p>", view.saved())
    }

    @Test
    fun `another version of the note replaces the text, the undo steps and the baseline`() {
        val view = editorWith("<p>old</p>")
        Keyboard(view).compose("x")
        view.replaceNote((openNote("<h1>new</h1>") as NoteOpening.Editable).note)
        assertEquals(EditorSave.Unchanged, view.takeSave())
        assertFalse(view.canUndo)
        assertEquals("new", view.text.toString())
        assertSpansAreClean(view)
    }

    // Unicode

    @Test
    fun `emoji and combining letters stay whole`() {
        val view = editorWith("<p>a👍🏽 cafe\u0301</p>")
        val keyboard = Keyboard(view)
        view.setSelection(view.length())
        keyboard.key(KeyEvent.KEYCODE_DEL)
        view.setSelection(5)
        keyboard.key(KeyEvent.KEYCODE_DEL)
        assertEquals("<p>a cafe</p>", view.saved())
        keyboard.connection.setSelection(1, 1)
        keyboard.connection.setComposingText("👍", 1)
        keyboard.connection.setComposingText("👎", 1)
        keyboard.finish()
        assertEquals("<p>a👎 cafe</p>", view.saved())
    }

    @Test
    fun `a keyboard that deletes half an emoji deletes all of it`() {
        val view = editorWith("<p>a👍b👍c</p>")
        view.setSelection(3)
        Keyboard(view).connection.deleteSurroundingText(1, 0)
        assertEquals("<p>ab👍c</p>", view.saved())
        view.setSelection(2)
        Keyboard(view).connection.deleteSurroundingText(0, 1)
        assertEquals("<p>abc</p>", view.saved())
    }

    // Layout

    private val long = (1..400).joinToString("") {
        if (it % 5 == 0) "<h3>Part <em>$it</em></h3>" else "<p>Line $it of a long <strong>note</strong>, with some words in it.</p>"
    }

    @Test
    fun `lines, headings and gaps have the reader's heights`() {
        val view = editorWith("<p>a</p><p>b<br>c</p><h1>d</h1><p>e</p>")
        val heights = view.layout.run { (0 until lineCount).map { getLineBottom(it) - getLineTop(it) } }
        val em = 17f
        val line = 1.65f * em
        // Android adds no spacing below the last line of all.
        val expected = listOf(line + em, line, line + em, 32 * 1.21f + (32 / 19.2f - 1) * em + em, line - view.lineSpacingExtra)
        for ((want, got) in expected.zip(heights)) assertEquals(want, got.toFloat(), 1.5f, "$expected, got $heights")
        // A mark at the end of a line, or an emoji, does not change its height.
        val marked = editorWith("<p><strong>a</strong></p><p>b 👍<br><em>c</em></p><h1><em>d</em></h1><p>e</p>")
        assertEquals(heights, marked.layout.run { (0 until lineCount).map { getLineBottom(it) - getLineTop(it) } })
    }

    @Test
    fun `the layout is right after edits near the top of a long note`() {
        val view = editorWith(long)
        val keyboard = Keyboard(view)
        view.setSelection(0)
        keyboard.enter()
        keyboard.compose("several words that wrap onto another line of the note")
        keyboard.enter()
        view.toggleHeading(HeadingLevel.ONE)
        keyboard.compose("Heading")
        view.setSelection(60, 900)
        view.toggleMark(ITALIC)
        keyboard.connection.setSelection(400, 700)
        keyboard.connection.commitText("", 1)
        view.undo()
        assertLayoutIsFresh(view)
    }

    @Test
    fun `the layout of a long note is watched quietly`() {
        val view = editorWith(long)
        val plain = showEditor { EditText(it) }.apply { setText(view.text.toString()) }
        fun time(of: EditText): Long {
            of.setSelection(30)
            val keyboard = Keyboard(of)
            repeat(20) { keyboard.compose("warm"); keyboard.space() }
            val start = System.nanoTime()
            repeat(20) { keyboard.compose("word"); keyboard.space() }
            return (System.nanoTime() - start) / 120_000
        }
        // Recorded, not asserted: this computer is not a phone.
        println("EDITOR long note, ${view.length()} characters, µs per change: editor ${time(view)}, plain EditText ${time(plain)}")
        // QuietEditable makes it fast. If Android renames this class, it stops working.
        val watchers = Class.forName("android.text.DynamicLayout\$ChangeWatcher")
        assertEquals(1, view.text.getSpans(0, view.length(), watchers).size)
    }

    // Anything at all

    @Test
    fun `random keyboard calls never lose or double text`() {
        val html = "<p>one <strong>two</strong> th<em>ree</em></p><h2>four <strong>five<br>six</strong> seven</h2><p>eight</p>"
        for (seed in 1..40) {
            val random = Random(seed)
            val view = editorWith(html)
            val plain = showEditor { EditText(it) }.apply { setText(view.text.toString()) }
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
                    else -> it.deleteSurroundingTextInCodePoints(1, 0)
                }
                // The rules may add a last paragraph after a heading. Nothing else may differ.
                if (view.text.toString() == "${plain.text}\n") {
                    val caret = plain.selectionStart to plain.selectionEnd
                    plain.append("\n")
                    plain.setSelection(caret.first, caret.second)
                }
                assertEquals(plain.text.toString(), view.text.toString(), "seed $seed step $step")
                assertEquals(plain.selectionStart, view.selectionStart, "seed $seed step $step caret")
                assertSpansAreClean(view)
            }
            assertLayoutIsFresh(view)
            view.settle()
            val last = view.text.toString()
            var undone = 0
            while (view.canUndo) { view.undo(); undone++ }
            assertEquals(EditorSave.Unchanged, view.takeSave(), "seed $seed undone")
            repeat(undone) { view.redo() }
            assertEquals(last, view.text.toString(), "seed $seed redone")
            assertSpansAreClean(view)
        }
    }
}
