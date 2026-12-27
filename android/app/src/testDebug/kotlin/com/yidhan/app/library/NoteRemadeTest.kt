package com.yidhan.app.library

import android.app.Activity
import android.app.Application
import android.app.Dialog
import android.os.Bundle
import android.view.View
import android.view.ViewGroup
import android.view.inputmethod.InputMethodManager
import android.widget.EditText
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.test.core.app.ApplicationProvider
import com.yidhan.app.editor.Keyboard
import com.yidhan.app.editor.NoteEditText
import com.yidhan.app.editor.NoteTitleEditText
import com.yidhan.app.session.SessionRoot
import com.yidhan.app.session.testTools
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.library.noteId
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotSame
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.cancel
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * Android makes the activity again when the phone is turned or its theme changes. The writer stays where
 * they were in the open note, and the keyboard opens only if it was open.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
class NoteRemadeTest {
    private val app = EditingApp()
    private val controller = Robolectric.buildActivity(ComponentActivity::class.java)

    private val content = object : Application.ActivityLifecycleCallbacks {
        override fun onActivityCreated(activity: Activity, state: Bundle?) {
            val tools = testTools(app.library, notes = app.notes)
            (activity as ComponentActivity).setContent { YidhanTheme(false) { SessionRoot(app.session, app.library, tools) } }
        }

        override fun onActivityStarted(activity: Activity) = Unit
        override fun onActivityResumed(activity: Activity) = Unit
        override fun onActivityPaused(activity: Activity) = Unit
        override fun onActivityStopped(activity: Activity) = Unit
        override fun onActivitySaveInstanceState(activity: Activity, state: Bundle) = Unit
        override fun onActivityDestroyed(activity: Activity) = Unit
    }

    private fun views(view: View): Sequence<View> = sequence {
        yield(view)
        if (view is ViewGroup) for (i in 0 until view.childCount) yieldAll(views(view.getChildAt(i)))
    }

    private inline fun <reified V : View> find(): V? = views(controller.get().window.decorView).filterIsInstance<V>().firstOrNull()
    private val body get() = checkNotNull(find<NoteEditText>())
    private val title get() = checkNotNull(find<NoteTitleEditText>())
    private val keyboard get() = app.context.getSystemService(InputMethodManager::class.java)
    private val isKeyboardOpen get() = shadowOf(keyboard).isSoftInputVisible

    private fun setKeyboard(isOpen: Boolean, view: View = body) {
        if (isOpen) keyboard.showSoftInput(view, 0) else keyboard.hideSoftInputFromWindow(view.windowToken, 0)
        assertEquals(isOpen, isKeyboardOpen)
    }

    /** The field with the caret, and the selection in it. */
    private val place: Triple<Class<out EditText>, Int, Int>? get() = listOf(title, body).firstOrNull { it.isFocused }?.let { Triple(it.javaClass, it.selectionStart, it.selectionEnd) }

    private fun at(field: Class<out EditText>, start: Int, end: Int) = Triple(field, start, end)

    @BeforeTest
    fun start() {
        ApplicationProvider.getApplicationContext<Application>().registerActivityLifecycleCallbacks(content)
        app.server.put(app.rows.note(1, "One", "<p>first words</p>"))
        app.unlock()
        controller.setup().windowFocusChanged(true)
        open()
    }

    @AfterTest
    fun stop() {
        controller.pause().stop().destroy()
        // A frame that Compose still waits for would hold up the next test.
        app.pass(1.seconds)
        ApplicationProvider.getApplicationContext<Application>().unregisterActivityLifecycleCallbacks(content)
        app.scope.cancel()
    }

    private fun open() {
        app.library.open(noteId(1))
        app.until { find<NoteEditText>() != null }
        app.pass()
    }

    private fun EditText.write(from: Int = length(), to: Int = from, withKeyboard: Boolean = true) {
        requestFocus()
        setSelection(from, to)
        setKeyboard(withKeyboard, this)
        app.pass()
    }

    /** Turns the phone. */
    private fun remake() {
        val before = body
        controller.recreate()
        app.until { find<NoteEditText>().let { it != null && it !== before } }
        app.pass()
        assertNotSame(before, body)
        // Android gives the new window the focus a little after its views are there.
        controller.windowFocusChanged(true)
        app.pass()
    }

    /** As Android does when a window goes: its keyboard closes. */
    private fun remakeWithKeyboardClosing() {
        val callbacks = object : Application.ActivityLifecycleCallbacks by content {
            override fun onActivityCreated(activity: Activity, state: Bundle?) {
                keyboard.hideSoftInputFromWindow(null, 0)
            }
        }
        val application = ApplicationProvider.getApplicationContext<Application>()
        application.registerActivityLifecycleCallbacks(callbacks)
        remake()
        application.unregisterActivityLifecycleCallbacks(callbacks)
    }

