package com.yidhan.app.editor

import android.content.ClipData
import android.content.ClipboardManager
import android.os.SystemClock
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.inputmethod.CorrectionInfo
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.widget.EditText
import com.yidhan.core.notehtml.ListKind

/**
 * Sends what a keyboard sends, through the view's own input connection. For the self-check and
 * the tests. The sequences are the ones Android documents for InputConnection, except
 * [correct]. No Samsung Keyboard has been recorded.
 */
internal class Keyboard(private val view: EditText) {
    val connection: InputConnection = view.onCreateInputConnection(EditorInfo())!!
    private var word = ""

    init {
        // On a device the real keyboard is attached too, and may have taken over a word.
        connection.finishComposingText()
    }

    /** Types letters as one composing word, the whole word sent again for each letter. */
    fun compose(letters: String) {
        for (c in letters) {
            word += c
            connection.setComposingText(word, 1)
        }
    }

    /** Commits the composing word, as [corrected] if the keyboard changes it, then a space. */
    fun space(corrected: String = word) {
        connection.commitText(corrected, 1)
        word = ""
        connection.commitText(" ", 1)
    }

    /** Types words with a space between them. The last one stays composing. */
    fun type(text: String) = text.split(' ').forEachIndexed { i, next ->
        if (i > 0) space()
        compose(next)
    }

    /** Types a word letter by letter with nothing composing, as Gboard does on Android 15. */
    fun commit(letters: String) = letters.forEach { connection.commitText("$it", 1) }

    /** Gboard's correction of the word before the caret, recorded on an Android 15 emulator (2026-12-26). */
    fun correct(old: String, new: String) {
        connection.deleteSurroundingText(old.length, 0)
        connection.commitCorrection(CorrectionInfo(view.selectionStart, old, new))
        connection.commitText("$new ", 1)
    }

    fun finish() {
        connection.finishComposingText()
        word = ""
    }

    /** Taps into an existing word: the keyboard takes it over as its composing word. */
    fun adopt(from: Int, to: Int) {
        view.setSelection(to)
        connection.setComposingRegion(from, to)
        word = view.text.substring(from, to)
    }

    fun enter() {
        finish()
        connection.commitText("\n", 1)
    }

    fun backspace() {
        finish()
        connection.deleteSurroundingText(1, 0)
    }

    fun deleteForward() {
        finish()
        connection.deleteSurroundingText(0, 1)
    }

    /** Puts this on the clipboard and pastes it, as the selection menu does. */
    fun paste(text: String, html: String? = null) {
        val clip = if (html == null) ClipData.newPlainText("test", text) else ClipData.newHtmlText("test", text, html)
        view.context.getSystemService(ClipboardManager::class.java).setPrimaryClip(clip)
        view.onTextContextMenuItem(android.R.id.paste)
        word = ""
    }

    /** Copies or cuts the selection, as the selection menu does. */
    fun copy() = view.onTextContextMenuItem(android.R.id.copy)
    fun cut() = view.onTextContextMenuItem(android.R.id.cut)

    /** Pastes what is on the clipboard. */
    fun paste() {
        view.onTextContextMenuItem(android.R.id.paste)
        word = ""
    }

    fun key(code: Int, meta: Int = 0) {
        val now = 0L
        view.dispatchKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, code, 0, meta))
        view.dispatchKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_UP, code, 0, meta))
    }

    /** The window sends Ctrl with a letter here when no view took it as typing. */
    fun ctrl(code: Int, meta: Int = 0) {
        view.dispatchKeyShortcutEvent(
            KeyEvent(0L, 0L, KeyEvent.ACTION_DOWN, code, 0, KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_LEFT_ON or meta),
        )
    }
}

/** A finger on the view: down, through [moves], and up, or [last], where it ended. */
internal fun View.tap(x: Float, y: Float, vararg moves: Pair<Float, Float>, last: Int = MotionEvent.ACTION_UP) {
    val down = SystemClock.uptimeMillis()
    fun send(action: Int, at: Pair<Float, Float>) = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, at.first, at.second, 0).run {
        dispatchTouchEvent(this)
        recycle()
    }
    send(MotionEvent.ACTION_DOWN, x to y)
    moves.forEach { send(MotionEvent.ACTION_MOVE, it) }
    send(last, moves.lastOrNull() ?: (x to y))
}

/** The middle of the box of the checklist item that starts at [at], in the view. */
internal fun NoteEditText.box(at: Int): Pair<Float, Float> {
    val line = layout.getLineForOffset(at)
    return totalPaddingLeft + layout.getPrimaryHorizontal(at) - style.markerGap(ListKind.TASK) - style.boxSize / 2 to
        totalPaddingTop + layout.getLineBaseline(line) - 0.3f * style.em
}

internal fun NoteEditText.tapBox(at: Int) = box(at).let { (x, y) -> tap(x, y) }
