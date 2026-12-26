package com.yidhan.app.spike

import android.app.Activity
import android.content.Context
import android.os.Looper
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.widget.EditText
import android.widget.ScrollView
import java.time.Duration
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf

/** Shows [make]'s view in a real window, in a ScrollView as the spike's screen does. */
internal fun <T : EditText> showEditor(height: Int = 600, make: (Context) -> T): T {
    val activity = Robolectric.buildActivity(Activity::class.java).setup().get()
    val view = make(activity)
    val scroll = ScrollView(activity).apply { addView(view) }
    activity.setContentView(scroll)
    view.requestFocus()
    view.layoutIn(height)
    return view
}

/** Makes the ScrollView [height] tall and draws. A smaller height is what an open keyboard does. */
internal fun View.layoutIn(height: Int) {
    val scroll = parent as View
    scroll.layoutParams = scroll.layoutParams.apply { this.height = height }
    settleLooper()
    check(scroll.height == height) { "the window is too small: ${scroll.height}" }
}

internal fun settleLooper() = shadowOf(Looper.getMainLooper()).idle()

/**
 * Runs what a phone does on its next frames. Robolectric draws only when a layout is waiting,
 * and Android scrolls to the caret just before drawing, then animates the ScrollView.
 */
internal fun View.drawFrames() {
    settleLooper()
    viewTreeObserver.dispatchOnPreDraw()
    repeat(20) {
        shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(50))
        (parent as View).computeScroll()
    }
}

internal fun editorWith(vararg lines: String) =
    showEditor { SpikeEditText(it) }.apply { load(SpikeDocument.of(*lines)) }

/**
 * Sends what a keyboard sends, through the editor's own input connection. The sequences are
 * the ones Android documents for InputConnection. They are not recordings of Gboard or
 * Samsung Keyboard; the owner's device run supplies those.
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
    fun ctrl(code: Int) {
        view.dispatchKeyShortcutEvent(
            KeyEvent(0L, 0L, KeyEvent.ACTION_DOWN, code, 0, KeyEvent.META_CTRL_ON or KeyEvent.META_CTRL_LEFT_ON),
        )
    }
}
