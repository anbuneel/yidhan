package com.yidhan.app.editor

import android.annotation.SuppressLint
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Canvas
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.drawable.Drawable
import android.os.Build
import android.os.Bundle
import android.text.Editable
import android.text.InputType
import android.text.Layout
import android.text.Spanned
import android.text.TextWatcher
import android.text.style.CharacterStyle
import android.text.style.ParagraphStyle
import android.text.style.SuggestionSpan
import android.util.TypedValue
import android.view.ActionMode
import android.view.Gravity
import android.view.KeyEvent
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.view.SoundEffectConstants
import android.view.View
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.CorrectionInfo
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputConnectionWrapper
import android.view.inputmethod.InputMethodManager
import android.view.inputmethod.TextAttribute
import android.widget.EditText
import android.widget.Toast
import androidx.annotation.ColorInt
import androidx.core.graphics.withTranslation
import com.yidhan.app.R
import com.yidhan.core.editor.EditableNote
import com.yidhan.core.editor.EditorBlock
import com.yidhan.core.editor.EditorCommandCopy
import com.yidhan.core.editor.EditorEngine
import com.yidhan.core.editor.EditorLinkTarget
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.EditorSession
import com.yidhan.core.editor.KeyResult
import com.yidhan.core.editor.PasteSlice
import com.yidhan.core.editor.TextSelection
import com.yidhan.core.editor.TypingState
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.NoteTextAlign
import com.yidhan.core.store.NoteDraft
import kotlin.math.roundToInt

/**
 * The note editor: Android's own text field, whose marks and blocks the rules in
 * `core/editor` own. Why it is built this way is in the K4-1 spike's RESULTS.md (PR #414).
 *
 * It takes an [EditableNote], and only a note that can be saved back unchanged gives one. So a
 * locked or unreadable note cannot be opened here.
 *
 * Put it in a ScrollView, as `NoteEditor` does: it grows with its text and does not scroll.
 */
@SuppressLint("AppCompatCustomView", "ViewConstructor") // The app has no AppCompat, and no XML layouts.
class NoteEditText internal constructor(context: Context, note: EditableNote, colors: EditorColors, scale: Float = 1f) : EditText(context), NoteDraft {
    internal val style = EditorStyle(context, colors, scale)
    private val buffer = SpanBuffer(Host(), style)

    /** More than zero while the editor changes the text itself. */
    private var changing = 0

    /** Null while the superclass's constructor runs, which already calls some of the methods below. */
    private val session: EditorSession?

    /** The note may have something to save: its text changed, or a word stopped composing. Ask [takeSave]. */
    var onEdit: () -> Unit = {}

    /** The caret, or what the next letter takes, may have changed. For a toolbar. */
    var onStateChange: () -> Unit = {}

    init {
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or
            InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or InputType.TYPE_TEXT_FLAG_AUTO_CORRECT
        imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN
        background = null
        gravity = Gravity.TOP or Gravity.START
        includeFontPadding = false
        typeface = style.face
        setTextSize(TypedValue.COMPLEX_UNIT_PX, style.em)
        setLineSpacing(style.viewSpacing, 1f)
        // The note's words must not reach Android's saved state, which leaves the app, or an
        // autofill service. Saved state would also bring the text back without its marks.
        isSaveEnabled = false
        importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        if (Build.VERSION.SDK_INT >= 29) textCursorDrawable = Caret()
        setEditableFactory(QuietEditable.Factory)
        filters = arrayOf(PlainLineEnds)
        setColors(colors)
        session = EditorSession(note, buffer)
        addTextChangedListener(Watcher())
    }

    private val engine get() = session!!.engine
    private val selection get() = TextSelection(minOf(selectionStart, selectionEnd), maxOf(selectionStart, selectionEnd))

    internal fun setColors(colors: EditorColors) {
        style.colors = colors
        markedIn = null
        setTextColor(colors.text)
        highlightColor = colors.selection
        if (Build.VERSION.SDK_INT >= 29) {
            for (handle in listOf(textSelectHandle, textSelectHandleLeft, textSelectHandleRight)) handle?.mutate()?.setTint(colors.accent)
        }
        invalidate()
    }

