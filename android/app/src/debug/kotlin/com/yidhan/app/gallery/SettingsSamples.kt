package com.yidhan.app.gallery

import androidx.compose.runtime.Composable
import com.yidhan.app.backup.BackupPassphraseCard
import com.yidhan.app.backup.BackupSummary
import com.yidhan.app.backup.RestoreCard
import com.yidhan.app.backup.RestoreControls
import com.yidhan.app.backup.RestoreState
import com.yidhan.app.session.RecoveryControls
import com.yidhan.app.settings.SettingsScreen
import com.yidhan.core.backup.BackupCopy
import com.yidhan.core.biometric.BiometricKind
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.export.AccountExportDetails
import com.yidhan.core.export.AccountExporter
import com.yidhan.core.export.AccountLetter
import com.yidhan.core.export.ExportFormat
import com.yidhan.core.export.ExportState
import com.yidhan.core.export.LibraryExporter
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.session.BiometricSetting
import com.yidhan.core.session.RecoveryKeyState
import com.yidhan.core.settings.AutoLockChoice
import com.yidhan.core.settings.TextSizeChoice
import com.yidhan.core.settings.ThemeChoice
import com.yidhan.store.RestoreResult
import java.time.Instant
import java.util.UUID

// Settings with the export in each state. Every note is made up.

private fun note(number: Long, isLocked: Boolean = false) =
    LibraryNote(LowercaseUuid(UUID(0, number)), if (isLocked) null else LibraryNote.Opened(NoteText("Note $number", "<p>Made up</p>")))

private val exportedAt = Instant.parse("2026-12-26T09:30:00Z")
private val oneFile = LibraryExporter.export(listOf(note(1), note(2), note(3, isLocked = true)), exportedAt)
private val threeFiles = LibraryExporter.export(List(3) { note(it + 1L) }, exportedAt, limits = LibraryExporter.Limits(1, 10_000))
private val fullBackup = AccountExporter.export(
    listOf(note(1), note(2)),
    AccountExportDetails(null, "a@example.test", emptyList(), listOf(AccountLetter("made up", "made up", null, "2026-12-01T00:00:00+00:00"))),
    exportedAt,
)

private val exportSamples: List<Pair<String, @Composable () -> Unit>> = listOf(
    "settings" to ExportState.Idle,
    "exporting" to ExportState.Preparing(ExportFormat.JSON),
    "export ready" to ExportState.Ready(ExportFormat.JSON, oneFile),
    "export saved" to ExportState.Ready(ExportFormat.JSON, oneFile, saved = oneFile.files.toSet()),
    "export in parts" to ExportState.Ready(ExportFormat.JSON, threeFiles, saved = setOf(threeFiles.files[0]), saveFailed = true),
    "export failed" to ExportState.Failed(ExportFormat.MARKDOWN),
    "full backup" to ExportState.Ready(ExportFormat.FULL_BACKUP, fullBackup),
    "full backup offline" to ExportState.Failed(ExportFormat.FULL_BACKUP, isOffline = true),
    "encrypted backup" to ExportState.Ready(ExportFormat.ENCRYPTED_BACKUP, oneFile),
).map { (name, export) ->
    name to {
        SettingsScreen(
            ThemeChoice.LIGHT, {}, TextSizeChoice.DEFAULT, {}, AutoLockChoice.ONE_HOUR, {}, BiometricSetting(BiometricKind.FINGERPRINT, isOn = false), {},
            export, {}, {}, {}, onBackUp = {}, restore = at(RestoreState.Idle), onLetGo = {}, onDone = {},
        )
    }
}

private val recoverySamples = listOf(
    "recovery key, none" to RecoveryControls(RecoveryKeyState.ABSENT, isOutdated = false, wasSaved = false, {}, {}, {}),
    "recovery key, present" to RecoveryControls(RecoveryKeyState.PRESENT, isOutdated = false, wasSaved = false, {}, {}, {}),
    "recovery key, unreadable" to RecoveryControls(RecoveryKeyState.UNREADABLE, isOutdated = false, wasSaved = false, {}, {}, {}),
).map { (name, recovery) ->
    "settings, $name" to @Composable {
        SettingsScreen(
            ThemeChoice.LIGHT, {}, TextSizeChoice.DEFAULT, {}, AutoLockChoice.ONE_HOUR, {}, BiometricSetting(BiometricKind.FINGERPRINT, isOn = false), {},
            ExportState.Idle, {}, {}, {}, onBackUp = {}, restore = at(RestoreState.Idle), onLetGo = {}, onDone = {}, recovery,
        )
    }
}

private val restoreSamples: List<Pair<String, @Composable () -> Unit>> = listOf(
    "restore passphrase" to RestoreState.NeedsPassphrase("yidhan-backup-2026-12-26-093000.yidhan", "That passphrase did not open this backup."),
    "restore review" to RestoreState.Review(BackupSummary("yidhan-backup-2026-12-26-093000.yidhan", notes = 12, tags = 3, newTags = 1, exportedAt)),
    "restore done" to RestoreState.Done(RestoreResult(notes = 8, alreadyHere = 4, newTags = 1)),
    "restore failed" to RestoreState.Failed(BackupCopy.LOCKED),
).map { (name, state) -> name to { RestoreCard(at(state)) } }

private val passphraseSample: Pair<String, @Composable () -> Unit> = "backup passphrase" to { BackupPassphraseCard({}, {}) }

val settingsSamples = exportSamples + recoverySamples + passphraseSample + restoreSamples

private fun at(state: RestoreState) = RestoreControls(state, {}, {}, {}, {})
