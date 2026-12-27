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
import androidx.compose.ui.test.junit4.v2.createEmptyComposeRule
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
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.cancel
import org.junit.Rule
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
    @get:Rule
    val compose = createEmptyComposeRule()

    private val app = EditingApp()
    private val controller = Robolectric.buildActivity(ComponentActivity::class.java)
    private val activity get() = controller.get()

    /** Puts the app on every activity there is, as `MainActivity` does. */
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

    private inline fun <reified V : View> find(): V? = views(activity.window.decorView).filterIsInstance<V>().firstOrNull()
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
        controller.setup()
        setWindowFocus(true)
        open()
    }

    @AfterTest
    fun stop() {
        controller.pause().stop().destroy()
        ApplicationProvider.getApplicationContext<Application>().unregisterActivityLifecycleCallbacks(content)
        app.scope.cancel()
    }

    private fun open() {
        app.library.open(noteId(1))
        waitFor { find<NoteEditText>() != null }
        pass()
    }

    private fun waitFor(isDone: () -> Boolean) = compose.waitUntil(20_000) { isDone() }

    /** Lets everything run that is due, the screen's part too. */
    private fun pass(time: Duration = Duration.ZERO) {
        app.pass(time)
        compose.waitForIdle()
    }

    private fun setWindowFocus(hasFocus: Boolean) {
        controller.windowFocusChanged(hasFocus)
        pass()
    }

    private fun back() {
        activity.onBackPressedDispatcher.onBackPressed()
        pass()
    }

    private fun EditText.write(from: Int = length(), to: Int = from, withKeyboard: Boolean = true) {
        requestFocus()
        setSelection(from, to)
        setKeyboard(withKeyboard, this)
        pass()
    }

    /** Turns the phone. */
    private fun remake() {
        val before = body
        controller.recreate()
        waitFor { find<NoteEditText>().let { it != null && it !== before } }
        pass()
        assertNotSame(before, body)
        // Android gives the new window the focus a little after its views are there.
        setWindowFocus(true)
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
        back()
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
        pass()
        app.unlockAgain()
        open()
        assertNull(place)
        assertFalse(isKeyboardOpen)
    }

    @Test
    fun `behind a dialog the note's keyboard does not open`() {
        body.write()
        val field = EditText(activity)
        val dialog = Dialog(activity).apply { setContentView(field) }
        dialog.show()
        // As Android does, and Robolectric does not.
        setWindowFocus(false)
        field.requestFocus()
        pass()
        setKeyboard(true, field)
        remakeWithKeyboardClosing()
        dialog.dismiss()
        pass()
        // The caret waits behind it.
        assertEquals(at(NoteEditText::class.java, 11, 11), place)
        assertFalse(isKeyboardOpen)
    }

    @Test
    fun `a new note whose keyboard was closed does not open it again`() {
        back()
        app.library.openNew(checkNotNull(app.notes.newNote()))
        waitFor { find<NoteEditText>() != null }
        pass()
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
        pass()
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
        pass(2.seconds)
        body.write(from = 3)
        Keyboard(body).commit("!")
        remakeWithKeyboardClosing()
        assertEquals("fir!st words", body.text.toString())
        assertEquals(at(NoteEditText::class.java, 4, 4), place)
        assertTrue(isKeyboardOpen)
    }
}