    // Saving

    /** Goes up with every change of what is on screen, also one the rules know nothing of. Compose sees it. */
    override val version: Int get() = buffer.version

    /**
     * The HTML to store, if the note changed. It gives nothing while a word is composing. Most
     * keyboards keep the last word composing until a space, so call [settle] first when the
     * save cannot wait: the note is closing, or the app is leaving the screen.
     */
    override fun takeSave(): EditorSave = session!!.takeSave()

    /** Ends the word being composed, keeping its letters. */
    override fun settle() {
        clearComposingText()
        // Without this the keyboard goes on replacing a word it no longer owns.
        context.getSystemService(InputMethodManager::class.java)?.restartInput(this)
    }

    /** Shows another stored version of the note. It is not saved back, and undo cannot bring the old one back. */
    fun replaceNote(note: EditableNote) {
        settle()
        linkTarget = null
        session!!.replaceNote(note)
        onStateChange()
    }

    // Commands

    val typingState: TypingState get() = engine.typingState(selection)
    val canUndo: Boolean get() = engine.canUndo
    val canRedo: Boolean get() = engine.canRedo

    fun toggleMark(mark: EditableMark) = command { engine.toggleMark(mark, selection) }

    /** Makes the selected paragraphs this heading, or plain again if they all are. */
    fun toggleHeading(level: HeadingLevel) = command { engine.toggleHeading(level, selection) }
    fun setParagraph() = command { engine.setBlock(EditorBlock.Paragraph(), selection) }

    /** Makes the selected paragraphs items of this list, or plain again if they all are. */
    fun toggleList(kind: ListKind) = command { engine.toggleList(kind, selection) }

    /** Puts the selected paragraphs in a quote, or takes them out of the one they are in. */
    fun toggleQuote() = command { engine.toggleQuote(selection) }

    /** Makes each selected paragraph a code block, or plain again if they all are. */
    fun toggleCodeBlock() = command { engine.toggleCode(selection) }

    /** Centres the selected paragraphs and headings, or gives them their usual place again if they all are centred. */
    fun toggleCenter() = command { engine.toggleCenter(selection) }

    /** Ctrl+Shift+L, E, R and J, as on the web. They set an alignment, and clear none. */
    private fun setAlign(align: NoteTextAlign) = command { engine.setAlign(align, selection) }

    /** Whether there is a paragraph or a heading here to align. */
    val canAlign: Boolean get() = engine.canAlign(selection)

    /** Puts a rule at the caret, or in place of the selection. */
    fun insertRule() {
        settle()
        setSelection(engine.insertRule(selection) ?: return)
        changed()
    }

    /**
     * Ticks or unticks the box of the checklist item [at] is in. It is an edit like any other, saved and
     * undone, but the caret stays and no keyboard opens. A word being composed ends, so that the tick
     * is saved without waiting for it.
     */
    internal fun toggleTask(at: Int) {
        if (isComposing()) settle()
        command { engine.toggleTask(at, selection) }
    }

    /** What the open Link dialog works on. None once another version of the note is shown. */
    private var linkTarget: EditorLinkTarget? = null

    /** What the Link dialog works on now. A word being composed ends first. */
    internal fun linkTarget(): EditorLinkTarget {
        if (isComposing()) {
            settle()
            onEdit()
        }
        return engine.linkTarget(selection).also { linkTarget = it }
    }

    /**
     * Save and Remove ([address] is null) in the Link dialog. Nothing changes when the note did behind
     * the dialog, as when a sync brings another version: [target] is then of words no longer there.
     */
    internal fun setLink(address: String?, target: EditorLinkTarget) {
        // The very same target: another version can have a link with the same address in the same place.
        if (linkTarget !== target || engine.linkTarget(selection) != target) return
        moveTo(if (address == null) engine.removeLink(target) else engine.applyLink(address, target))
        settle()
        changed()
    }

    /** Ctrl+K. The toolbar opens the Link dialog. */
    internal var onLinkKey: () -> Unit = {}

