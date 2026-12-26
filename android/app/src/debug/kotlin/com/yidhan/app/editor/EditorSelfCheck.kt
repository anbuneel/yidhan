package com.yidhan.app.editor

import android.content.Context
import android.graphics.Color
import android.graphics.Rect
import android.view.KeyEvent
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.EditorInfo
import android.widget.FrameLayout
import android.widget.ScrollView
import com.yidhan.core.editor.EditableNote
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.NoteOpening
import com.yidhan.core.editor.openNote
import com.yidhan.core.notehtml.EditableMark.BOLD
import com.yidhan.core.notehtml.EditableMark.ITALIC
import com.yidhan.core.notehtml.EditableMark.UNDERLINE
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind
import kotlin.math.abs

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
        check("a note with a link the web would not write does not open here") {
            expect(true, openNote("<p><a href=\"https://a.example\">a</a></p>") is NoteOpening.ReadOnly)
        }
        check("a tap on a box ticks it and leaves the caret, and a tap on the words does not") {
            val view = editor(checklist(false, true))
            view.tapBox(2)
            expect(EditorSave.Html(checklist(false, false)), view.takeSave())
            view.tapBox(0)
            expect(EditorSave.Html(checklist(true, false)), view.takeSave())
            expect(0, view.selectionStart)
            view.undo()
            expect(EditorSave.Html(checklist(false, false)), view.takeSave())
            settle(view)
            val (x, y) = view.box(2)
            view.tap(x + view.style.boxSize + view.style.markerGap(ListKind.TASK), y)
            expect(EditorSave.Unchanged, view.takeSave())
        }
        check("a typed list: return makes an item, and return in an empty one ends the list") {
            val view = editor("<p></p>")
            typeList(view)
            expect(EditorSave.Html(TYPED_LIST), view.takeSave())
            while (view.canUndo) view.undo()
            expect(EditorSave.Html("<p></p>"), view.takeSave())
        }
        check("backspace at the start of an item takes it out of its list, at the start of the note too") {
            val view = editor("<ol><li><p>a</p></li><li><p>b</p></li><li><p>c</p></li></ol><p></p>", caret = 2)
            Keyboard(view).backspace()
            expect(EditorSave.Html("<ol><li><p>a</p></li></ol><p>b</p><ol><li><p>c</p></li></ol><p></p>"), view.takeSave())
            view.setSelection(0)
            Keyboard(view).backspace()
            expect(EditorSave.Html("<p>a</p><p>b</p><ol><li><p>c</p></li></ol><p></p>"), view.takeSave())
        }
        check("items are indented, and the text after them is not") {
            val view = editor("<ul><li><p>a<br>b</p></li></ul><p>c</p>")
            expect(true, view.layout.getPrimaryHorizontal(0) > 0f)
            expect(view.layout.getPrimaryHorizontal(0), view.layout.getPrimaryHorizontal(2))
            expect(0f, view.layout.getPrimaryHorizontal(4))
        }
        check("tab nests an item, shift+tab takes it back, and each level is set in further") {
            val view = editor("<ul><li><p>a</p></li><li><p>b</p></li></ul><p></p>", caret = 2)
            Keyboard(view).key(KeyEvent.KEYCODE_TAB)
            settle(view)
            expect(true, view.layout.getPrimaryHorizontal(2) > view.layout.getPrimaryHorizontal(0))
            expect(EditorSave.Html(NESTED), view.takeSave())
            Keyboard(view).key(KeyEvent.KEYCODE_TAB, KeyEvent.META_SHIFT_ON)
            settle(view)
            expect(view.layout.getPrimaryHorizontal(0), view.layout.getPrimaryHorizontal(2))
            expect(EditorSave.Html("<ul><li><p>a</p></li><li><p>b</p></li></ul><p></p>"), view.takeSave())
        }
        check("cut and paste keep marks and nested lists, through the device's clipboard") {
            val html = "<ul><li><p>a <strong>b</strong></p><ol><li><p>c &nbsp;d</p></li></ol></li></ul><p></p>"
            val view = editor(html)
            view.setSelection(0, 8)
            Keyboard(view).cut()
            expect(EditorSave.Html("<p></p>"), view.takeSave())
            Keyboard(view).paste()
            expect(EditorSave.Html(html), view.takeSave())
        }
        check("typed quotes, code and rules: the markers, return, and backspace right after a marker") {
            val view = editor("<p></p>")
            typeBlocks(view)
            expect(EditorSave.Html(TYPED_BLOCKS), view.takeSave())
            while (view.canUndo) view.undo()
            expect(EditorSave.Html("<p></p>"), view.takeSave())
            Keyboard(view).run { type("> "); backspace() }
            view.settle()
            expect(EditorSave.Html("<p>&gt;&nbsp;</p>"), view.takeSave())
        }
        check("a second paragraph in an item: tab puts it there, a rule and return stay in the item, and undo takes it all back") {
            val html = "<ul><li><p>one</p></li></ul><p>two</p>"
            val view = editor(html, caret = 4)
            view.indent()
            // The device's keyboard may hold the word at the caret as composing, and a save waits for that.
            view.settle()
            expect(EditorSave.Html("<ul><li><p>one</p><p>two</p></li></ul><p></p>"), view.takeSave())
            expect(view.layout.getPrimaryHorizontal(0), view.layout.getPrimaryHorizontal(4))
            view.setSelection(7)
            view.insertRule()
            Keyboard(view).run { type("three"); enter(); type("four"); finish() }
            expect(EditorSave.Html("<ul><li><p>one</p><p>two</p><hr><p>three</p></li><li><p>four</p></li></ul><p></p>"), view.takeSave())
            while (view.canUndo) view.undo()
            expect(EditorSave.Html(html), view.takeSave())
        }
        check("a centred line is in the middle, and the one before it is not") {
            val view = editor("<p>a</p><p>b</p><p></p>", caret = 2)
            view.toggleCenter()
            settle(view)
            view.settle()
            expect(EditorSave.Html("<p>a</p><p style=\"text-align: center;\">b</p><p></p>"), view.takeSave())
            expect(0f, view.layout.getLineLeft(0))
            val middle = (view.layout.getLineLeft(1) + view.layout.getLineRight(1)) / 2
            expect(true, abs(middle - view.layout.width / 2f) < 2)
        }
        check("typed quotes, dashes and dots turn, and backspace right after takes one back") {
            val view = editor("<p></p>")
            Keyboard(view).commit("\"so\" -- it's...")
            expect(EditorSave.Html("<p>“so” — it’s…</p>"), view.takeSave())
            Keyboard(view).backspace()
            expect(EditorSave.Html("<p>“so” — it’s...</p>"), view.takeSave())
        }
        check("a tap on a rule puts the caret after it, and backspace there deletes the rule") {
            val view = editor("<p>a</p><hr><p>b</p>")
            view.tap(view.width / 2f, view.totalPaddingTop + view.layout.getLineBaseline(1).toFloat())
            settle(view)
            expect(3, view.selectionStart)
            Keyboard(view).backspace()
            expect(EditorSave.Html("<p>a</p><p>b</p>"), view.takeSave())
        }
        check("quotes and code are set in, and a tab reaches the next column of eight") {
            val view = editor("<p>a</p><blockquote><p>b</p></blockquote><pre><code>c\n\td\n1234567\te</code></pre>")
            fun x(at: Int) = view.layout.getPrimaryHorizontal(at)
            expect(0f, x(0))
            expect(true, x(2) > 0f && x(4) > 0f)
            expect(true, x(7) > x(6) + 7 * (x(10) - x(9)))
            expect(x(7), x(17))
        }
        check("a paste into code is the clipboard's plain text") {
            val view = editor("<pre><code>ab</code></pre><p></p>", caret = 1)
            Keyboard(view).paste("x\r\n\t**y**", "<ul><li><b>z</b></li></ul>")
            expect(EditorSave.Html("<pre><code>ax\n\t**y**b</code></pre><p></p>"), view.takeSave())
        }
        check("cut and paste keep quotes, code and rules, through the device's clipboard") {
            val html = "<blockquote><p>a</p><pre><code>b\n\tc</code></pre></blockquote><hr><p>d</p>"
            val view = editor(html)
            view.setSelection(0, view.length())
            Keyboard(view).cut()
            expect(EditorSave.Html("<p></p>"), view.takeSave())
            Keyboard(view).paste()
            expect(EditorSave.Html(html), view.takeSave())
        }
        check("a paste from a web page keeps bold, lists and links, and nothing else") {
            val view = editor("<p>ab</p>", caret = 1)
            Keyboard(view).paste("x", "<meta charset='utf-8'><h2 style=\"color:red\">One <a href=\"https://a.example\">link</a></h2><ul><li><b>two</b></li></ul><img src=x><p>three</p>")
            expect(EditorSave.Html("<p>aOne ${link("https://a.example", "link")}</p><ul><li><p><strong>two</strong></p></li></ul><p>threeb</p>"), view.takeSave())
        }
        check("a paste of plain text with Windows line ends") {
            val view = editor("<p></p>")
            Keyboard(view).paste("one\r\ntwo\r\n\r\nthree")
            expect(EditorSave.Html("<p>one</p><p>two</p><p>three</p>"), view.takeSave())
        }
        // Android's regular expressions are not the JVM's, so the patterns for Markdown and marks run here too.
        check("a paste of Markdown, and of marks in plain text") {
            val view = editor("<p></p>")
            Keyboard(view).paste("## T\r\n\r\n- [ ] a\r\n- [x] b\r\n\r\n1. a\r\n2. **b**\r\n\r\n> q ***r***\n\n```\nx\n  *y*\n```")
            expect(EditorSave.Html("<h2>T</h2>${checklist(false, true).removeSuffix("<p></p>")}<ol><li><p>a</p></li><li><p><strong>b</strong></p></li></ol><blockquote><p>q <strong><em>r</em></strong></p></blockquote><pre><code>x\n  *y*</code></pre><p></p>"), view.takeSave())
            val plain = editor("<p></p>")
            Keyboard(plain).paste("an *em*, __strong__ and ==marked== word, https://a.example")
            expect(EditorSave.Html("<p>an <em>em</em>, <strong>strong</strong> and <mark>marked</mark> word, ${link("https://a.example", "https://a.example")}</p>"), plain.takeSave())
            val markdown = editor("<p></p>")
            Keyboard(markdown).paste("[a](https://a.example/?b&c) ~~d~~ `e` [f](javascript:x)")
            expect(EditorSave.Html("<p>${link("https://a.example/?b&amp;c", "a")} <s>d</s> <code>e</code> f</p>"), markdown.takeSave())
        }
        check("the keyboard's line under a composing word is not saved, and one the writer chose is") {
            val view = editor("<p></p>")
            Keyboard(view).run { compose("one"); space() }
            view.toggleMark(UNDERLINE)
            Keyboard(view).run { compose("two"); finish() }
            expect(EditorSave.Html("<p>one <u>two</u></p>"), view.takeSave())
        }
        check("an address becomes a link at the space after it, and undo takes both back") {
            val view = editor("<p></p>")
            Keyboard(view).run { type("see example.com now"); finish() }
            expect(EditorSave.Html("<p>see ${link("http://example.com", "example.com")} now</p>"), view.takeSave())
            while (view.canUndo) view.undo()
            expect(EditorSave.Html("<p></p>"), view.takeSave())
        }
        check("a tap on a link moves the caret and changes nothing") {
            val view = editor("<p>${link("https://a.example", "a link to tap on")}</p>")
            view.tap(view.totalPaddingLeft + view.layout.getPrimaryHorizontal(6), view.totalPaddingTop + view.layout.getLineBaseline(0) - 4f)
            settle(view)
            expect(true, view.selectionStart in 1 until view.length())
            // The device's own keyboard may have taken over the word the caret is in now.
            view.settle()
            expect(EditorSave.Unchanged, view.takeSave())
        }
        check("the title: return goes to the body and types nothing") {
            val title = NoteTitleEditText(context, "Title", COLORS)
            var returns = 0
            title.onReturn = { returns++ }
            window.removeAllViews()
            window.addView(title)
            title.requestFocus()
            title.setSelection(5)
            Keyboard(title).run { compose("s"); connection.performEditorAction(EditorInfo.IME_ACTION_NEXT) }
            expect("Titles", title.title)
            expect(1, returns)
            expect(false, title.isComposing)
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
            NoteEditText(context, note, COLORS)

        val COLORS = EditorColors(Color.BLACK, Color.BLACK, Color.BLACK, Color.LTGRAY, Color.GRAY, Color.DKGRAY, Color.WHITE, Color.BLUE, Color.YELLOW, Color.LTGRAY, Color.DKGRAY, Color.MAGENTA, Color.GREEN)

        /** What [typeList] must save. It is `typed/lists` in kotlin-note-html.json. */
        const val TYPED_LIST = "<p>To do</p><ul><li><p>milk</p></li><li><p><strong>bread</strong><br><strong>brown</strong></p></li></ul>" +
            "<p>Then</p><ol><li><p>bake</p></li><li><p>eat &nbsp;it</p></li></ol><p></p>"

        fun typeList(view: NoteEditText) {
            Keyboard(view).run { type("To do"); enter() }
            view.toggleList(ListKind.BULLET)
            Keyboard(view).run { type("milk"); enter() }
            view.toggleMark(BOLD)
            Keyboard(view).run { type("bread"); finish() }
            view.insertHardBreak()
            Keyboard(view).run { type("brown"); finish() }
            view.toggleMark(BOLD)
            Keyboard(view).run { enter(); enter() }
            // The view restarted its input when the list ended.
            Keyboard(view).run { type("Then"); enter() }
            view.toggleList(ListKind.ORDERED)
            Keyboard(view).run { type("bake"); enter(); type("eat  it"); finish() }
        }

        /** What [typeBlocks] must save. It is `typed/blocks` in kotlin-note-html.json. */
        const val TYPED_BLOCKS = "<blockquote><p>quoted</p><ul><li><p>in it</p></li></ul></blockquote><hr><pre><code>a &lt;b&gt;\nb</code></pre><p>after</p><p></p>"

        fun typeBlocks(view: NoteEditText) {
            // The view restarts its input each time a marker goes or a block ends.
            fun put(text: String) = Keyboard(view).run { type(text); finish() }
            fun enter() = Keyboard(view).enter()
            put("> ")
            put("quoted")
            enter()
            view.toggleList(ListKind.BULLET)
            put("in it")
            repeat(3) { enter() }
            put("---")
            put("```kt ")
            put("a <b>")
            enter()
            put("b")
            repeat(3) { enter() }
            put("after")
        }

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

        private fun link(href: String, text: String) = "<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"$href\">$text</a>"

        private const val NESTED = "<ul><li><p>a</p><ul><li><p>b</p></li></ul></li></ul><p></p>"

        /** Two items, "a" and "b", with these ticks. */
        private fun checklist(vararg ticks: Boolean) = ticks.withIndex().joinToString("", "<ul data-type=\"taskList\">", "</ul><p></p>") { (i, ticked) ->
            "<li data-checked=\"$ticked\" data-type=\"taskItem\"><label><input type=\"checkbox\"${if (ticked) " checked=\"\"" else ""} disabled=\"\"><span></span></label>" +
                "<div><p>${'a' + i}</p></div></li>"
        }

        private val NOTES = listOf(
            "<blockquote><p>a</p><ul><li><p>b</p></li></ul><blockquote><h2>c</h2></blockquote></blockquote><pre><code>d\n\n\te</code></pre><hr>",
            "<blockquote><p></p></blockquote>", "<pre><code>a\n</code></pre>", "<hr>",
            checklist(true, false),
            "", "<p></p>", "<h2>Ends in a heading</h2>", NESTED,
            "<ol><li><p>a</p></li><li><p></p></li></ol><ol><li><p>b</p></li></ol><ul><li><p>c<br>d</p></li></ul>",
            "<p><u>a</u><s>b</s><code>c</code><mark>d</mark> ${link("https://a.example", "e<strong>f</strong>")}</p>",
            "<h1>Title</h1><p>one<br>two</p><p></p><h3>Three</h3><p>a <strong>b <em>c</em></strong><em>d</em> 👍🏽 cafe\u0301</p>",
        )
    }
}
