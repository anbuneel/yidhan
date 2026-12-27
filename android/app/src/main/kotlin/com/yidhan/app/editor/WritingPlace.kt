package com.yidhan.app.editor

import android.view.View
import android.view.ViewTreeObserver
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat

/** Where the writer is in an open note: the field with the caret, the selection in it, and whether the keyboard is open for it. It holds no words. */
internal class WritingPlace(val isInTitle: Boolean, val start: Int, val end: Int, val hasKeyboard: Boolean)

/** Null when neither field has the caret. */
internal fun OpenNote.writingPlace(isKeyboardOpen: (View) -> Boolean): WritingPlace? {
    val field = listOf(title, editor).firstOrNull { it.isFocused } ?: return null
    return WritingPlace(field === title, field.selectionStart, field.selectionEnd, field.hasKeyboard && isKeyboardOpen(field))
}

/** Goes on at [place], in the same words on another screen. */
internal fun OpenNote.goTo(place: WritingPlace) {
    val field = if (place.isInTitle) title else editor
    field.requestFocus()
    field.setSelection(place.start.coerceIn(0, field.length()), place.end.coerceIn(0, field.length()))
    if (place.hasKeyboard) field.openKeyboard()
}

private val View.input get() = context.getSystemService(InputMethodManager::class.java)

/**
 * Whether the keyboard, open or not, is for this field. A dialog over the note takes both of these away. A
 * window that is about to go may have lost the first.
 */
private val View.hasKeyboard get() = hasWindowFocus() || input?.isActive(this) == true

/** Whether there is a keyboard on screen, whichever field it is for. */
internal fun View.isKeyboardOpen(): Boolean = ViewCompat.getRootWindowInsets(this)?.isVisible(WindowInsetsCompat.Type.ime()) == true

/** Android shows no keyboard for a window without the focus. A new activity's window gets that a little after its views. */
internal fun EditText.openKeyboard() {
    fun show() = post { if (isFocused) input?.showSoftInput(this, 0) }
    if (hasWindowFocus()) {
        show()
        return
    }
    viewTreeObserver.addOnWindowFocusChangeListener(
        object : ViewTreeObserver.OnWindowFocusChangeListener {
            override fun onWindowFocusChanged(hasFocus: Boolean) {
                if (!hasFocus) return
                viewTreeObserver.removeOnWindowFocusChangeListener(this)
                show()
            }
        },
    )
}