    private fun moveTo(selection: TextSelection) = setSelection(selection.start, selection.end)

    /** Nests the selected items one level deeper. Tab does it too, and types nothing anywhere: a tab would be saved as a space. */
    fun indent() = command { engine.sinkItems(selection) }

    /** Takes the selected items one level out, the outermost ones out of their list. Shift+Tab does it too. */
    fun outdent() = command { engine.liftItems(selection) }

    /** Whether [indent] would do anything here. A list's first item has nothing to go under. */
    val canIndent: Boolean get() = engine.canSinkItems(selection)

    fun insertHardBreak() {
        settle()
        setSelection(engine.insertHardBreak(selection))
        changed()
    }

    fun undo() = step { engine.undo(selection) }
    fun redo() = step { engine.redo(selection) }

    /** The words on screen as a save would write them, for sharing. It does not count as a save. */
    internal fun html(): String = session!!.html()

    /** The words on screen as plain text, for the Copy button of a failed save. */
    fun copyText(title: String): String = session!!.copyText(title)

    private inline fun command(run: () -> Boolean) {
        if (run()) {
            buffer.placeItems()
            onEdit()
        }
        onStateChange()
    }

    /**
     * What Backspace and Delete do at the edge of a list, a quote, code or a rule, where they are not a
     * plain delete. True when that was all there was to do.
     */
    private fun atListEdge(press: EditorEngine.(TextSelection) -> KeyResult): Boolean {
        when (val result = engine.press(selection)) {
            KeyResult.Ordinary -> return false
            KeyResult.Undo -> undo()
            is KeyResult.Done -> {
                moveTo(result.selection)
                if (result.isEdit) {
                    settle()
                    changed()
                }
            }
        }
        return true
    }

    /**
     * Copies the selection with its marks and lists. Android's own copy keeps the words only. A cut
     * takes the words out only once the clipboard has them, and is one undo step.
     */
    private fun copy(cut: Boolean) {
        val from = selection.start.let { if (text.cutsPair(it)) it - 1 else it }
        val to = selection.end.let { if (text.cutsPair(it)) it + 1 else it }
        val copied = engine.copy(TextSelection(from, to)) ?: return
        // Both together can be too long for the clipboard when the words alone are not.
        val isCopied = toClipboard(ClipData.newHtmlText(null, copied.text, copied.html)) || toClipboard(ClipData.newPlainText(null, copied.text))
        if (!isCopied) Toast.makeText(context, TOO_LONG_TO_COPY, Toast.LENGTH_SHORT).show()
        else if (cut) text.delete(from, to)
        else selectionMenu?.finish()
    }

    private fun toClipboard(clip: ClipData): Boolean = try {
        context.getSystemService(ClipboardManager::class.java)!!.setPrimaryClip(clip)
        true
    } catch (_: RuntimeException) {
        false
    }

    /** The menu over the selection while it is open. Android closes it after a copy of its own. */
    private var selectionMenu: ActionMode? = null

    override fun startActionMode(callback: ActionMode.Callback, type: Int): ActionMode? =
        super.startActionMode(SelectionMenu(callback), type).also { selectionMenu = it }

    private inner class SelectionMenu(private val target: ActionMode.Callback) : ActionMode.Callback2() {
        override fun onCreateActionMode(mode: ActionMode, menu: Menu) = target.onCreateActionMode(mode, menu)
        override fun onPrepareActionMode(mode: ActionMode, menu: Menu) = target.onPrepareActionMode(mode, menu)
        override fun onActionItemClicked(mode: ActionMode, item: MenuItem) = target.onActionItemClicked(mode, item)

        override fun onDestroyActionMode(mode: ActionMode) {
            selectionMenu = null
            target.onDestroyActionMode(mode)
        }

        override fun onGetContentRect(mode: ActionMode, view: View, rect: Rect) =
            if (target is ActionMode.Callback2) target.onGetContentRect(mode, view, rect) else super.onGetContentRect(mode, view, rect)
    }

