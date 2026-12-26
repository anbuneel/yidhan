package com.yidhan.app.letters

import android.app.Activity
import android.app.Application
import android.content.ClipboardManager
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Parcel
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.view.inspector.WindowInspector
import androidx.activity.ComponentActivity
import androidx.activity.ComponentDialog
import androidx.activity.compose.setContent
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.core.content.IntentCompat
import com.yidhan.app.drawSamples
import com.yidhan.app.editor.Keyboard
import com.yidhan.app.editor.NoteEditText
import com.yidhan.app.editor.NoteTitleEditText
import com.yidhan.app.gallery.letterSamples
import com.yidhan.app.library.EditingApp
import com.yidhan.app.session.SessionRoot
import com.yidhan.app.session.testTools
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.editor.NoteSaveCopy
import com.yidhan.core.letters.LetterCipher
import com.yidhan.core.letters.LetterCopy
import com.yidhan.core.letters.LetterLink
import com.yidhan.core.letters.LetterNotice
import com.yidhan.core.letters.LetterPayload
import com.yidhan.core.letters.LetterProblem
import com.yidhan.core.letters.LetterRefusal
import com.yidhan.core.letters.LetterServerException
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.ServerNoteRow
import com.yidhan.core.library.noteId
import com.yidhan.core.notehtml.ReadOnlyReason
import com.yidhan.core.session.SetupCopy
import com.yidhan.core.share.NoteShareCopy
import java.io.File
import java.net.URI
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.cancel
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import org.robolectric.shadows.ShadowDialog

