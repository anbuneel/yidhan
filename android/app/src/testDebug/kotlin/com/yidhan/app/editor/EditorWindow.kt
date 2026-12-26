package com.yidhan.app.editor

import android.app.Activity
import android.content.Context
import android.os.Looper
import android.view.View
import android.widget.EditText
import android.widget.ScrollView
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.NoteOpening
import com.yidhan.core.editor.openNote
import java.time.Duration
import org.robolectric.Robolectric
import org.robolectric.Shadows.shadowOf

internal fun activity(): Activity = Robolectric.buildActivity(Activity::class.java).setup().get()

/** Shows [make]'s view in a real window, in a ScrollView as `NoteEditor` does. */
internal fun <T : EditText> showEditor(height: Int = 600, make: (Context) -> T): T {
    val activity = activity()
    val view = make(activity)
    val scroll = ScrollView(activity).apply { addView(view) }
    activity.setContentView(scroll)
    view.requestFocus()
    view.layoutIn(height)
    return view
}

/** The editor on a note, with the caret at its start. */
internal fun editorWith(html: String, height: Int = 600): NoteEditText {
    val note = (openNote(html) as? NoteOpening.Editable ?: error("does not open: $html")).note
    // Focus puts the caret at the end.
    return showEditor(height) { EditorSelfCheck.newEditor(it, note) }.apply { setSelection(0) }
}

/** What a save would store now. Taking it makes it the saved version. */
internal fun NoteEditText.saved(): String = when (val save = takeSave()) {
    is EditorSave.Html -> save.html
    else -> save.toString()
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
