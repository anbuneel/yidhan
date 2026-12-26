package com.yidhan.app.conflict

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsEnabled
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.activity.ComponentActivity
import com.yidhan.app.drawSamples
import com.yidhan.app.gallery.conflictSamples
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.conflict.ConflictChoice
import com.yidhan.core.conflict.ConflictCopy
import com.yidhan.core.conflict.ConflictPreview
import com.yidhan.core.conflict.ConflictVersion
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.library.noteId
import com.yidhan.store.sync.ConflictResult
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlinx.coroutines.CompletableDeferred
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class ConflictScreenTest {
    @get:Rule
    val compose = createAndroidComposeRule<ComponentActivity>()

    private val mine = ConflictVersion.Opened(NoteText("Mine", "<p>same</p><p>here</p>"))
    private val theirs = ConflictVersion.Opened(NoteText("", "<p>same</p><p>there</p>"))
    private val calls = mutableListOf<String>()
    private var answer = CompletableDeferred<Unit>()
    private var preview by mutableStateOf(preview(mine, theirs))

    private fun preview(local: ConflictVersion, server: ConflictVersion, isFaded: Boolean = false) =
        ConflictPreview(noteId(1), local, server, 0, 0, ConflictPreview.Shown("a", "b", isServerFaded = isFaded))

    private fun show() = compose.setContent {
        YidhanTheme(false) {
            ConflictScreen(preview, onChoose = { calls += "$it"; answer.await() }, onNotNow = { calls += "not now" })
        }
    }

    private fun button(choice: ConflictChoice) =
        compose.onNodeWithContentDescription(ConflictCopy.button(choice, preview.isDeletedElsewhere).spoken).performScrollTo()

    private fun back() = compose.runOnUiThread { compose.activity.onBackPressedDispatcher.onBackPressed() }

    @Test
    fun `nothing can be chosen while a version does not open, and Not now still works`() {
        show()
        for (locked in listOf(preview(mine, ConflictVersion.Locked), preview(ConflictVersion.Locked, theirs), preview(ConflictVersion.Locked, ConflictVersion.Deleted))) {
            preview = locked
            compose.onNodeWithText(ConflictCopy.LOCKED_TITLE).performScrollTo()
            for (choice in ConflictChoice.entries) button(choice).assertIsNotEnabled().performClick()
            compose.onAllNodesWithText(ConflictCopy.CHANGES).assertCountEquals(0)
        }
        assertEquals(emptyList(), calls)
        compose.onNodeWithText(ConflictCopy.NOT_NOW).performScrollTo().performClick()
        assertEquals(listOf("not now"), calls)
    }

    @Test
    fun `one choice at a time, and it cannot be left while it works`() {
        show()
        button(ConflictChoice.SERVER).performClick()
        compose.waitForIdle()
        for (choice in ConflictChoice.entries) button(choice).assertIsNotEnabled().performClick()
        compose.onNodeWithText(ConflictCopy.NOT_NOW).performScrollTo().assertIsNotEnabled().performClick()
        back()
        assertEquals(listOf("SERVER"), calls)
    }

    @Test
    fun `stays open when a choice fails, and the same choice works the second time`() {
        show()
        button(ConflictChoice.LOCAL).performClick()
        answer.completeExceptionally(IllegalStateException("fake full disk"))
        compose.waitForIdle()
        compose.onNodeWithText(ConflictCopy.FAILED).performScrollTo()
        answer = CompletableDeferred()
        button(ConflictChoice.LOCAL).assertIsEnabled().performClick()
        compose.waitForIdle()
        compose.onAllNodesWithText(ConflictCopy.FAILED).assertCountEquals(0)
        assertEquals(listOf("LOCAL", "LOCAL"), calls)
    }

    @Test
    fun `shows the newest version, and asks again, when that changed before the choice`() {
        show()
        button(ConflictChoice.LOCAL).performClick()
        compose.waitForIdle()
        preview = preview(mine, ConflictVersion.Opened(NoteText("Newest", "<p>third</p>")))
        compose.onNodeWithText("Newest").performScrollTo()
        button(ConflictChoice.BOTH).assertIsEnabled().performClick()
        compose.waitForIdle()
        assertEquals(listOf("LOCAL", "BOTH"), calls)
    }

    @Test
    fun `back is Not now`() {
        show()
        compose.waitForIdle()
        back()
        assertEquals(listOf("not now"), calls)
    }

    @Test
    fun `says what happened, and which paragraphs differ`() {
        show()
        compose.onNodeWithText(ConflictCopy.BODY).assertExists()
        // An untitled note shows its first line, as in the library.
        compose.onNodeWithText("same").assertExists()
        compose.onAllNodesWithText("2 words").assertCountEquals(2)
        compose.onNodeWithText("Other device: there").assertExists()
        compose.onNodeWithText("This device: here").assertExists()
        compose.onAllNodesWithText(ConflictCopy.WORDS_MATCH).assertCountEquals(0)
        preview = preview(mine, mine)
        compose.onNodeWithText(ConflictCopy.WORDS_MATCH).assertExists()
        preview = preview(mine, theirs, isFaded = true)
        compose.onNodeWithText(ConflictCopy.BODY_FADED).assertExists()
        preview = preview(mine, ConflictVersion.Deleted)
        compose.onNodeWithText(ConflictCopy.BODY_DELETED).assertExists()
        compose.onNodeWithText("Accept deletion").assertExists()
        compose.onAllNodesWithText(ConflictCopy.CHANGES).assertCountEquals(0)
    }

    // Opened with a note's id

    private inner class Stored(var result: ConflictResult = ConflictResult.RESOLVED) : NoteConflicts {
        var stored: () -> ConflictPreview? = { preview }

        override suspend fun preview(noteId: LowercaseUuid) = stored().also { calls += "read" }

        override suspend fun resolve(shown: ConflictPreview, choice: ConflictChoice) = result.also { calls += "$choice of ${shown.shown.serverHash}" }

        override suspend fun dismiss(noteId: LowercaseUuid) {
            calls += "dismiss"
        }
    }

    private fun open(conflicts: NoteConflicts) {
        compose.setContent { YidhanTheme(false) { ConflictForNote(noteId(1), conflicts, { calls += "settled" }, { calls += "not now" }) } }
        compose.waitForIdle()
    }

    @Test
    fun `opened for a note in no conflict, it closes and writes nothing`() {
        open(Stored().apply { stored = { null } })
        assertEquals(listOf("read", "settled"), calls)
    }

    @Test
    fun `a version that changed before the choice is shown, and nothing is settled`() {
        val conflicts = Stored(ConflictResult.CHANGED)
        open(conflicts)
        preview = ConflictPreview(noteId(1), mine, ConflictVersion.Opened(NoteText("Newest", "<p>third</p>")), 0, 0, ConflictPreview.Shown("a", "c"))
        button(ConflictChoice.LOCAL).performClick()
        compose.onNodeWithText("Newest").performScrollTo()
        conflicts.result = ConflictResult.RESOLVED
        button(ConflictChoice.LOCAL).assertIsEnabled().performClick()
        compose.waitForIdle()
        assertEquals(listOf("read", "LOCAL of b", "read", "LOCAL of c", "settled"), calls)
    }

    @Test
    fun `Not now is stored before it closes`() {
        open(Stored())
        compose.onNodeWithText(ConflictCopy.NOT_NOW).performScrollTo().performClick()
        compose.waitForIdle()
        assertEquals(listOf("read", "dismiss", "not now"), calls)
    }

    @Test
    fun `versions that cannot be read say so`() {
        open(Stored().apply { stored = { error("fake lock") } })
        compose.onNodeWithText(ConflictCopy.NOT_OPENED).assertExists()
        back()
        compose.waitForIdle()
        assertEquals(listOf("dismiss", "not now"), calls)
    }

    @Test
    fun `every sample draws`() = compose.drawSamples(conflictSamples, "conflict-gallery")
}