    /** One paste is one undo step. */
    private fun paste(plainText: Boolean) {
        val clip = context.getSystemService(ClipboardManager::class.java)?.primaryClip ?: return
        val items = (0 until clip.itemCount).map(clip::getItemAt)
        val html = items.mapNotNull { it.htmlText }.joinToString("").takeUnless { plainText || it.isEmpty() }
        // Asked only when it is needed: for a file's address Android opens the file.
        val text by lazy { items.mapNotNull { it.coerceToText(context) }.joinToString("\n") }
        settle()
        val marks = engine.pasteMarks(selection)
        val slice = if (plainText) PasteSlice.ofPlainText(text, marks) else PasteSlice.of(html, text, marks)
        if (slice.isEmpty) return
        moveTo(engine.paste(slice, selection))
        settle()
        changed()
    }

    private inline fun step(move: () -> TextSelection?) {
        moveTo(move() ?: return)
        settle()
        changed()
    }

    private fun changed() {
        buffer.placeItems()
        onEdit()
        onStateChange()
    }

    private inner class Host : SpanBuffer.Host {
        override val editable: Editable get() = text

        override fun changing(change: () -> Unit) {
            changing++
            try { change() } finally { changing-- }
        }

        override fun show(content: Editable) = changing {
            setText(content)
            setSelection(0)
        }
    }

    // Typing. Everything a keyboard, a paste or a spelling suggestion changes comes through here.

    private inner class Watcher : TextWatcher {
        private var count = 0

        /** The letters that are being replaced, and [version] before that. */
        private var replaced = ""
        private var versionBefore = 0

        override fun beforeTextChanged(s: CharSequence, start: Int, count: Int, after: Int) {
            if (changing > 0) return
            replaced = s.substring(start, start + count)
            versionBefore = version
            engine.willChange(start, count, inputSelection ?: selection)
        }

        override fun onTextChanged(s: CharSequence, start: Int, before: Int, count: Int) {
            (s as? QuietEditable)?.sortSpans()
            if (changing > 0) return
            this.count = count
            // A keyboard often sends the word it already sent.
            if (count != replaced.length || !s.regionMatches(start, replaced, 0, count)) buffer.lettersChanged()
            (s as Editable).dropForeignStyles(start, start + count)
        }

        override fun afterTextChanged(s: Editable) {
            if (changing > 0) return
            val length = s.length
            val isEdit = engine.didChange(count)
            val caret = engine.caretAfterTyping?.takeIf { isEdit && it != selection }
            if (caret != null) moveTo(caret)
            // Whatever the rules make of it, words on screen that changed are an edit.
            if (isEdit || version != versionBefore) changed() else buffer.placeItems()
            // Return in an empty item took back the `\n`, or two dashes became one. The keyboard still counts them.
            if (s.length < length) settle()
        }
    }

    /** A keyboard or a paste can bring its own bold. The note would show it and never save it. */
    private fun Editable.dropForeignStyles(from: Int, to: Int) {
        for (span in getSpans(from, to, Any::class.java)) {
            if (span !is CharacterStyle && span !is ParagraphStyle) continue
            if (span is MarkSpan || span is BlockSpan || span is AlignSpan || span is TabSpan || span is SuggestionSpan) continue
            if (getSpanFlags(span) and Spanned.SPAN_COMPOSING != 0) continue
            if (getSpanStart(span) >= from && getSpanEnd(span) <= to) removeSpan(span)
        }
    }

    /** Whether [i] lies between the two halves of one character. */
    private fun CharSequence.cutsPair(i: Int) = i in 1 until length && this[i - 1].isHighSurrogate() && this[i].isLowSurrogate()

    private fun isComposing() = BaseInputConnection.getComposingSpanStart(text) >= 0

    override fun onSelectionChanged(from: Int, to: Int) {
        super.onSelectionChanged(from, to)
        if (session == null) return
        engine.caretMoved(minOf(from, to))
        if (changing == 0) onStateChange()
    }

    // Behind highlighted words and code

    /** Where a colour goes behind letters, [area] measured from the text's corner. */
    private class Marked(@field:ColorInt val color: Int, val area: RectF)

