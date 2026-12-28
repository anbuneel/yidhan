package com.yidhan.app.editor

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.assertHeightIsAtLeast
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.unit.dp
import com.yidhan.app.drawSamples
import com.yidhan.app.gallery.EditorScreen
import com.yidhan.app.theme.Theme
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.editor.EditorLinkTarget
import com.yidhan.core.editor.NoteSaveCopy
import com.yidhan.core.editor.TextSelection
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.RecordingNoteStore
import com.yidhan.core.store.SaveFailure
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.opened
import com.yidhan.core.store.openedNote
import com.yidhan.core.store.ownUser
import kotlin.test.Test
import kotlin.test.assertEquals
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class EditorScreensTest {
    @get:Rule
    val compose = createComposeRule()

    @Composable
    private fun Page(open: OpenNote) = Column(Modifier.fillMaxSize().background(Theme.colors.cardBg)) {
        FailedSaveBanner(open)
        NoteEditor(open.editor, Modifier.weight(1f), open.title)
    }

    @Test
    fun `the banner shows only while a save has failed, and its buttons work`() {
        val store = RecordingNoteStore()
        var keys: HeldKeys? = null
        lateinit var open: OpenNote
        val note = openedNote("<p>body</p>", "Title")
        compose.setContent {
            YidhanTheme(dark = false) {
                open = rememberOpenNote(note, store) { keys }
                Page(open)
            }
        }
        compose.onNodeWithText(NoteSaveCopy.NOT_SAVED).assertDoesNotExist()
        compose.runOnIdle { open.title.setSelection(5); Keyboard(open.title).run { compose("s"); finish() } }
        compose.runOnIdle { open.saver.flush() }
        compose.onNodeWithText(NoteSaveCopy.NOT_SAVED).assertIsDisplayed()
        compose.onNodeWithText(NoteSaveCopy.detail(SaveFailure.LOCKED)!!).assertIsDisplayed()
        for (button in listOf(NoteSaveCopy.RETRY, NoteSaveCopy.COPY)) compose.onNode(hasText(button) and hasClickAction()).assertHeightIsAtLeast(48.dp)

        compose.onNodeWithText(NoteSaveCopy.COPY).performClick()
        compose.onNodeWithText(NoteSaveCopy.NOT_SAVED).assertDoesNotExist()
        compose.runOnIdle { assertEquals("Titles", open.title.title) }
        compose.runOnIdle { Keyboard(open.title).run { compose("x"); finish() } }
        compose.onNodeWithText(NoteSaveCopy.NOT_SAVED).assertIsDisplayed()
        keys = HeldKeys(fakeKey(), ownUser)
        compose.onNodeWithText(NoteSaveCopy.RETRY).performClick()
        compose.onNodeWithText(NoteSaveCopy.NOT_SAVED).assertDoesNotExist()
        compose.runOnIdle { assertEquals("Titlesx", store.writes.single().opened().title) }
    }

    /** One PNG per screen and theme, in `app/build/outputs/editor-gallery/`. */
    @Test
    fun `every editor screen draws`() = compose.drawSamples(
        listOf<Pair<String, @Composable () -> Unit>>(
            "lists" to { Box(Modifier.background(Theme.colors.cardBg)) { EditorScreen() } },
            "checklist" to {
                val nested = tl(done("Tent", tl(task("Poles"), done("Pegs, with enough words after them to run on to a second line"))), task("Stove"))
                val html = "<p>Pack</p>$nested<ul><li><p>Food</p>${tl(task("Rice"), done("Tea"))}</li><li><p>Water</p></li></ul>${tl(done("Map", "<ol><li><p>North</p></li><li><p>South</p></li></ol>"), task(""))}<p>Then leave.</p>"
                Page(rememberOpenNote(remember { openedNote(html, "Checklist") }, RecordingNoteStore()) { null })
            },
            "marks and links" to {
                val html = "<h2>A <code>heading</code> with ${a("a link")}</h2><p><u>Underlined</u>, <s>struck</s>, <mark>highlighted, with enough words after it to run on to a second line</mark> and <code>inline code</code>.</p>" +
                    "<p>${a("A link, <strong>bold <em>and italic</em></strong>")} and <strong><em><s><u><mark>all of them</mark></u></s></em></strong></p>" +
                    tl(done("Read ${a("the page")}, <u>all</u> of <code>it</code> <mark>today</mark>"), task("Then ${a("write")}")) + "<p>\u05E9\u05DC\u05D5\u05DD <mark>\u05E2\u05D5\u05DC\u05DD abc</mark> \u05D8\u05D5\u05D1</p><p>one <mark>two \u05E9\u05DC\u05D5\u05DD</mark></p>"
                Page(rememberOpenNote(remember { openedNote(html, "Marks") }, RecordingNoteStore()) { null })
            },
            "quotes, code and rules" to {
                val html = "<p>Before the quote.</p><blockquote><p>A quoted paragraph that runs long enough to wrap on to a second line, with <strong>bold</strong> and <code>code</code>.</p>" +
                    "<p>Another.</p><ul><li><p>A bullet in it</p></li></ul><blockquote><h3>A quote in it</h3><p>Deeper</p></blockquote></blockquote>" +
                    "<p>Between.</p><pre><code>if (a) {\n\tb()\n}\nfunction withANameLongEnough(toWrap, onToASecondLine) {}</code></pre><p>Above the rule.</p><hr><p>Below it.</p>" +
                    "<h2>A heading</h2><blockquote><pre><code>code in a quote</code></pre></blockquote><blockquote><p>\u05E9\u05DC\u05D5\u05DD \u05E2\u05D5\u05DC\u05DD</p></blockquote><p></p>"
                Page(rememberOpenNote(remember { openedNote(html, "Blocks") }, RecordingNoteStore()) { null })
            },
            "link dialog" to { LinkDialog(EditorLinkTarget(TextSelection(0, 3), "https://a.example/page"), onSave = {}, onClose = {}) },
            "failed save" to {
                val open = rememberOpenNote(remember { openedNote("<p>Words that are only here.</p><ul><li><p>milk</p></li><li><p>bread</p></li></ul><p></p>", "A title long enough to run on to a second line") }, RecordingNoteStore()) { null }
                // Once, and not each time it is drawn.
                remember(open) {
                    open.title.append("!")
                    open.saver.flush()
                }
                Page(open)
            },
            "untitled" to { Page(rememberOpenNote(remember { openedNote("<p></p>", "") }, RecordingNoteStore()) { null }) },
            "copy failed" to {
                Box(Modifier.background(Theme.colors.cardBg)) { FailedSaveBanner(SaveFailure.TITLE_TOO_LONG, copyFailed = true, onRetry = {}, onCopy = {}) }
            },
        ),
        "editor-gallery",
    )
}
