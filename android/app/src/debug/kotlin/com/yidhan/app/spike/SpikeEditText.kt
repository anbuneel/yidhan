package com.yidhan.app.spike

import android.annotation.SuppressLint
import android.content.Context
import android.os.Build
import android.text.Editable
import android.text.InputType
import android.text.Selection
import android.text.TextWatcher
import android.view.KeyEvent
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.CorrectionInfo
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputConnectionWrapper
import android.view.inputmethod.InputMethodManager
import android.view.inputmethod.TextAttribute
import android.widget.EditText

/** The editor under test: a platform EditText whose spans [EditRules] owns. */
@SuppressLint("AppCompatCustomView") // The app has no AppCompat.
internal class SpikeEditText(context: Context) : EditText(context) {
    private val rules = EditRules(resources.displayMetrics.density)
    private val undo = ArrayDeque<Step>()
    private val redo = ArrayDeque<Step>()
    private var lastEdit = Edit.OTHER
    private var lastEditEnd = -1
    /** True while this class changes the text itself. */
    private var own = false
    // The superclass constructor calls overridden methods before the fields above exist.
    private val ready: Boolean

    /** What the keyboard asked for, newest last. In memory only; the owner copies it by hand. */
    val keyboardLog = ArrayDeque<String>()
    var onChanged: () -> Unit = {}

    private class Step(val document: SpikeDocument, val from: Int, val to: Int)
    private enum class Edit { TYPE, DELETE, OTHER }

    init {
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or
            InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or InputType.TYPE_TEXT_FLAG_AUTO_CORRECT
        imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI
        background = null
        setEditableFactory(QuietEditable.Factory)
        setText("")
        addTextChangedListener(Watcher())
        ready = true
    }

    // Reading

    val document: SpikeDocument get() = text.readDocument()

    val isComposing: Boolean get() = BaseInputConnection.getComposingSpanStart(text) >= 0

    /** What autosave may store: nothing while the keyboard is still changing a word. */
    fun htmlToSave(): String? = if (isComposing) null else document.html()

    /** Ends the composing word, for a save that cannot wait (leaving the note, the app closing). */
    fun settle() {
        clearComposingText()
        // Without this the keyboard goes on replacing a word it no longer owns.
        inputMethodManager?.restartInput(this)
    }

    private val inputMethodManager get() = context.getSystemService(InputMethodManager::class.java)

    // Changing

    fun load(document: SpikeDocument) {
        undo.clear()
        redo.clear()
        lastEdit = Edit.OTHER
        show(document)
        setSelection(0)
        settle()
        onChanged()
    }

    // Shift+Left selects backwards, with the start after the end.
    private val from get() = minOf(selectionStart, selectionEnd)
    private val to get() = maxOf(selectionStart, selectionEnd)

    fun toggle(mark: Int) {
        val from = from
        val to = to
        if (from == to) {
            val at = rules.pending?.takeIf { it.first == from }?.second
                ?: if (from > 0 && text[from - 1] != '\n') text.masks(from - 1, from)[0] else 0
            rules.pending = from to (at xor mark)
            return
        }
        step(Edit.OTHER)
        val masks = text.masks(from, to)
        val letters = masks.indices.filter { text[from + it] != '\n' }
        val off = letters.all { masks[it] and mark != 0 }
        letters.forEach { masks[it] = if (off) masks[it] and mark.inv() else masks[it] or mark }
        text.setMasks(from, masks)
        onChanged()
    }

    /** Makes the paragraphs of the selection [block], or plain paragraphs if they already are. */
    fun toggle(block: Block) {
        step(Edit.OTHER)
        val starts = text.paragraphStarts(text.paragraphStart(from), to)
        val next = if (starts.all { text.blockAt(it) == block }) Block.PARAGRAPH else block
        with(rules) {
            starts.forEach { text.setBlock(it, next) }
            text.renumber(starts.first())
            mine { addTrailingParagraph(text) }
        }
        onChanged()
    }