    /** Kept between draws: the caret blinks twice a second, and measuring a line takes time. */
    private var marked = emptyList<Marked>()
    private var markedIn: Layout? = null
    private var markedAt = -1
    private val paint = Paint()

    override fun onDraw(canvas: Canvas) {
        val layout = layout
        if (layout != null && session != null) {
            if (markedIn !== layout || markedAt != buffer.changes) {
                marked = findMarked(layout)
                markedIn = layout
                markedAt = buffer.changes
            }
            canvas.withTranslation(totalPaddingLeft.toFloat(), totalPaddingTop.toFloat()) {
                for (span in buffer.framed) drawFrame(layout, span)
                for (piece in marked) drawRect(piece.area, paint.apply { color = piece.color })
            }
        }
        super.onDraw(canvas)
    }

    /** What is around a paragraph, from the top of its first line to the end of its last, without the gaps between blocks. */
    private fun Canvas.drawFrame(layout: Layout, span: BlockSpan) {
        val start = text.getSpanStart(span)
        val first = layout.getLineForOffset(start)
        // The span ends after the paragraph's own `\n`, which is on its last line.
        val last = layout.getLineForOffset(maxOf(start, text.getSpanEnd(span) - 1))
        val letters = style.line(span.block)
        val padding = style.boxPadding(span.block)
        style.drawFrame(
            this, span.block, span.place, layout.width, layout.getParagraphDirection(first),
            above = layout.getLineTop(first).toFloat(),
            top = (layout.getLineBaseline(first) + letters.ascent - padding).toFloat(),
            bottom = layout.getLineBaseline(last) + letters.descent + padding + style.viewSpacing,
            below = layout.getLineBottom(last).toFloat(),
        )
    }

    /** All of them, on screen or not: Android keeps what a view drew when it only scrolls. Each is as tall as the letters. */
    private fun findMarked(layout: Layout): List<Marked> = buildList {
        for (span in text.getSpans(0, text.length, MarkSpan::class.java)) {
            val color = span.background ?: continue
            val from = text.getSpanStart(span)
            val to = text.getSpanEnd(span)
            for (line in layout.getLineForOffset(from)..layout.getLineForOffset(to)) {
                val start = maxOf(from, layout.getLineStart(line))
                val end = minOf(to, layout.getLineVisibleEnd(line))
                if (start >= end) continue
                val block = text.getSpans(start, start + 1, BlockSpan::class.java).firstOrNull() ?: continue
                val letters = style.line(block.block)
                val baseline = layout.getLineBaseline(line)
                layout.forEachRun(line, start, end) { left, right ->
                    add(Marked(style.faded(color, block.ticked), RectF(left, (baseline + letters.ascent).toFloat(), right, (baseline + letters.descent).toFloat())))
                }
            }
        }
    }

    override fun onMeasure(widthMeasureSpec: Int, heightMeasureSpec: Int) {
        style.fitIndents(MeasureSpec.getSize(widthMeasureSpec) - compoundPaddingLeft - compoundPaddingRight)
        super.onMeasure(widthMeasureSpec, heightMeasureSpec)
    }

    // Task boxes. They are drawn beside the text, so a touch on one is looked for here, before Android
    // takes it for the caret.

    /** The start of the item whose box a finger is on, from its touch until it lifts or scrolls away. */
    private var touchedBox: Int? = null

    /**
     * The start of the checklist item whose box is at this point of the view, or null. The target reaches
     * past the box on the outer side and up and down, and never onto the item's words.
     */
    private fun boxAt(x: Float, y: Float): Int? {
        val layout = layout ?: return null
        val row = y - totalPaddingTop
        if (row < 0 || row >= layout.height) return null
        val line = layout.getLineForVertical(row.toInt())
        val start = layout.getLineStart(line)
        val span = text.getSpans(start, start, BlockSpan::class.java).firstOrNull { text.getSpanStart(it) == start && !it.isEmpty } ?: return null
        if ((span.block as? EditorBlock.Item)?.kind != ListKind.TASK) return null
        val density = resources.displayMetrics.density
        // The gap below the last item is a tall one.
        if (row > layout.getLineBaseline(line) + style.line(span.block).descent + 8 * density) return null
        val fromEdge = if (layout.getParagraphDirection(line) > 0) x - totalPaddingLeft else width - totalPaddingRight - x
        val gap = style.markerGap(ListKind.TASK)
        val end = span.getLeadingMargin(true) - gap
        return start.takeIf { fromEdge >= end - style.boxSize - BOX_REACH * density && fromEdge < end + gap / 2f }
    }

