package com.yidhan.app.editor

import android.view.KeyEvent
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.widget.EditText

/**
 * Sends what a keyboard sends, through the view's own input connection. For the self-check and
 * the tests. The sequences are the ones Android documents for InputConnection. They are not
 * recordings of Gboard or Samsung Keyboard.
 */
internal class Keyboard(private val view: EditText) {
    val connection: InputConnection = view.onCreateInputConnection(EditorInfo())!!
    private var word = ""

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
