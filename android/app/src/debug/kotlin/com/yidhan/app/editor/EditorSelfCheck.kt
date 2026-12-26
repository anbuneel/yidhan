package com.yidhan.app.editor

import android.content.Context
import android.graphics.Color
import android.graphics.Rect
import android.view.View
import android.view.ViewGroup
import android.widget.FrameLayout
import android.widget.ScrollView
import com.yidhan.core.editor.EditableNote
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.NoteOpening
import com.yidhan.core.editor.openNote
import com.yidhan.core.notehtml.EditableMark.BOLD
import com.yidhan.core.notehtml.EditableMark.ITALIC
import com.yidhan.core.notehtml.HeadingLevel

/**
 * The editor checks that need a real `EditText` in a window, run on an emulator or a phone. The
 * twin of the iPhone's `-EditorSelfCheck`. `docs/setup/android-build.md` says how to run it.
 *
 * `core/editor`'s tests cover the rules. This covers what Android adds: its input connection,
 * its spans, its layout and its scrolling. `EditorSelfCheckTest` runs it in CI, on Robolectric.
 *
 * Each check logs `EDITOR-SELF-CHECK PASS name` or `FAIL name: detail`, and the last line is
 * `EDITOR-SELF-CHECK DONE passed=N failed=M`.
 */