    // Where nothing may open

    @Test
    fun `with no field in use none gets the caret, and no keyboard opens`() {
        assertNull(place)
        remakeWithKeyboardClosing()
        assertNull(place)
        assertFalse(isKeyboardOpen)
    }

    @Test
    fun `a keyboard that was closed stays closed, and the caret stays`() {
        body.write(from = 5, withKeyboard = false)
        remakeWithKeyboardClosing()
        assertEquals(at(NoteEditText::class.java, 5, 5), place)
        assertFalse(isKeyboardOpen)
    }

    @Test
    fun `a note opened by the reader has no caret, also the one that was open when the phone turned`() {
        body.write()
        remakeWithKeyboardClosing()
        controller.get().onBackPressedDispatcher.onBackPressed()
        app.pass()
        keyboard.hideSoftInputFromWindow(null, 0)
        open()
        assertNull(place)
        assertFalse(isKeyboardOpen)
    }

    @Test
    fun `after a lock and an unlock no caret and no keyboard come back`() {
        body.write()
        remakeWithKeyboardClosing()
        body.write()
        setKeyboard(false)
        app.session.lock()
        controller.recreate()
        app.pass()
        app.unlockAgain()
        open()
        assertNull(place)
        assertFalse(isKeyboardOpen)
    }

    @Test
    fun `behind a dialog the note's keyboard does not open`() {
        body.write()
        val field = EditText(controller.get())
        val dialog = Dialog(controller.get()).apply { setContentView(field) }
        dialog.show()
        // As Android does, and Robolectric does not.
        controller.windowFocusChanged(false)
        field.requestFocus()
        app.pass()
        setKeyboard(true, field)
        remakeWithKeyboardClosing()
        dialog.dismiss()
        app.pass()
        // The caret waits behind it.
        assertEquals(at(NoteEditText::class.java, 11, 11), place)
        assertFalse(isKeyboardOpen)
    }

    @Test
    fun `a new note whose keyboard was closed does not open it again`() {
        controller.get().onBackPressedDispatcher.onBackPressed()
        app.pass()
        app.library.openNew(checkNotNull(app.notes.newNote()))
        app.until { find<NoteEditText>() != null }
        app.pass()
        assertTrue(title.isFocused && isKeyboardOpen)
        setKeyboard(false)
        remakeWithKeyboardClosing()
        assertTrue(title.isFocused)
        assertFalse(isKeyboardOpen)
    }

    // Where the writer goes on

    /** A send that ends while the note is being opened has it read twice. */
    @Test
    fun `a note that is read again stays under the writer`() {
        body.write(from = 5)
        val before = body
        app.notes.conflictSettled()
        app.pass()
        assertSame(before, body)
        assertEquals(at(NoteEditText::class.java, 5, 5), place)
    }

    @Test
    fun `the caret and the keyboard stay in the body, and the word goes on, time after time`() {
        body.write(from = 5)
        for (letters in listOf("ly", "!")) {
            Keyboard(body).commit(letters)
            val before = place
            remakeWithKeyboardClosing()
            assertEquals(before, place)
            assertTrue(isKeyboardOpen)
        }
        assertEquals("firstly! words", body.text.toString())
    }

    @Test
    fun `a word that is still composing goes on after it`() {
        body.write()
        Keyboard(body).compose("ha")
        remakeWithKeyboardClosing()
        Keyboard(body).compose("lf")
        app.notes.flush()
        assertEquals("first wordshalf", body.text.toString())
    }

    @Test
    fun `a selection stays, in the title too`() {
        body.write(2, 7)
        remakeWithKeyboardClosing()
        assertEquals(at(NoteEditText::class.java, 2, 7), place)
        title.write(1, 3)
        remakeWithKeyboardClosing()
        assertEquals(at(NoteTitleEditText::class.java, 1, 3), place)
        assertTrue(isKeyboardOpen)
    }

    @Test
    fun `the caret stays in words that could not be saved`() {
        title.setText("x".repeat(NoteValidation.MAX_TITLE_LENGTH + 1))
        app.pass(2.seconds)
        body.write(from = 3)
        Keyboard(body).commit("!")
        remakeWithKeyboardClosing()
        assertEquals("fir!st words", body.text.toString())
        assertEquals(at(NoteEditText::class.java, 4, 4), place)
        assertTrue(isKeyboardOpen)
    }
}