    @SuppressLint("ClickableViewAccessibility") // The box is no click on the view. A screen reader has an action for it, below.
    override fun onTouchEvent(event: MotionEvent): Boolean {
        val isDown = event.actionMasked == MotionEvent.ACTION_DOWN
        if (isDown) touchedBox = if (event.isButtonPressed(MotionEvent.BUTTON_SECONDARY)) null else boxAt(event.x, event.y)
        val box = touchedBox ?: return super.onTouchEvent(event).also { if (event.actionMasked == MotionEvent.ACTION_UP) leaveRule() }
        if (event.actionMasked == MotionEvent.ACTION_UP || event.actionMasked == MotionEvent.ACTION_CANCEL) touchedBox = null
        if (event.actionMasked == MotionEvent.ACTION_UP && boxAt(event.x, event.y) == box) {
            playSoundEffect(SoundEffectConstants.CLICK)
            toggleTask(box)
        }
        return true
    }

    /** After a tap on a rule the caret goes past it: the next letter would take the rule's place. */
    private fun leaveRule() {
        val at = selection.takeIf { it.isCaret }?.start ?: return
        if (at < length() && typingState.block is EditorBlock.Rule) setSelection(at + 1)
    }

    /** A screen reader cannot reach a box, so the note offers Check or Uncheck while the caret is in a checklist's item. */
    override fun onInitializeAccessibilityNodeInfo(info: AccessibilityNodeInfo) {
        super.onInitializeAccessibilityNodeInfo(info)
        if (session == null || selectionStart < 0) return
        val item = engine.taskAt(selectionStart)?.second ?: return
        info.addAction(AccessibilityNodeInfo.AccessibilityAction(R.id.toggle_task, if (item.checked) EditorCommandCopy.UNCHECK else EditorCommandCopy.CHECK))
    }

    override fun performAccessibilityAction(action: Int, arguments: Bundle?): Boolean {
        if (action != R.id.toggle_task) return super.performAccessibilityAction(action, arguments)
        toggleTask(selection.start)
        // The action has another name now.
        sendAccessibilityEvent(AccessibilityEvent.TYPE_WINDOW_CONTENT_CHANGED)
        return true
    }

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? =
        super.onCreateInputConnection(outAttrs)?.let(::Connection)

    /**
     * The selection as it was when the keyboard's call came in. Android moves the caret to the
     * end of the selection before it replaces the text, so by then the selection is gone.
     */
    private var inputSelection: TextSelection? = null

