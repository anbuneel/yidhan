package com.yidhan.app.library

import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertHasNoClickAction
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasScrollToIndexAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithContentDescription
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollToIndex
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.height
import com.yidhan.app.drawSamples
import com.yidhan.app.gallery.librarySamples
import com.yidhan.app.renderer.LocalReadingScale
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.LibraryTag
import com.yidhan.core.library.noteId
import com.yidhan.core.session.SignInCopy
import com.yidhan.core.settings.LibraryViewChoice
import com.yidhan.core.settings.SettingsCopy
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The library and the reader, on the JVM. Every note is fake. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class LibraryScreenTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val now = Instant.parse("2026-12-26T09:30:00Z")
    private val calls = mutableListOf<String>()
    private var state by mutableStateOf<LibraryState>(LibraryState.Loading)

    private fun note(number: Int, title: String = "Note $number") =
        LibraryNote(noteId(number), LibraryNote.Opened(NoteText(title, "<p>Body $number</p>")), editedAt = now)

    private val locked = LibraryNote(noteId(99), opened = null, editedAt = now)

    private var view by mutableStateOf(LibraryViewChoice.CARDS)

    private fun show(first: LibraryState, fontScale: Float = 1f) {
        state = first
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, fontScale)) {
                YidhanTheme(false) {
                    LibraryScreen(
                        state, now, onOpen = { calls += "open $it" }, onClose = { calls += "close" },
                        onLoad = { calls += "load" }, onLock = { calls += "lock" }, onSignOut = { calls += "sign out" },
                        onSettings = { calls += "settings" }, view = view, onView = { view = it },
                    )
                }
            }
        }
    }

    // Where it should not fire

    @Test
    fun `a locked card opens nothing, and only its button does anything`() {
        show(LibraryState.Loaded(listOf(locked)))
        compose.onNodeWithText(LibraryCopy.LOCKED_TITLE).assertHasNoClickAction().performClick()
        compose.onNodeWithText(LibraryCopy.LOCKED_BODY).assertHasNoClickAction().performClick()
        assertEquals(emptyList(), calls)
        compose.onNodeWithText(LibraryCopy.RETRY).assertHasClickAction().performClick()
        assertEquals(listOf("load"), calls)
    }

    @Test
    fun `system back closes the reader and does nothing in the list`() {
        val notes = listOf(note(1))
        show(LibraryState.Loaded(notes, open = notes[0]))
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.onNodeWithContentDescription(LibraryCopy.BACK).performClick()
        assertEquals(listOf("close", "close"), calls)
        state = LibraryState.Loaded(notes)
        compose.waitForIdle()
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        assertEquals(listOf("close", "close"), calls)
    }

    @Test
    fun `a short drag, a scroll and a fling to the top do not refresh, and a long drag does`() {
        show(LibraryState.Loaded((1..30).map(::note)))
        val top = compose.onNodeWithText("This week").getUnclippedBoundsInRoot().top
        fun drag(byDp: Float, back: Float = 0f) {
            compose.onRoot().performTouchInput {
                val start = Offset(centerX, height * 0.4f)
                down(start)
                repeat(10) { moveBy(Offset(0f, byDp * density / 10)) }
                if (back != 0f) repeat(10) { moveBy(Offset(0f, back * density / 10)) }
                advanceEventTime(500)
                up()
            }
            compose.waitForIdle()
        }
        drag(60f)
        drag(250f, back = -250f)
        assertEquals(emptyList(), calls)
        // From further down, the same drag only scrolls.
        compose.onNode(hasScrollToIndexAction()).performScrollToIndex(20)
        drag(250f)
        assertEquals(emptyList(), calls)
        // A flick that reaches the top on its own.
        compose.onNode(hasScrollToIndexAction()).performScrollToIndex(2)
        compose.onRoot().performTouchInput {
            down(Offset(centerX, height * 0.4f))
            repeat(4) { moveBy(Offset(0f, 25 * density), delayMillis = 8) }
            up()
        }
        compose.waitForIdle()
        assertEquals(emptyList(), calls)
        assertEquals(top, compose.onNodeWithText("This week").getUnclippedBoundsInRoot().top, "a gap is left over the list")
        drag(250f)
        assertEquals(listOf("load"), calls)
    }

    @Test
    fun `a failed refresh of an empty library does not say there are no notes`() {
        show(LibraryState.Loaded(emptyList(), refreshFailure = LibraryFailure.OFFLINE))
        compose.onAllNodesWithText(LibraryCopy.EMPTY_TITLE).assertCountEquals(0)
        compose.onNodeWithText(LibraryCopy.failureTitle(LibraryFailure.OFFLINE)).assertIsDisplayed()
        state = LibraryState.Loaded(emptyList())
        compose.onNodeWithText(LibraryCopy.EMPTY_TITLE).assertIsDisplayed()
    }

    @Test
    fun `a refresh and its failure are said above the list, wherever it is scrolled to`() {
        val loaded = LibraryState.Loaded((1..30).map(::note))
        show(loaded)
        for (index in listOf(0, 20)) {
            compose.onNode(hasScrollToIndexAction()).performScrollToIndex(index)
            state = loaded.copy(isRefreshing = true)
            compose.onNodeWithText(LibraryCopy.REFRESHING).assertIsDisplayed()
            state = loaded.copy(refreshFailure = LibraryFailure.SERVER)
            compose.onNodeWithText(LibraryCopy.refreshFailed(LibraryFailure.SERVER)).assertIsDisplayed()
            state = loaded
            compose.waitForIdle()
        }
    }

    @Test
    fun `a locked row opens nothing, and only its button does anything`() {
        view = LibraryViewChoice.LIST
        show(LibraryState.Loaded(listOf(locked, note(1))))
        compose.onNodeWithText(LibraryCopy.LOCKED_TITLE).assertHasNoClickAction().performClick()
        assertEquals(emptyList(), calls)
        compose.onNodeWithText(LibraryCopy.RETRY).performClick()
        compose.onNodeWithText("Note 1").performClick()
        assertEquals(listOf("load", "open ${noteId(1)}"), calls)
    }

    // What it does

    @Test
    fun `the View menu turns cards into rows and back, with one tag and one line of preview`() {
        val tagged = note(1).copy(
            opened = LibraryNote.Opened(NoteText("Note 1", "<p>First line</p><p>Second line</p>")),
            tags = listOf("garden", "home", "winter").map { LibraryTag(it, it) },
        )
        show(LibraryState.Loaded(listOf(tagged)))
        compose.onNodeWithText("garden · home +1", substring = true).assertIsDisplayed()
        compose.onNodeWithContentDescription("View: Cards").performClick()
        compose.onNode(hasText("Cards") and isSelected()).assertIsDisplayed()
        compose.onNodeWithText("List").performClick()
        compose.onNodeWithText("garden +2", substring = true).assertIsDisplayed()
        compose.onNodeWithText("First line Second line", substring = true).assertIsDisplayed()
        compose.onNodeWithContentDescription("View: List").performClick()
        compose.onNodeWithText("Cards").performClick()
        compose.onNodeWithText("garden · home +1", substring = true).assertIsDisplayed()
        assertEquals(emptyList(), calls)
    }

    @Test
    fun `at twice the text size a row keeps its date`() {
        view = LibraryViewChoice.LIST
        show(LibraryState.Loaded(listOf(note(1, "A title long enough to need more than one line of a phone"))), fontScale = 2f)
        compose.onNodeWithText("Just now", useUnmergedTree = true).assertIsDisplayed()
    }

    @Test
    fun `a card opens its note, and the menu refreshes, opens settings, locks and signs out`() {
        show(LibraryState.Loaded(listOf(note(1), locked)))
        compose.onNodeWithText("Note 1").performClick()
        for (item in listOf(LibraryCopy.REFRESH, SettingsCopy.TITLE, LibraryCopy.LOCK_NOW, SignInCopy.SIGN_OUT)) {
            compose.onNodeWithContentDescription(LibraryCopy.MENU).performClick()
            compose.onNodeWithText(item).performClick()
            compose.onAllNodesWithText(item).assertCountEquals(0)
        }
        assertEquals(listOf("open ${noteId(1)}", "load", "settings", "lock", "sign out"), calls)
    }

    @Test
    fun `the list is where it was when the note closes`() {
        val notes = (1..30).map(::note)
        show(LibraryState.Loaded(notes))
        compose.onNode(hasScrollToIndexAction()).performScrollToIndex(20)
        compose.onNodeWithText("Note 20").assertIsDisplayed()
        state = LibraryState.Loaded(notes, open = notes[19])
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Body 20").fetchSemanticsNodes().isNotEmpty() }
        compose.onAllNodesWithContentDescription(LibraryCopy.MENU).assertCountEquals(0)
        state = LibraryState.Loaded(notes)
        compose.onNodeWithText("Note 20").assertIsDisplayed()
    }

    @Test
    fun `at twice the text size a card keeps its tags and date`() {
        val tagged = note(1).copy(tags = listOf("a long tag name here", "another long one").map { LibraryTag(it, it) })
        show(LibraryState.Loaded(listOf(tagged)), fontScale = 2f)
        compose.onNodeWithText("Just now", substring = true, useUnmergedTree = true).assertIsDisplayed()
        compose.onNodeWithText("a long tag name here", substring = true, useUnmergedTree = true).assertIsDisplayed()
    }

    @Test
    fun `the reading text size changes the open note and not the library`() {
        val notes = listOf(note(1))
        var scale by mutableStateOf(1f)
        state = LibraryState.Loaded(notes)
        compose.setContent {
            CompositionLocalProvider(LocalReadingScale provides scale) {
                YidhanTheme(false) { LibraryScreen(state, now, {}, {}, {}, {}, {}) }
            }
        }
        fun heights(vararg texts: String) = listOf(1f, 1.15f).map {
            scale = it
            compose.waitForIdle()
            texts.map { text -> compose.onNodeWithText(text, useUnmergedTree = true).getUnclippedBoundsInRoot().height.value }
        }
        val (card, cardLarge) = heights("Note 1", "Body 1")
        assertEquals(card, cardLarge)
        state = LibraryState.Loaded(notes, open = notes[0])
        compose.waitUntil(5_000) { compose.onAllNodesWithText("Body 1").fetchSemanticsNodes().isNotEmpty() }
        val (page, pageLarge) = heights("Note 1", "Body 1")
        for ((before, after) in page zip pageLarge) assertEquals(1.15f, after / before, 0.05f)
    }

    @Test
    @Config(sdk = [35])
    fun `every library sample draws in light and dark`() = compose.drawSamples(librarySamples, "library-gallery")
}
