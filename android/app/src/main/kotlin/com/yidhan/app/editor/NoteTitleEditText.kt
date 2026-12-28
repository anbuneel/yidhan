package com.yidhan.app.editor

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Rect
import android.os.Build
import android.text.Editable
import android.text.InputType
import android.text.TextWatcher
import android.util.TypedValue
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputConnectionWrapper
import android.view.inputmethod.InputMethodManager
import android.view.inputmethod.TextAttribute
import android.widget.EditText
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import com.yidhan.core.library.NotePreview
import kotlin.math.roundToInt

/**
 * The title of the open note: plain text, stored as typed (`NoteTitleField.swift`). `<b>` stays
 * the three characters.
 *
 * Return goes to the body and types nothing, as on the web. A pasted line end stays, as the
 * web's field keeps it. A title over the limit is not cut: the save fails and says so.
 */
@SuppressLint("AppCompatCustomView", "ViewConstructor")
class NoteTitleEditText internal constructor(context: Context, title: String, colors: EditorColors, scale: Float = 1f) : EditText(context) {
    /** The title changed, or its last word stopped composing. */
    var onEdit: () -> Unit = {}

    /** Return was pressed. */
    var onReturn: () -> Unit = {}

    /** The title as it is on screen, a word still being composed included. */
    val title: String get() = text.toString()

    /** Goes up with every change of [title]. Compose sees it. */
    internal var version by mutableIntStateOf(0)
        private set

    val isComposing: Boolean get() = BaseInputConnection.getComposingSpanStart(text) >= 0

    init {
        // One line to the keyboard, which then shows Next for Return. A long title still wraps.
        inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES or InputType.TYPE_TEXT_FLAG_AUTO_CORRECT
        setHorizontallyScrolling(false)
        maxLines = Int.MAX_VALUE
        transformationMethod = null
        // This also takes off the limit of 5,000 characters Android 13 puts on one line. It cuts words off without a sign.
        filters = arrayOf(PlainLineEnds)
        imeOptions = EditorInfo.IME_ACTION_NEXT or EditorInfo.IME_FLAG_NO_EXTRACT_UI or EditorInfo.IME_FLAG_NO_FULLSCREEN
        background = null
        gravity = Gravity.TOP or Gravity.START
        includeFontPadding = false
        typeface = EditorStyle(context, colors).face
        // The reader's title (`ReaderScreen`).
        setTextSize(TypedValue.COMPLEX_UNIT_SP, 32f * scale)
        setLineSpacing(TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, 39f * scale, resources.displayMetrics) - paint.getFontMetricsInt(null), 1f)
        hint = NotePreview.UNTITLED
        // As in `NoteEditText`: the note's words stay in the app.
        isSaveEnabled = false
        importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO
        setColors(colors)
        setText(title)
        addTextChangedListener(object : TextWatcher {
            override fun beforeTextChanged(s: CharSequence, start: Int, count: Int, after: Int) = Unit
            override fun onTextChanged(s: CharSequence, start: Int, before: Int, count: Int) {
                version++
            }

            override fun afterTextChanged(s: Editable) = onEdit()
        })
        setOnEditorActionListener { _, _, event ->
            // With an event this is a Return key, which comes once down and once up.
            if (event == null || event.action == KeyEvent.ACTION_DOWN) leaveForBody()
            true
        }
    }

    private fun leaveForBody() {
        endWord()
        onReturn()
    }

    private fun endWord() {
        if (!isComposing) return
        settle()
        onEdit()
    }

    /** A tap on the body leaves the last word composing, and the title would be saved without it. */
    override fun onFocusChanged(focused: Boolean, direction: Int, previous: Rect?) {
        super.onFocusChanged(focused, direction, previous)
        if (!focused) endWord()
    }

    internal fun setColors(colors: EditorColors) {
        setTextColor(colors.heading)
        setHintTextColor(colors.placeholder)
        highlightColor = colors.selection
        if (Build.VERSION.SDK_INT >= 29) {
            for (handle in listOf(textSelectHandle, textSelectHandleLeft, textSelectHandleRight)) handle?.mutate()?.setTint(colors.accent)
            textCursorDrawable = textCursorDrawable?.mutate()?.apply { setTint(colors.accent) }
        }
    }

    /** Shows another title. Undo cannot bring the old one back: Android forgets its steps when a text is set. */
    internal fun replace(title: String) {
        settle()
        setText(title)
    }

    /** Ends the word being composed, keeping its letters. */
    fun settle() {
        if (!isComposing) return
        clearComposingText()
        context.getSystemService(InputMethodManager::class.java)?.restartInput(this)
    }

    /** A title has no styles to paste. */
    override fun onTextContextMenuItem(id: Int): Boolean =
        super.onTextContextMenuItem(if (id == android.R.id.paste) android.R.id.pasteAsPlainText else id)

    override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection? =
        super.onCreateInputConnection(outAttrs)?.let(::Connection)

    private inner class Connection(target: InputConnection) : InputConnectionWrapper(target, true) {
        /** Some keyboards type the line end instead of pressing Next. */
        private fun isReturn(text: CharSequence): Boolean {
            if (text.length != 1 || text[0] != '\n') return false
            leaveForBody()
            return true
        }

        /** Ending a word often changes no letter, so the watcher says nothing. */
        private inline fun ending(run: () -> Boolean): Boolean {
            val composing = isComposing
            return run().also { if (composing && !isComposing) onEdit() }
        }

        override fun finishComposingText() = ending { super.finishComposingText() }
        override fun commitText(text: CharSequence, cursor: Int) = isReturn(text) || ending { super.commitText(text, cursor) }

        override fun commitText(text: CharSequence, cursor: Int, attribute: TextAttribute?) = isReturn(text) || ending {
            if (Build.VERSION.SDK_INT >= 33) super.commitText(text, cursor, attribute) else super.commitText(text, cursor)
        }
    }
}