    private inner class Connection(target: InputConnection) : InputConnectionWrapper(target, true) {
        /** Also tells the host when a word stops composing. Its letters often do not change then, so the watcher says nothing. */
        private inline fun input(run: () -> Boolean): Boolean {
            val composing = isComposing()
            inputSelection = selection
            try {
                return run().also { if (composing && !isComposing()) onEdit() }
            } finally {
                inputSelection = null
            }
        }

        private var batches = 0
        private var deletedInBatch = false

        override fun beginBatchEdit(): Boolean {
            batches++
            return super.beginBatchEdit()
        }

        override fun endBatchEdit(): Boolean {
            batches = maxOf(0, batches - 1)
            if (batches == 0) deletedInBatch = false
            return super.endBatchEdit()
        }

        /** What a keyboard types in the same batch as a delete replaces what it deleted. */
        private inline fun commit(run: () -> Boolean): Boolean {
            if (deletedInBatch) engine.correctDeleted()
            return input(run)
        }

        /** Gboard on Android 15 deletes the word, sends this, and then commits the new word. */
        override fun commitCorrection(info: CorrectionInfo?): Boolean {
            engine.correctDeleted()
            return super.commitCorrection(info)
        }

        override fun finishComposingText() = input { super.finishComposingText() }
        override fun commitText(text: CharSequence, cursor: Int) = commit { super.commitText(text, cursor) }
        override fun setComposingText(text: CharSequence, cursor: Int) = input { super.setComposingText(text, cursor) }

        // Android 13 and later call these forms.
        override fun setComposingText(text: CharSequence, cursor: Int, attribute: TextAttribute?) = input {
            if (Build.VERSION.SDK_INT >= 33) super.setComposingText(text, cursor, attribute) else super.setComposingText(text, cursor)
        }

        override fun commitText(text: CharSequence, cursor: Int, attribute: TextAttribute?) = commit {
            if (Build.VERSION.SDK_INT >= 33) super.commitText(text, cursor, attribute) else super.commitText(text, cursor)
        }

        /** Some keyboards delete one half of an emoji. A note holding half of one cannot be encrypted, so the other half goes too. */
        override fun deleteSurroundingText(before: Int, after: Int): Boolean {
            if (deletedAtListEdge(before, after)) return true
            deletedInBatch = batches > 0
            val composing = BaseInputConnection.getComposingSpanStart(text)
            val from = minOf(selection.start, if (composing < 0) Int.MAX_VALUE else composing) - before
            val to = maxOf(selection.end, BaseInputConnection.getComposingSpanEnd(text)) + after
            return super.deleteSurroundingText(
                if (before > 0 && text.cutsPair(from)) before + 1 else before,
                if (after > 0 && text.cutsPair(to)) after + 1 else after,
            )
        }

        private fun deletedAtListEdge(before: Int, after: Int) =
            after == 0 && before > 0 && atListEdge(EditorEngine::backspace) || before == 0 && after > 0 && atListEdge(EditorEngine::deleteForward)

        override fun deleteSurroundingTextInCodePoints(before: Int, after: Int): Boolean {
            if (deletedAtListEdge(before, after)) return true
            deletedInBatch = batches > 0
            return super.deleteSurroundingTextInCodePoints(before, after)
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        when (keyCode) {
            KeyEvent.KEYCODE_ENTER -> if (event.isShiftPressed) return true.also { insertHardBreak() }
            KeyEvent.KEYCODE_TAB -> if (event.hasNoModifiers()) return true.also { indent() } else if (event.hasModifiers(KeyEvent.META_SHIFT_ON)) return true.also { outdent() }
            KeyEvent.KEYCODE_DPAD_RIGHT -> if (event.hasNoModifiers()) engine.exitMark(selection)?.let {
                setSelection(it)
                settle()
                changed()
                return true
            }
            KeyEvent.KEYCODE_DEL -> if (atListEdge(EditorEngine::backspace)) return true
            KeyEvent.KEYCODE_FORWARD_DEL -> if (atListEdge(EditorEngine::deleteForward)) return true
        }
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyShortcut(keyCode: Int, event: KeyEvent): Boolean {
        if (event.isCtrlPressed && !event.isAltPressed) when (keyCode) {
            KeyEvent.KEYCODE_Z -> return true.also { if (event.isShiftPressed) redo() else undo() }
            KeyEvent.KEYCODE_Y -> return true.also { redo() }
            KeyEvent.KEYCODE_B -> return true.also { if (event.isShiftPressed) toggleQuote() else toggleMark(EditableMark.BOLD) }
            KeyEvent.KEYCODE_I -> return true.also { toggleMark(EditableMark.ITALIC) }
            KeyEvent.KEYCODE_U -> return true.also { toggleMark(EditableMark.UNDERLINE) }
            KeyEvent.KEYCODE_E -> return true.also { if (event.isShiftPressed) setAlign(NoteTextAlign.CENTER) else toggleMark(EditableMark.CODE) }
            KeyEvent.KEYCODE_L -> if (event.isShiftPressed) return true.also { setAlign(NoteTextAlign.LEFT) }
            KeyEvent.KEYCODE_R -> if (event.isShiftPressed) return true.also { setAlign(NoteTextAlign.RIGHT) }
            KeyEvent.KEYCODE_J -> if (event.isShiftPressed) return true.also { setAlign(NoteTextAlign.JUSTIFY) }
            KeyEvent.KEYCODE_S -> if (event.isShiftPressed) return true.also { toggleMark(EditableMark.STRIKE) }
            KeyEvent.KEYCODE_H -> if (event.isShiftPressed) return true.also { toggleMark(EditableMark.HIGHLIGHT) }
            KeyEvent.KEYCODE_K -> return true.also { onLinkKey() }
        }
        if (event.isCtrlPressed && event.isAltPressed && keyCode == KeyEvent.KEYCODE_C) return true.also { toggleCodeBlock() }
        return super.onKeyShortcut(keyCode, event)
    }

    /**
     * Keyboards with an undo button send this, and so does the selection menu. Android's own undo
     * keeps no marks, its copy keeps none either, and its paste brings the other app's fonts and links.
     */
    override fun onTextContextMenuItem(id: Int): Boolean {
        when (id) {
            android.R.id.undo -> undo()
            android.R.id.redo -> redo()
            android.R.id.copy -> copy(cut = false)
            android.R.id.cut -> copy(cut = true)
            android.R.id.paste -> paste(plainText = false)
            android.R.id.pasteAsPlainText -> paste(plainText = true)
            else -> return super.onTextContextMenuItem(id)
        }
        return true
    }

    /**
     * The caret, as tall as the letters beside it. Android's is as tall as the line, and a
     * paragraph's last line holds the gap below it. Android 9 has no way to set it.
     */
    private inner class Caret : Drawable() {
        private val width = 2 * resources.displayMetrics.density
        private val paint = Paint()
        private val letters = Paint()

        override fun getIntrinsicWidth() = width.roundToInt()

        override fun draw(canvas: Canvas) {
            val layout = layout ?: return
            val at = selectionStart.takeIf { it >= 0 } ?: return
            letters.typeface = style.face
            style.setLetters(letters, engine.typingState(TextSelection(at)).block)
            val baseline = layout.getLineBaseline(layout.getLineForOffset(at))
            val metrics = letters.fontMetrics
            paint.color = style.colors.accent
            canvas.drawRect(bounds.left.toFloat(), baseline + metrics.ascent, bounds.left + width, baseline + metrics.descent, paint)
        }

        override fun setAlpha(alpha: Int) = Unit
        override fun setColorFilter(filter: ColorFilter?) = Unit

        @Deprecated("Deprecated in Java")
        override fun getOpacity() = PixelFormat.TRANSLUCENT
    }

    private companion object {
        /** How far past a task box a touch still counts, in dp. */
        const val BOX_REACH = 20
        const val TOO_LONG_TO_COPY = "Could not copy. Select less and try again."
    }
}

/**
 * Where the letters from [start] until [end] are on [line]: [draw] gets the left and right edge of
 * each piece that runs one way. A piece that runs against its paragraph has its edges inside the
 * line, where Android's "secondary" position gives them.
 */
private inline fun Layout.forEachRun(line: Int, start: Int, end: Int, draw: (left: Float, right: Float) -> Unit) {
    val isLineRtl = getParagraphDirection(line) == Layout.DIR_RIGHT_TO_LEFT
    val lineEnd = getLineVisibleEnd(line)
    var from = start
    while (from < end) {
        val isRtl = isRtlCharAt(from)
        var to = from + 1
        while (to < end && isRtlCharAt(to) == isRtl) to++
        val isAgainst = isRtl != isLineRtl
        val near = if (isAgainst) getSecondaryHorizontal(from) else getPrimaryHorizontal(from)
        val far = when {
            to < lineEnd -> if (isAgainst) getSecondaryHorizontal(to) else getPrimaryHorizontal(to)
            // The next offset is on the next line, so the line's own edge, or where the opposite run began.
            isAgainst -> getPrimaryHorizontal((from downTo getLineStart(line)).takeWhile { isRtlCharAt(it) == isRtl }.last())
            else -> if (isLineRtl) getLineLeft(line) else getLineRight(line)
        }
        draw(minOf(near, far), maxOf(near, far))
        from = to
    }
}
