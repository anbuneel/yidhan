package com.yidhan.app.settings

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import com.yidhan.app.drawSamples
import com.yidhan.app.gallery.settingsSamples
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.biometric.BiometricCopy
import com.yidhan.core.biometric.BiometricKind
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.export.ExportCopy
import com.yidhan.core.export.ExportFormat
import com.yidhan.core.export.ExportState
import com.yidhan.core.export.LibraryExporter
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.noteId
import com.yidhan.core.session.BiometricSetting
import com.yidhan.core.session.DeletionCopy
import com.yidhan.core.settings.AutoLockChoice
import com.yidhan.core.settings.SettingsCopy
import com.yidhan.core.settings.TextSizeChoice
import com.yidhan.core.settings.ThemeChoice
import java.time.Instant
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
class SettingsScreenTest {
    @get:Rule
    val compose = createComposeRule()

    private val json = ExportFormat.JSON
    private val finger = BiometricKind.FINGERPRINT
    private val calls = mutableListOf<String>()
    private var export by mutableStateOf<ExportState>(ExportState.Idle)
    private var biometrics by mutableStateOf<BiometricSetting?>(null)
    private var theme by mutableStateOf(ThemeChoice.LIGHT)

    private fun show() = compose.setContent {
        YidhanTheme(false) {
            SettingsScreen(
                theme, { theme = it }, TextSizeChoice.DEFAULT, { calls += it.stored }, AutoLockChoice.ONE_HOUR, { calls += it.stored },
                biometrics, { calls += "fingerprint $it" },
                export, { calls += "export $it" }, { calls += it.name.substringAfter("0000-") }, { calls += "stop" },
                { calls += "let go" }, { calls += "done" },
            )
        }
    }

    private fun export(notes: Int, perFile: Int = 1_000) = LibraryExporter.export(
        List(notes) { LibraryNote(noteId(it), LibraryNote.Opened(NoteText("Note $it", ""))) },
        Instant.parse("2026-12-26T09:00:00Z"), java.time.ZoneOffset.UTC, LibraryExporter.Limits(perFile, 100_000),
    )

    @Test
    fun `nothing offers a file before there is one, or when there is nothing to export`() {
        show()
        for (state in listOf(ExportState.Idle, ExportState.Preparing(json), ExportState.Failed(json), ExportState.Ready(json, export(0)))) {
            export = state
            compose.waitForIdle()
            compose.onAllNodesWithText(ExportCopy.SAVE).assertCountEquals(0)
        }
        compose.onNodeWithText(ExportCopy.NOTHING_TO_EXPORT).assertExists()
        assertEquals(emptyList(), calls)
    }

    @Test
    fun `the fingerprint row shows only when the phone has one, and does nothing while it works`() {
        show()
        for (label in listOf(BiometricCopy.turnOn(finger), BiometricCopy.turnOff(finger))) compose.onAllNodesWithText(label).assertCountEquals(0)
        biometrics = BiometricSetting(finger, isOn = false, isWorking = true)
        compose.onNodeWithText(BiometricCopy.turnOn(finger)).performScrollTo().assertIsNotEnabled().performClick()
        assertEquals(emptyList(), calls)
        biometrics = BiometricSetting(finger, isOn = false)
        compose.onNodeWithText(BiometricCopy.turnOn(finger)).performClick()
        compose.onNodeWithText(SettingsCopy.autoLockHint(null)).assertExists()
        biometrics = BiometricSetting(finger, isOn = true)
        // The passphrase is not the only way any more, and the hint says so.
        compose.onNodeWithText("You’ll need your fingerprint, or your passphrase, to open them again.", substring = true).assertExists()
        compose.onNodeWithText(BiometricCopy.turnOff(finger)).performClick()
        compose.onNodeWithText(DeletionCopy.LET_GO_LINK).performScrollTo().performClick()
        assertEquals(listOf("fingerprint true", "fingerprint false", "let go"), calls)
    }

    @Test
    fun `the row says the file is not encrypted before the export and after it`() {
        show()
        compose.onNodeWithText(ExportCopy.NOT_ENCRYPTED, substring = true).assertExists()
        export = ExportState.Ready(json, export(2))
        compose.onNodeWithText(ExportCopy.NOT_ENCRYPTED).assertExists()
        compose.onNodeWithText("2 notes, in 1 file.").assertExists()
    }

    @Test
    fun `each row starts its own export, and Try again starts the one that failed`() {
        show()
        for (format in ExportFormat.entries) compose.onNodeWithText(ExportCopy.action(format)).performScrollTo().performClick()
        export = ExportState.Failed(ExportFormat.FULL_BACKUP, isOffline = true)
        compose.onNodeWithText("The full backup needs a connection", substring = true).assertExists()
        for (format in ExportFormat.entries) compose.onAllNodesWithText(ExportCopy.action(format)).assertCountEquals(0)
        compose.onNodeWithText(LibraryCopy.RETRY).performScrollTo().performClick()
        assertEquals(listOf("export JSON", "export MARKDOWN", "export FULL_BACKUP", "export FULL_BACKUP"), calls)
    }

    @Test
    fun `each part is saved on its own, and a saved one is not offered again`() {
        val parts = export(3, perFile = 1)
        export = ExportState.Ready(json, parts, saved = setOf(parts.files[1]))
        show()
        compose.onAllNodesWithText(ExportCopy.savePart(2, 3)).assertCountEquals(0)
        compose.onNodeWithText(ExportCopy.savedPart(2, 3)).assertExists()
        compose.onNodeWithText(ExportCopy.savePart(3, 3)).performScrollTo().performClick()
        compose.onNodeWithText(ExportCopy.CANCEL).performScrollTo().performClick()
        export = ExportState.Ready(json, parts, saved = parts.files.toSet())
        compose.onNodeWithText(ExportCopy.DONE).assertExists()
        assertEquals(listOf("part-3-of-3.json", "stop"), calls)
    }

    @Test
    fun `a choice shows the chosen word, and a tap on another chooses it`() {
        show()
        compose.onNodeWithText("Light").assertIsSelected()
        compose.onNodeWithText("Dark").performClick()
        compose.onNodeWithText("Dark").assertIsSelected()
        compose.onNodeWithText("Large").performClick()
        compose.onNodeWithText("Off").performScrollTo().performClick()
        assertEquals(listOf("large", "0"), calls)
        compose.onNode(hasText("1 hour") and isSelected()).assertExists()
    }

    @Test
    @Config(sdk = [35])
    fun `every settings sample draws in light and dark`() = compose.drawSamples(settingsSamples, "settings-gallery")
}
