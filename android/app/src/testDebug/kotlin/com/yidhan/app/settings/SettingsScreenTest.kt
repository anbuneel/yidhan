package com.yidhan.app.settings

import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.UriHandler
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsNotEnabled
import androidx.compose.ui.test.assertIsSelected
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isSelected
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performScrollTo
import androidx.compose.ui.test.performTextReplacement
import com.yidhan.app.backup.BackupSummary
import com.yidhan.app.backup.RestoreControls
import com.yidhan.app.backup.RestoreState
import com.yidhan.app.drawSamples
import com.yidhan.app.gallery.settingsSamples
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.backup.BackupCopy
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
import com.yidhan.store.RestoreResult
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
    private var restore by mutableStateOf<RestoreControls?>(null)
    private var theme by mutableStateOf(ThemeChoice.LIGHT)
    private var hasBrowser = true
    private val browser = object : UriHandler {
        override fun openUri(uri: String) {
            require(hasBrowser)
            calls += uri
        }
    }

    private fun show() = compose.setContent {
        CompositionLocalProvider(LocalUriHandler provides browser) { YidhanTheme(false) {
            SettingsScreen(
                theme, { theme = it }, TextSizeChoice.DEFAULT, { calls += it.stored }, AutoLockChoice.ONE_HOUR, { calls += it.stored },
                biometrics, { calls += "fingerprint $it" },
                export, { calls += "export $it" }, { calls += it.name.substringAfter("0000-") }, { calls += "stop" },
                { calls += "back up ${it.concatToString()}" }, restore,
                { calls += "let go" }, { calls += "done" },
            )
        } }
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
        for (format in ExportFormat.PLAIN) compose.onNodeWithText(ExportCopy.action(format)).performScrollTo().performClick()
        export = ExportState.Failed(ExportFormat.FULL_BACKUP, isOffline = true)
        compose.onNodeWithText("The full backup needs a connection", substring = true).assertExists()
        for (format in ExportFormat.PLAIN) compose.onAllNodesWithText(ExportCopy.action(format)).assertCountEquals(0)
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

    private fun type(label: String, text: String) = compose.onNodeWithContentDescription(label).performTextReplacement(text)

    @Test
    fun `an account that may not restore has no row for it, and may make a backup`() {
        show()
        compose.onNodeWithText(ExportCopy.action(ExportFormat.ENCRYPTED_BACKUP)).performScrollTo().assertExists()
        compose.onNodeWithText(BackupCopy.HINT).assertExists()
        compose.onAllNodesWithText(BackupCopy.RESTORE).assertCountEquals(0)
    }

    @Test
    fun `a backup starts only with a strong passphrase typed twice, and trying again asks for it again`() {
        show()
        val row = ExportCopy.action(ExportFormat.ENCRYPTED_BACKUP)
        compose.onNodeWithText(row).performScrollTo().performClick()
        type(BackupCopy.PASSPHRASE, "short")
        type(BackupCopy.CONFIRM, "short")
        compose.onNodeWithText(BackupCopy.CREATE).assertIsNotEnabled()
        type(BackupCopy.PASSPHRASE, "fake Backup words 12")
        compose.onNodeWithText(BackupCopy.CREATE).assertIsNotEnabled()
        type(BackupCopy.CONFIRM, "fake Backup words 12")
        compose.onNodeWithText(BackupCopy.CREATE).performClick()
        compose.onAllNodesWithText(BackupCopy.CREATE).assertCountEquals(0)
        export = ExportState.Failed(ExportFormat.ENCRYPTED_BACKUP)
        // The plain exports stay on offer.
        compose.onNodeWithText(ExportCopy.action(json)).assertExists()
        compose.onNodeWithText(LibraryCopy.RETRY).performScrollTo().performClick()
        compose.onNodeWithText(BackupCopy.CREATE).assertIsNotEnabled()
        assertEquals(listOf("back up fake Backup words 12"), calls)
        export = ExportState.Ready(ExportFormat.ENCRYPTED_BACKUP, export(2))
        compose.onNodeWithText("Encrypted with your backup passphrase", substring = true).assertExists()
        compose.onAllNodesWithText(ExportCopy.NOT_ENCRYPTED).assertCountEquals(0)
    }

    @Test
    fun `each step of a restore offers only its own`() {
        fun at(state: RestoreState) = RestoreControls(state, { calls += "pick" }, { calls += "open ${it.concatToString()}" }, { calls += "confirm" }, { calls += "cancel" })
        restore = at(RestoreState.Idle)
        show()
        compose.onNodeWithText(BackupCopy.RESTORE).performScrollTo().performClick()
        restore = at(RestoreState.NeedsPassphrase("a.yidhan"))
        type(BackupCopy.PASSPHRASE, "one")
        compose.onNodeWithText(BackupCopy.OPEN).performClick()
        restore = at(RestoreState.Opening("a.yidhan"))
        compose.onNodeWithText(BackupCopy.OPENING).performClick()
        restore = at(RestoreState.NeedsPassphrase("a.yidhan", "Wrong"))
        compose.onNodeWithText("Wrong").assertExists()
        // The field was emptied by the first try.
        compose.onNodeWithText(BackupCopy.OPEN).performClick()
        val summary = BackupSummary("a.yidhan", notes = 2, tags = 1, newTags = 1, createdAt = null)
        restore = at(RestoreState.Review(summary))
        compose.onNodeWithText("2 notes and 1 tag.").assertExists()
        compose.onNodeWithText("1 tag is new to this account.").assertExists()
        compose.onNodeWithText(BackupCopy.CONFIRM_RESTORE).performClick()
        restore = at(RestoreState.Restoring(summary))
        compose.onNodeWithText(BackupCopy.RESTORING).performClick()
        compose.onAllNodesWithText(BackupCopy.CANCEL).assertCountEquals(0)
        restore = at(RestoreState.Done(RestoreResult(notes = 1, alreadyHere = 1, newTags = 0)))
        compose.onNodeWithText("1 note was already here.").assertExists()
        restore = at(RestoreState.Failed(BackupCopy.LOCKED))
        compose.onNodeWithText(BackupCopy.LOCKED).assertExists()
        compose.onNodeWithText(BackupCopy.DONE).performClick()
        assertEquals(listOf("pick", "open one", "open ", "confirm", "cancel"), calls)
    }

    @Test
    fun `the privacy policy opens in the browser, only on a tap, and a phone without one does nothing`() {
        show()
        val row = compose.onNodeWithText(SettingsCopy.PRIVACY_POLICY).performScrollTo()
        assertEquals(emptyList(), calls)
        row.performClick()
        assertEquals(listOf("https://yidhan.vercel.app/privacy"), calls)
        hasBrowser = false
        row.performClick()
        compose.onNodeWithText(SettingsCopy.PRIVACY_POLICY).assertExists()
        assertEquals(1, calls.size)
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