    /** A <br>: a newline that carries the BREAK mark, so it does not end the paragraph. */
    fun insertBreak() {
        settle()
        step(Edit.OTHER)
        val at = from
        val block = text.blockAt(at)
        mine {
            text.replace(at, to, "\n")
            text.setMasks(at, intArrayOf(Mark.BREAK))
            setSelection(at + 1)
            with(rules) {
                text.setBlock(text.paragraphStart(at), block)
                text.renumber(at)
                addTrailingParagraph(text)
            }
        }
        onChanged()
    }

    /** Backspace at the start of an item turns it into a paragraph. */
    private fun liftItem(): Boolean {
        val at = selectionStart
        if (at != selectionEnd || !text.blockAt(at).isList || text.paragraphStart(at) != at) return false
        toggle(text.blockAt(at))
        return true
    }

    // Undo. The platform's own undo keeps plain strings, so it brings words back without marks.

    val canStepBack get() = undo.isNotEmpty()
    fun undo() = move(undo, redo)
    fun redo() = move(redo, undo)

    private fun move(from: ArrayDeque<Step>, to: ArrayDeque<Step>) {
        val step = from.removeLastOrNull() ?: return
        to.addLast(Step(document, selectionStart, selectionEnd))
        show(step.document)
        setSelection(step.from, step.to)
        lastEdit = Edit.OTHER
        settle()
        onChanged()
    }

    private fun step(edit: Edit, before: Step = Step(document, selectionStart, selectionEnd)) {
        lastEdit = edit
        redo.clear()
        undo.addLast(before)
        if (undo.size > 100) undo.removeFirst()
    }

    /** One step per typed word, per run of deletes, and per word a keyboard replaces. */
    private fun recordTyping(before: Step, at: Int, old: String, new: String) {
        val edit = if (new.length >= old.length) Edit.TYPE else Edit.DELETE
        val joins = edit == lastEdit && when {
            edit == Edit.DELETE -> at + old.length == lastEditEnd || at == lastEditEnd
            old.isEmpty() -> at == lastEditEnd && !before.document.text[at - 1].isWhitespace()
            else -> new.startsWith(old)
        }
        if (!joins) step(edit, before)
        lastEditEnd = at + new.length
    }

    /** Makes the text and spans those of [document], touching only what differs. */
    private fun show(document: SpikeDocument) = mine {
        val now = text.toString()
        val prefix = now.commonPrefixWith(document.text).length
        val suffix = now.commonSuffixWith(document.text).length
            .coerceAtMost(minOf(now.length, document.text.length) - prefix)
        text.replace(prefix, now.length - suffix, document.text, prefix, document.text.length - suffix)
        text.setMasks(0, document.masks)
        with(rules) {
            text.paragraphStarts().forEachIndexed { i, start -> text.setBlock(start, document.blocks[i]) }
            document.blocks.indices.firstOrNull { document.blocks[it] == Block.ORDERED }?.let { text.renumber(0) }
        }
        rules.pending = null
    }

    private fun mine(change: () -> Unit) {
        val outer = own
        own = true
        try { change() } finally { own = outer }
    }

    private inner class Watcher : TextWatcher {
        private var after = 0
        private var before: Step? = null

        // Reads the whole note on every change, which is fine for a spike and not for the
        // editor: K4-3 should keep the changed range only.
        override fun beforeTextChanged(s: CharSequence, start: Int, count: Int, after: Int) {
            if (own) return
            before = Step(document, selectionStart, selectionEnd)
            rules.before(text, start, count)
        }

        override fun onTextChanged(s: CharSequence, start: Int, before: Int, count: Int) {
            if (own) return
            after = count
            val step = this.before ?: return
            recordTyping(
                step, start, step.document.text.substring(start, start + before),
                s.substring(start, start + count),
            )
        }

        override fun afterTextChanged(s: Editable) {
            if (own) return
            mine { rules.after(s, after) }
            onChanged()
        }
    }

    override fun onSelectionChanged(from: Int, to: Int) {
        super.onSelectionChanged(from, to)
        if (!ready) return
        if (rules.pending?.first != from) rules.pending = null
    }

