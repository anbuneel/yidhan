package com.yidhan.app.library

import android.os.Bundle
import android.os.Parcel
import androidx.activity.ComponentActivity
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.assert
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertHasClickAction
import androidx.compose.ui.test.assertHasNoClickAction
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsFocused
import androidx.compose.ui.test.assertTextEquals
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollToIndexAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasStateDescription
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
import androidx.compose.ui.test.performScrollToNode
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.height
import androidx.test.platform.app.InstrumentationRegistry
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
import com.yidhan.core.search.SearchCopy
import com.yidhan.core.search.SearchMatch
import com.yidhan.core.search.SearchOutcome
import com.yidhan.core.search.SearchState
import com.yidhan.core.session.SignInCopy
import com.yidhan.core.settings.LibraryViewChoice
import com.yidhan.core.settings.SettingsCopy
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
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

    /** What the library would answer: every note whose title has the query, best match last to first. */
    private var search by mutableStateOf(SearchState())

    private fun answer(query: String) {
        if (query == search.query) return
        calls += "query $query"
        val notes = (state as LibraryState.Loaded).notes.filter { query in it.opened?.text?.title.orEmpty() }.reversed()
        val matches = notes.associate { it.id to SearchMatch(setOf(query), it.opened!!.text.title, "Before $query after") }
        search = if (query.isEmpty()) SearchState() else SearchState(query, SearchOutcome.Ranked(notes, matches))
    }

    private val field get() = compose.onNode(hasSetTextAction())
    private fun back() {
        compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }
        compose.waitForIdle()
    }

    private var view by mutableStateOf(LibraryViewChoice.CARDS)

    private fun show(first: LibraryState, fontScale: Float = 1f) {
        state = first
        compose.setContent {
            CompositionLocalProvider(LocalDensity provides Density(LocalDensity.current.density, fontScale)) {
                YidhanTheme(false) {
                    LibraryScreen(
                        state, now, onOpen = { calls += "open $it" }, onClose = { calls += "close" },
                        onLoad = { calls += "load" }, onLock = { calls += "lock" }, onSignOut = { calls += "sign out" },
                        search, ::answer, onSettings = { calls += "settings" }, view = view, onView = { view = it },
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
        val top = compose.onNodeWithContentDescription("This week, 30 notes").getUnclippedBoundsInRoot().top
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
        assertEquals(top, compose.onNodeWithContentDescription("This week, 30 notes").getUnclippedBoundsInRoot().top, "a gap is left over the list")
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

    // Search, where it should not fire

    @Test
    fun `an empty library is not a search that found nothing`() {
        search = SearchState("Note", SearchOutcome.Ranked(emptyList(), emptyMap()))
        show(LibraryState.Loaded(emptyList()))
        compose.onNodeWithText(LibraryCopy.EMPTY_TITLE).assertIsDisplayed()
        compose.onAllNodesWithText(SearchCopy.NO_MATCHES).assertCountEquals(0)
        compose.onAllNodes(hasSetTextAction()).assertCountEquals(0)
        state = LibraryState.Loaded(listOf(note(1)))
        compose.onNodeWithText(SearchCopy.NO_MATCHES).assertIsDisplayed()
        compose.onAllNodesWithText(LibraryCopy.EMPTY_TITLE).assertCountEquals(0)
    }

    @Test
    fun `system back closes the open note first, then clears the search, then does nothing here`() {
        val notes = listOf(note(1), note(2))
        show(LibraryState.Loaded(notes))
        field.performTextInput("Note 1")
        compose.waitForIdle()
        calls.clear()
        state = LibraryState.Loaded(notes, open = notes[0])
        compose.waitForIdle()
        back()
        assertEquals(listOf("close"), calls)
        assertEquals("Note 1", search.query)
        state = LibraryState.Loaded(notes)
        compose.waitForIdle()
        field.assertTextEquals("Note 1")
        back()
        assertEquals(listOf("close", "query "), calls)
        back()
        assertEquals(listOf("close", "query "), calls)
    }

    @Test
    fun `what is typed is not in the state Android keeps for the activity`() {
        show(LibraryState.Loaded(listOf(note(1), note(2))))
        field.performTextInput("Note")
        compose.waitForIdle()
        val saved = Bundle()
        compose.runOnUiThread { InstrumentationRegistry.getInstrumentation().callActivityOnSaveInstanceState(compose.activity, saved) }
        val parcel = Parcel.obtain()
        saved.writeToParcel(parcel, 0)
        val bytes = parcel.marshall()
        parcel.recycle()
        assertTrue(bytes.isNotEmpty())
        for (text in listOf(Charsets.UTF_8, Charsets.UTF_16LE).map { String(bytes, it) + String(bytes.drop(1).toByteArray(), it) }) {
            assertFalse("Note" in text)
        }
    }

    // What it does

    @Test
    fun `results are in the search's order, marked, with no chapters, and open their note`() {
        show(LibraryState.Loaded(listOf(note(1), note(2), locked)))
        field.performTextInput("Note")
        compose.waitForIdle()
        compose.onAllNodesWithContentDescription("This week", substring = true).assertCountEquals(0)
        compose.onAllNodesWithText(LibraryCopy.LOCKED_TITLE).assertCountEquals(0)
        val first = compose.onNodeWithText("Note 2")
        assertTrue(first.getUnclippedBoundsInRoot().top < compose.onNodeWithText("Note 1").getUnclippedBoundsInRoot().top)
        val title = compose.onNodeWithText("Note 2", useUnmergedTree = true).fetchSemanticsNode().config[SemanticsProperties.Text].single()
        assertEquals(listOf(0 to 4), title.spanStyles.map { it.start to it.end })
        compose.onAllNodesWithText("Before Note after").assertCountEquals(2)
        first.performClick()
        assertEquals("open ${noteId(2)}", calls.last())
    }

    @Test
    fun `in the List view a result's title and line are marked, on one line, with no chapters`() {
        view = LibraryViewChoice.LIST
        show(LibraryState.Loaded(listOf(note(1), note(2), locked)))
        search = SearchState(
            "pots",
            SearchOutcome.Ranked(listOf(note(2)), mapOf(noteId(2) to SearchMatch(setOf("pots"), "Pots 2", "Winter\nMove the pots in"))),
        )
        compose.waitForIdle()
        compose.onAllNodesWithContentDescription("This week", substring = true).assertCountEquals(0)
        for (gone in listOf("Note 1", LibraryCopy.LOCKED_TITLE)) compose.onAllNodesWithText(gone).assertCountEquals(0)
        val line = compose.onNodeWithText("Move the pots in", substring = true, useUnmergedTree = true).fetchSemanticsNode().config[SemanticsProperties.Text].single()
        assertFalse('\n' in line.text)
        assertEquals(listOf("pots"), line.spanStyles.map { line.text.substring(it.start, it.end) })
        compose.onNodeWithText("Move the pots in", substring = true).performClick()
        assertEquals("open ${noteId(2)}", calls.last())
    }

    @Test
    fun `clearing a search brings the library back where it was, from the field or from no matches`() {
        show(LibraryState.Loaded((1..30).map(::note)))
        compose.onNode(hasScrollToIndexAction()).performScrollToIndex(20)
        field.performTextInput("Note")
        compose.waitForIdle()
        // The results start at their own top, and so do the next query's.
        compose.onNodeWithText("Note 30").assertIsDisplayed()
        compose.onNode(hasScrollToIndexAction()).performScrollToIndex(15)
        field.performTextReplacement("Note 1")
        compose.waitForIdle()
        compose.onNodeWithText("Note 19").assertIsDisplayed()
        compose.onNodeWithContentDescription(SearchCopy.CLEAR).performClick()
        compose.waitForIdle()
        compose.onNodeWithText("Note 20").assertIsDisplayed()

        field.performTextInput("nothing")
        compose.onNodeWithText(SearchCopy.NO_MATCHES).assertIsDisplayed()
        compose.onNodeWithText(SearchCopy.CLEAR).performClick()
        compose.waitForIdle()
        assertEquals("", field.assertIsFocused().fetchSemanticsNode().config[SemanticsProperties.EditableText].text)
        compose.onNodeWithText("Note 20").assertIsDisplayed()
    }

    @Test
    fun `the number of matches is said once typing stops`() {
        show(LibraryState.Loaded(listOf(note(1), note(2))))
        compose.mainClock.autoAdvance = false
        field.performTextInput("Note")
        compose.mainClock.advanceTimeBy(500)
        compose.onAllNodesWithContentDescription(SearchCopy.announcement(2)).assertCountEquals(0)
        compose.mainClock.advanceTimeBy(1_000)
        compose.onAllNodesWithContentDescription(SearchCopy.announcement(2)).assertCountEquals(1)
    }

    @Test
    fun `text typed before the index is ready waits, and the list does not show`() {
        search = SearchState("Note", SearchOutcome.Pending)
        show(LibraryState.Loaded(listOf(note(1))))
        compose.onNodeWithText(SearchCopy.SEARCHING).assertIsDisplayed()
        compose.onAllNodesWithText("Note 1").assertCountEquals(0)
    }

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

    @Test
    fun `a month folds to one line, opens in place, and is still open after a note`() {
        fun old(number: Int) = note(number, "Old $number").copy(editedAt = now.minusSeconds(40L * 86_400))
        val notes = (1..19).map { note(it) } + old(20)
        view = LibraryViewChoice.LIST
        show(LibraryState.Loaded(notes))
        val november = "November, 1 note"
        val list = compose.onNode(hasScrollToIndexAction())
        list.performScrollToNode(hasContentDescription(november))
        compose.onNodeWithContentDescription(november).assert(hasStateDescription(LibraryCopy.CHAPTER_FOLDED))
        compose.onAllNodesWithText("Body 20").assertCountEquals(0)

        compose.onNodeWithContentDescription(november).performClick()
        list.performScrollToNode(hasText("Body 20"))
        state = LibraryState.Loaded(notes, open = notes.last())
        compose.waitForIdle()
        state = LibraryState.Loaded(notes)
        compose.waitForIdle()
        list.performScrollToNode(hasText("Body 20"))
        compose.onNodeWithContentDescription(november).assert(hasStateDescription(LibraryCopy.CHAPTER_OPEN)).performClick()
        compose.onAllNodesWithText("Body 20").assertCountEquals(0)
    }

    @Test
    fun `in a small library every month starts open, and a search opens one that was folded`() {
        val old = note(1, "Old").copy(editedAt = now.minusSeconds(40L * 86_400))
        show(LibraryState.Loaded(listOf(note(2), old)))
        compose.onNodeWithText("Body 1").assertIsDisplayed()
        compose.onNodeWithContentDescription("November, 1 note").performClick()
        compose.onAllNodesWithText("Body 1").assertCountEquals(0)
        search = SearchState("before:2026-12-01", SearchOutcome.Filtered(listOf(old)))
        compose.waitForIdle()
        compose.onNodeWithText("Body 1").assertIsDisplayed()
        compose.onNodeWithContentDescription("November, 1 note").assertHasNoClickAction()
    }
}
