package com.yidhan.app.editor

import android.content.Intent
import androidx.compose.foundation.layout.Column
import androidx.compose.ui.Modifier
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.assertIsOff
import androidx.compose.ui.test.assertIsOn
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performImeAction
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextReplacement
import androidx.test.core.app.ApplicationProvider
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.editor.EditorCommandCopy
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.LinkAddress
import com.yidhan.core.editor.NoteOpening
import com.yidhan.core.editor.openNote
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The toolbar's Link button and its dialog. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class LinkDialogTest {
    @get:Rule
    val compose = createComposeRule()
    private lateinit var editor: NoteEditText

    private fun show(html: String, from: Int, to: Int = from) {
        val note = (openNote(html) as NoteOpening.Editable).note
        compose.setContent {
            YidhanTheme(dark = false) {
                editor = rememberNoteEditor(note)
                Column {
                    NoteEditor(editor, Modifier.weight(1f))
                    EditorToolbar(editor)
                }
            }
        }
        compose.runOnIdle { editor.setSelection(from, to) }
    }

    private val button get() = compose.onNodeWithContentDescription(EditorCommandCopy.LINK).performScrollTo()
    private val field get() = compose.onNode(hasSetTextAction())
    private fun press(label: String) = compose.onNode(hasText(label) and hasClickAction()).performClick()
    private fun saved() = compose.runOnIdle { editor.saved() }

    /** The addresses handed to other apps. */
    private fun opened() = generateSequence { shadowOf(ApplicationProvider.getApplicationContext<android.app.Application>()).nextStartedActivity }
        .filter { it.action == Intent.ACTION_VIEW }.map { it.dataString }.toList()

    @Test
    fun `an address that may not be stored is refused in the web's words, and Cancel changes nothing`() {
        show("<p>one two</p>", 0, 3)
        button.assertIsOff().performClick()
        compose.onNodeWithText(EditorCommandCopy.ADD_LINK).assertIsDisplayed()
        compose.onNodeWithText(EditorCommandCopy.REMOVE_LINK).assertDoesNotExist()
        compose.onNodeWithText(EditorCommandCopy.OPEN_LINK).assertDoesNotExist()
        for (address in listOf("", "javascript:alert(1)", "a.example", "ftp://a.example")) {
            field.performTextReplacement(address)
            compose.onNodeWithText(LinkAddress.REFUSAL).assertDoesNotExist()
            press(EditorCommandCopy.SAVE_LINK)
            compose.onNodeWithText(LinkAddress.REFUSAL).assertIsDisplayed()
        }
        press(EditorCommandCopy.CANCEL)
        compose.onNodeWithText(EditorCommandCopy.ADD_LINK).assertDoesNotExist()
        assertEquals(EditorSave.Unchanged.toString(), saved())
    }

    @Test
    fun `a stored link that is not openable has no Open button`() {
        show("<p>" + listOf("ftp://a.example", "/notes", "sms:1", "https:\\\\a.example").joinToString(" ") { a("x", it) } + "</p>", 0)
        for (at in 0..3) {
            compose.runOnIdle { editor.setSelection(at * 2 + 1) }
            button.assertIsOn().performClick()
            compose.onNodeWithText(EditorCommandCopy.EDIT_LINK).assertIsDisplayed()
            compose.onNodeWithText(EditorCommandCopy.OPEN_LINK).assertDoesNotExist()
            press(EditorCommandCopy.CANCEL)
        }
        assertEquals(emptyList(), opened())
        assertEquals(EditorSave.Unchanged.toString(), saved())
    }

    @Test
    fun `save, change, open and remove`() {
        show("<p>one two</p>", 0, 3)
        button.performClick()
        field.performTextReplacement(" HTTPS://A.example/x y ")
        field.performImeAction()
        assertEquals("<p>${a("one", "https://a.example/x%20y")} two</p>", saved())
        button.assertIsOn()

        compose.runOnIdle { editor.setSelection(1) }
        button.performClick()
        press(EditorCommandCopy.OPEN_LINK)
        assertEquals(listOf<String?>("https://a.example/x%20y"), opened())
        field.performTextReplacement("tel:+15551234")
        press(EditorCommandCopy.SAVE_LINK)
        assertEquals("<p>${a("one", "tel:+15551234")} two</p>", saved())
        button.performClick()
        press(EditorCommandCopy.REMOVE_LINK)
        assertEquals("<p>one two</p>", saved())
        compose.onNodeWithText(EditorCommandCopy.EDIT_LINK).assertDoesNotExist()
        assertNull(compose.runOnIdle { editor.typingState.link })
    }

    @Test
    fun `with nothing selected the address goes in as text, and the dialog opens from the keyboard`() {
        show("<p>see&nbsp;</p>", 4)
        compose.runOnIdle { Keyboard(editor).ctrl(android.view.KeyEvent.KEYCODE_K) }
        field.performTextReplacement("mailto:a@b.example")
        press(EditorCommandCopy.SAVE_LINK)
        assertEquals("<p>see&nbsp;${a("mailto:a@b.example", "mailto:a@b.example")}</p>", saved())
    }
}