internal class EditorSelfCheck(
    private val window: FrameLayout,
    /** Waits until the last change is laid out, drawn and scrolled to. */
    private val settle: suspend (View) -> Unit,
    private val log: (String) -> Unit,
) {
    private val context: Context = window.context
    private var passed = 0
    private var failed = 0

    /** Returns how many checks failed. */
    suspend fun run(): Int {
        check("open, select and close with no edit saves nothing") {
            for (html in NOTES) {
                val view = editor(html)
                for (at in 0..view.length()) view.setSelection(at)
                view.selectAll()
                view.toggleHeadingTwice()
                expect(EditorSave.Unchanged, view.takeSave())
            }
        }
        check("a note with a list does not open here") {
            expect(true, openNote("<ul><li><p>a</p></li></ul><p></p>") is NoteOpening.ReadOnly)
        }
        check("a composing word is not saved until it ends") {
            val view = editor("<p>one x</p>", caret = 4)
            Keyboard(view).compose("tw")
            expect(EditorSave.Composing, view.takeSave())
            view.settle()
            expect(EditorSave.Html("<p>one twx</p>"), view.takeSave())
        }
        check("a tapped word the keyboard takes over is no change") {
            val view = editor("<p>he<strong>llo</strong></p>")
            Keyboard(view).run { adopt(0, 5); connection.setComposingText("hello", 1); finish() }
            expect(EditorSave.Unchanged, view.takeSave())
        }
        check("a typed note: heading, bold, italic, a hard break, symbols") {
            val view = editor("<p></p>")
            typeNote(view)
            expect(EditorSave.Html(TYPED_NOTE), view.takeSave())
        }
        check("composing across bold keeps each letter's mark") {
            val view = editor("<p>he<strong>llo</strong> world</p>")
            Keyboard(view).run { adopt(0, 5); compose("s"); space() }
            expect(EditorSave.Html("<p>he<strong>llos </strong>&nbsp;world</p>"), view.takeSave())
        }
        check("autocorrect keeps a bold word bold") {
            val view = editor("<p>see <strong>teh</strong> end</p>")
            Keyboard(view).run { adopt(4, 7); connection.commitText("the", 1) }
            expect(EditorSave.Html("<p>see <strong>the</strong> end</p>"), view.takeSave())
        }
        check("Gboard's correction, a delete and then the new word, keeps the bold") {
            val view = editor("<p>see <strong>teh</strong></p>", caret = 7)
            Keyboard(view).correct("teh", "the")
            expect(EditorSave.Html("<p>see <strong>the&nbsp;</strong></p>"), view.takeSave())
        }
        check("select all, then type, then undo") {
            val view = editor(NOTES.last())
            view.selectAll()
            Keyboard(view).compose("x")
            expect(1, view.lineCountOfText())
            view.undo()
            expect(EditorSave.Unchanged, view.takeSave())
        }
        check("undo in the middle of a word leaves nothing composing") {
            val view = editor("<p>one two</p>", caret = 7)
            Keyboard(view).compose("three")
            view.undo()
            expect(EditorSave.Unchanged, view.takeSave())
        }
        check("the caret stays on screen while typing in a long note, with the keyboard open and closed") {
            val html = (1..400).joinToString("") { if (it % 20 == 0) "<h2>Part $it</h2>" else "<p>Line $it with <strong>some</strong> words in it, enough to wrap.</p>" }
            for (height in listOf(window.height, window.height / 2)) {
                val view = editor(html, height)
                for (at in listOf(view.length(), view.length() / 2)) {
                    view.setSelection(at)
                    settle(view)
                    val start = System.nanoTime()
                    Keyboard(view).run { repeat(3) { type("some words"); enter() }; finish() }
                    log("EDITOR-SELF-CHECK long note, µs per change: ${(System.nanoTime() - start) / 1000 / 39}")
                    settle(view)
                    view.expectCaretOnScreen()
                }
            }
        }
        log("EDITOR-SELF-CHECK DONE passed=$passed failed=$failed")
        return failed
    }

    private inline fun check(name: String, body: () -> Unit) {
        try {
            body()
            passed++
            log("EDITOR-SELF-CHECK PASS $name")
        } catch (failure: IllegalStateException) {
            failed++
            log("EDITOR-SELF-CHECK FAIL $name: ${failure.message}")
        }
    }

    private fun expect(expected: Any, actual: Any) = check(expected == actual) { "expected $expected, got $actual" }

    private suspend fun editor(html: String, height: Int = window.height, caret: Int = 0): NoteEditText {
        val note = (openNote(html) as? NoteOpening.Editable ?: error("does not open: $html")).note
        val view = newEditor(context, note)
        window.removeAllViews()
        window.addView(ScrollView(context).apply { addView(view) }, ViewGroup.LayoutParams.MATCH_PARENT, height)
        view.requestFocus()
        view.setSelection(caret)
        settle(view)
        return view
    }

    /** Heading and back again: two edits that leave the note as it was. */
    private fun NoteEditText.toggleHeadingTwice() {
        if (typingState.marks.isNotEmpty()) return
        toggleHeading(HeadingLevel.THREE)
        while (canUndo) undo()
    }

    private fun NoteEditText.lineCountOfText() = text.trim().lines().size

    private fun NoteEditText.expectCaretOnScreen() {
        val line = layout.getLineForOffset(selectionStart)
        val caret = Rect(0, layout.getLineTop(line), 1, layout.getLineBottom(line))
        val scroll = parent as View
        val top = caret.top + totalPaddingTop + top - scroll.scrollY
        val bottom = caret.bottom + totalPaddingTop + this.top - scroll.scrollY
        check(top >= 0 && bottom <= scroll.height) { "caret at $top..$bottom in a view ${scroll.height} tall" }
    }

    companion object {
        /** What [typeNote] must save. It is `typed/note` in kotlin-note-html.json, which the web's tests open in Tiptap. */
        const val TYPED_NOTE = "<h1>Groceries</h1><p>Milk and <strong>oat</strong> milk<br><em>today</em></p><p>café 👍 &amp; tea &lt;3 &nbsp;two</p><p></p>"

        fun newEditor(context: Context, note: EditableNote) =
            NoteEditText(context, note, EditorColors(Color.BLACK, Color.BLACK, Color.BLACK, Color.LTGRAY))

        /** Types [TYPED_NOTE] into an empty note, as a keyboard and the toolbar would. */
        fun typeNote(view: NoteEditText) {
            val keyboard = Keyboard(view)
            view.toggleHeading(HeadingLevel.ONE)
            keyboard.type("Groceries")
            keyboard.enter()
            keyboard.type("Milk and ")
            view.toggleMark(BOLD)
            keyboard.type("oat")
            keyboard.finish()
            view.toggleMark(BOLD)
            keyboard.type(" milk")
            keyboard.finish()
            view.insertHardBreak()
            // The view restarted its input, so Android gives the keyboard a new connection.
            Keyboard(view).run {
                view.toggleMark(ITALIC)
                type("today")
                enter()
                view.toggleMark(ITALIC)
                type("café 👍 & tea <3  two")
                finish()
            }
        }

        private val NOTES = listOf(
            "", "<p></p>", "<h2>Ends in a heading</h2>",
            "<h1>Title</h1><p>one<br>two</p><p></p><h3>Three</h3><p>a <strong>b <em>c</em></strong><em>d</em> 👍🏽 cafe\u0301</p>",
        )
    }
}