    // Input. Everything a keyboard does arrives through one of these.

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? =
        super.onCreateInputConnection(outAttrs)?.let(::Connection)

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode == KeyEvent.KEYCODE_DEL && event.hasNoModifiers() && liftItem()) return true
        if (keyCode == KeyEvent.KEYCODE_ENTER && event.isShiftPressed) {
            insertBreak()
            return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyShortcut(keyCode: Int, event: KeyEvent): Boolean {
        if (keyCode == KeyEvent.KEYCODE_Z && event.isCtrlPressed) {
            if (event.isShiftPressed) redo() else undo()
            return true
        }
        return super.onKeyShortcut(keyCode, event)
    }

    /** Keyboards with an undo button send this, and so does the selection menu. */
    override fun onTextContextMenuItem(id: Int): Boolean {
        when (id) {
            android.R.id.undo -> undo()
            android.R.id.redo -> redo()
            else -> return super.onTextContextMenuItem(id)
        }
        return true
    }

    private fun log(call: String) {
        keyboardLog.addLast("$call [$selectionStart,$selectionEnd]")
        if (keyboardLog.size > 200) keyboardLog.removeFirst()
    }

    private inner class Connection(target: InputConnection) : InputConnectionWrapper(target, true) {
        private fun <T> logged(call: String, run: () -> T): T {
            log(call)
            return run()
        }

        override fun setComposingText(text: CharSequence, cursor: Int) =
            logged("setComposingText \"$text\" $cursor") { super.setComposingText(text, cursor) }

        override fun commitText(text: CharSequence, cursor: Int) =
            logged("commitText \"$text\" $cursor") { super.commitText(text, cursor) }

        // Android 13 and later call these forms. The wrapper passes them straight to the target.
        override fun setComposingText(text: CharSequence, cursor: Int, attribute: TextAttribute?) =
            logged("setComposingText+ \"$text\" $cursor") {
                if (Build.VERSION.SDK_INT >= 33) super.setComposingText(text, cursor, attribute)
                else super.setComposingText(text, cursor)
            }

        override fun commitText(text: CharSequence, cursor: Int, attribute: TextAttribute?) =
            logged("commitText+ \"$text\" $cursor") {
                if (Build.VERSION.SDK_INT >= 33) super.commitText(text, cursor, attribute)
                else super.commitText(text, cursor)
            }

        override fun replaceText(from: Int, to: Int, text: CharSequence, cursor: Int, attribute: TextAttribute?) =
            logged("replaceText $from $to \"$text\" $cursor") {
                Build.VERSION.SDK_INT >= 34 && super.replaceText(from, to, text, cursor, attribute)
            }

        override fun setComposingRegion(from: Int, to: Int): Boolean {
            log("setComposingRegion $from $to")
            return super.setComposingRegion(from, to)
        }

        override fun finishComposingText(): Boolean {
            log("finishComposingText")
            // The text does not change, so no watcher runs, but it can be saved from now on.
            return super.finishComposingText().also { onChanged() }
        }

        override fun commitCorrection(info: CorrectionInfo?): Boolean {
            log("commitCorrection \"${info?.oldText}\" \"${info?.newText}\"")
            return super.commitCorrection(info)
        }

        override fun deleteSurroundingText(before: Int, after: Int): Boolean {
            log("deleteSurroundingText $before $after")
            return (before == 1 && after == 0 && liftItem()) || super.deleteSurroundingText(before, after)
        }

        override fun deleteSurroundingTextInCodePoints(before: Int, after: Int): Boolean {
            log("deleteSurroundingTextInCodePoints $before $after")
            return (before == 1 && after == 0 && liftItem()) ||
                super.deleteSurroundingTextInCodePoints(before, after)
        }

        override fun setSelection(from: Int, to: Int): Boolean {
            log("setSelection $from $to")
            return super.setSelection(from, to)
        }

        override fun sendKeyEvent(event: KeyEvent): Boolean {
            if (event.action == KeyEvent.ACTION_DOWN) log("key ${KeyEvent.keyCodeToString(event.keyCode)}")
            return super.sendKeyEvent(event)
        }

        override fun performContextMenuAction(id: Int): Boolean {
            log("menu $id")
            return super.performContextMenuAction(id)
        }
    }
}