/** "Share as letter" in the whole app, over a store on this device and tables in memory. Where it may not be comes first. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class LetterDialogTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private var app = EditingApp()
    private val letters get() = app.letters

    @AfterTest
    fun stop() = app.scope.cancel()

    private fun show(vararg rows: ServerNoteRow) {
        rows.forEach(app.server::put)
        app.unlock()
        draw()
    }

    private fun draw() {
        val tools = testTools(app.library, notes = app.notes)
        compose.runOnUiThread { compose.activity.setContent { YidhanTheme(false) { SessionRoot(app.session, app.library, tools) } } }
        compose.waitForIdle()
    }

    private inline fun <reified V : View> find(): V? = views(compose.activity.window.decorView).filterIsInstance<V>().firstOrNull()
    private fun views(view: View): Sequence<View> = sequence {
        yield(view)
        if (view is ViewGroup) for (i in 0 until view.childCount) yieldAll(views(view.getChildAt(i)))
    }

    private val editor get() = checkNotNull(find<NoteEditText>())
    private fun waitFor(isDone: () -> Boolean) = compose.waitUntil(20_000) { isDone() }
    private fun isShown(text: String) = compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty()
    private fun tap(text: String) = compose.onNodeWithText(text).performScrollTo().performClick()
    private fun back() = compose.onNodeWithContentDescription(LibraryCopy.BACK).performClick()

    private fun open(name: String = "One") {
        compose.onNodeWithText(name).performClick()
        waitFor { find<NoteEditText>() != null }
    }

    private fun openMenu() {
        waitFor { compose.onAllNodesWithContentDescription(NoteShareCopy.MENU).fetchSemanticsNodes().isNotEmpty() }
        compose.onNodeWithContentDescription(NoteShareCopy.MENU).performClick()
        compose.onNodeWithText(NoteShareCopy.PDF).assertIsDisplayed()
    }

    private fun share() {
        openMenu()
        compose.onNodeWithText(LetterCopy.MENU_ITEM).performClick()
        compose.waitForIdle()
    }

    private fun makeLink(): String {
        tap(LetterCopy.CREATE)
        return waitForLink()
    }

    private fun waitForLink(): String {
        waitFor { app.notes.letter?.state?.value?.link != null }
        compose.waitForIdle()
        return app.notes.letter!!.state.value.link!!
    }

    private fun opened(link: String): LetterPayload {
        val parts = assertNotNull(LetterLink.parse(URI(link).rawPath, URI(link).rawFragment))
        return LetterCipher.decrypt(letters.rows.values.single { it.token == parts.token.value }.encrypted, parts.token, parts.key)
    }

    private fun type(words: String) = compose.runOnIdle {
        editor.requestFocus()
        editor.setSelection(editor.length())
        Keyboard(editor).commit(words)
    }

    // Where there is no letter

    @Test
    fun `a real account's share menu has no letter, and nothing is asked`() {
        app = EditingApp(mayEdit = false)
        show()
        compose.onNodeWithText("First fake note").performClick()
        openMenu()
        compose.onAllNodesWithText(LetterCopy.MENU_ITEM).assertCountEquals(0)
        compose.runOnUiThread { app.notes.shareAsLetter() }
        assertNull(app.notes.letter)
        assertEquals(emptyList(), letters.requests)
    }

    @Test
    fun `a note the editor cannot keep has no letter, as on the iPhone`() {
        show(app.rows.note(1, "One", "<p>see <a href=\"https://example.test\">this</a></p>"))
        compose.onNodeWithText("One").performClick()
        waitFor { isShown(LibraryCopy.editOnWeb(ReadOnlyReason.LINK)) }
        openMenu()
        compose.onAllNodesWithText(LetterCopy.MENU_ITEM).assertCountEquals(0)
    }

    @Test
    fun `words that cannot be saved open no sheet, and stay on screen with their banner`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        open()
        compose.runOnIdle { find<NoteTitleEditText>()!!.setText("x".repeat(NoteValidation.MAX_TITLE_LENGTH + 1)) }
        share()
        waitFor { isShown(NoteSaveCopy.RETRY) }
        assertNull(app.notes.letter)
        compose.onAllNodesWithText(LetterCopy.INTRO).assertCountEquals(0)
        assertEquals(emptyList(), letters.requests)
    }

    @Test
    fun `a new note with no words says so and asks nothing`() {
        show(app.rows.note(1, "One"))
        compose.onNodeWithContentDescription(LibraryCopy.NEW_NOTE).performClick()
        waitFor { find<NoteEditText>() != null }
        share()
        compose.onNodeWithText(LetterCopy.refusal(LetterRefusal.EMPTY)).assertIsDisplayed()
        assertEquals(emptyList(), letters.requests)
    }

    @Test
    fun `words not sent yet are waited for, and the letter then has them`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        open()
        app.server.isDown = true
        type("b")
        share()
        waitFor { isShown(LetterCopy.refusal(LetterRefusal.NOT_SYNCED)) }
        compose.onAllNodesWithText(LetterCopy.CREATE).assertCountEquals(0)
        assertEquals(emptyList(), letters.writes)
        app.server.isDown = false
        app.wait { app.library.load().join() }
        waitFor { isShown(LetterCopy.CREATE) }
        assertEquals("One" to "<p>ab</p>", opened(makeLink()).run { title to content })
    }

    @Test
    fun `a note that another device faded closes the sheet with it`() {
        show(app.rows.note(1, "One", "<p>a</p>"), app.rows.note(2, "Two"))
        open()
        share()
        makeLink()
        app.server.put(app.rows.note(1, "One", "<p>a</p>", deletedAt = "2026-12-20T00:00:00+00:00"))
        app.wait { app.library.load().join() }
        waitFor { find<NoteEditText>() == null }
        compose.waitForIdle()
        assertNull(app.notes.letter)
        compose.onAllNodesWithText(LetterCopy.INTRO).assertCountEquals(0)
    }

    // The link

    /** Holds what Android keeps of the activity. */
    private val keeps = object : Application.ActivityLifecycleCallbacks {
        lateinit var state: Bundle
        // The same bundle is filled further after this.
        override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) { state = outState }
        override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
        override fun onActivityStarted(activity: Activity) = Unit
        override fun onActivityResumed(activity: Activity) = Unit
        override fun onActivityPaused(activity: Activity) = Unit
        override fun onActivityStopped(activity: Activity) = Unit
        override fun onActivityDestroyed(activity: Activity) = Unit
    }

    private fun bytes(state: Bundle): String {
        val parcel = Parcel.obtain()
        parcel.writeBundle(state)
        return parcel.marshall().toString(Charsets.ISO_8859_1).replace("\u0000", "").also { parcel.recycle() }
    }

    /** Every byte the app has written. */
    private fun files() = app.context.dataDir.walk().filter(File::isFile).joinToString("") { it.readText(Charsets.ISO_8859_1) }

    @Test
    fun `the link is in a secure window, survives a turn of the phone, and is written nowhere`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        open()
        share()
        val link = makeLink()
        compose.onNodeWithText(link).performScrollTo().assertIsDisplayed()
        if (Build.VERSION.SDK_INT >= 29) {
            val windows = WindowInspector.getGlobalWindowViews().map { it.layoutParams as WindowManager.LayoutParams }
            assertTrue(windows.size > 1 && windows.all { it.flags and WindowManager.LayoutParams.FLAG_SECURE != 0 })
        }
        val key = link.substringAfter("#k=")
        val token = link.substringAfter("/s/").take(22)

        app.context.let { it as Application }.registerActivityLifecycleCallbacks(keeps)
        compose.activityRule.scenario.recreate()
        draw()
        waitFor { find<NoteEditText>() != null && isShown(link) }
        val (state, files) = bytes(keeps.state) to files()
        // The scans see what is there.
        assertTrue("android:viewHierarchyState" in state && "syncQueue" in files)
        for (secret in listOf(key, token)) assertFalse(secret in state || secret in files)
        tap(LetterCopy.DONE)
        assertNull(app.notes.letter)
        // It cannot be shown again.
        share()
        compose.onNodeWithText(LetterCopy.ALREADY_SHARED).performScrollTo().assertIsDisplayed()
        compose.onAllNodesWithText(link).assertCountEquals(0)
    }

    @Test
    fun `a lock takes the link away, and it does not come back with the note`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        open()
        share()
        val link = makeLink()
        val sheet = app.notes.letter!!
        compose.runOnUiThread { app.session.lock() }
        compose.waitForIdle()
        assertNull(app.notes.letter)
        assertNull(sheet.state.value.link)
        assertFalse(isShown(link))
        app.unlockAgain()
        waitFor { isShown("One") }
        open()
        compose.waitForIdle()
        compose.onAllNodesWithText(LetterCopy.INTRO).assertCountEquals(0)
    }

    @Test
    fun `leaving the note closes the sheet, and a write on its way keeps it open`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        open()
        share()
        val gate = CompletableDeferred<Unit>()
        letters.before = { if (it == "insert") gate.await() }
        tap(LetterCopy.CREATE)
        compose.onNodeWithText(LetterCopy.CREATING).assertExists()
        compose.onNodeWithText(LetterCopy.DONE).performScrollTo().assertIsNotEnabled().performClick()
        // The dialog's own window gets the back button.
        fun backInDialog() = compose.runOnUiThread { (ShadowDialog.getLatestDialog() as ComponentDialog).onBackPressedDispatcher.onBackPressed() }
        backInDialog()
        assertNotNull(app.notes.letter)
        gate.complete(Unit)
        waitForLink()
        backInDialog()
        compose.waitForIdle()
        assertNull(app.notes.letter)
        assertNotNull(find<NoteEditText>())

        share()
        compose.runOnUiThread { app.library.close() }
        compose.waitForIdle()
        assertNull(app.notes.letter)
        assertNull(find<NoteEditText>())
    }

    @Test
    fun `Copy marks the link as a secret, and Share gives it to a share sheet outside the recent apps`() {
        show(app.rows.note(1, "One", "<p>a</p>"))
        open()
        share()
        val link = makeLink()
        val clipboard = compose.activity.getSystemService(ClipboardManager::class.java)
        assertNull(clipboard.primaryClip)
        tap(SetupCopy.COPY)
        val clip = clipboard.primaryClip!!
        assertEquals(link, clip.getItemAt(0).text)
        assertTrue(clip.description.extras.getBoolean("android.content.extra.IS_SENSITIVE"))
        assertFalse("yidhan.vercel.app" in clip.description.toString())

        tap(LetterCopy.SHARE)
        val chooser = shadowOf(compose.activity).nextStartedActivity
        assertEquals(Intent.ACTION_CHOOSER, chooser.action)
        assertTrue(chooser.flags and Intent.FLAG_ACTIVITY_NEW_TASK != 0)
        val send = checkNotNull(IntentCompat.getParcelableExtra(chooser, Intent.EXTRA_INTENT, Intent::class.java))
        assertEquals(link, send.getStringExtra(Intent.EXTRA_TEXT))
        assertEquals("text/plain", send.type)
    }

    // Where it works

    @Test
    fun `a letter is made, given another end, stopped and made again`() {
        show(app.rows.note(1, "Fake title", "<p>a</p><ul><li><p>b</p></li></ul>"))
        open("Fake title")
        share()
        compose.onNodeWithText(LetterCopy.INCLUDE_TITLE).performScrollTo().assertIsOff().performClick()
        tap("30 days")
        val link = makeLink()
        assertTrue(link.startsWith("https://yidhan.vercel.app/s/") && "/fake-title#k=" in link)
        assertEquals("Fake title" to "<p>a</p><ul><li><p>b</p></li></ul>", opened(link).run { title to content })
        compose.onNodeWithText(LetterCopy.notice(LetterNotice.CREATED)).performScrollTo().assertIsDisplayed()
        tap("1 day")
        waitFor { letters.requests.last() == "expiry" }
        compose.onNodeWithText(link).assertExists()
        tap(LetterCopy.STOP)
        waitFor { isShown(LetterCopy.notice(LetterNotice.STOPPED)) }
        compose.onAllNodesWithText(link).assertCountEquals(0)
        letters.before = { throw LetterServerException(LetterServerException.Failure.NO_ANSWER) }
        tap(LetterCopy.CREATE)
        waitFor { isShown(LetterCopy.problem(LetterProblem.OFFLINE)) }
        letters.before = {}
        assertTrue(makeLink() != link)
        assertEquals(1, letters.rows.size)
    }

    @Test
    @Config(sdk = [35])
    fun `every sample draws`() = compose.drawSamples(letterSamples, "letter-gallery")
}
