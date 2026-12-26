package com.yidhan.app.gallery

import androidx.compose.runtime.Composable
import com.yidhan.app.settings.SettingsScreen
import com.yidhan.core.biometric.BiometricKind
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.export.ExportState
import com.yidhan.core.export.LibraryExporter
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.session.BiometricSetting
import com.yidhan.core.settings.AutoLockChoice
import com.yidhan.core.settings.TextSizeChoice
import com.yidhan.core.settings.ThemeChoice
import java.time.Instant
import java.util.UUID

// Settings with the export in each state. Every note is made up.

private fun note(number: Long, isLocked: Boolean = false) =
    LibraryNote(LowercaseUuid(UUID(0, number)), if (isLocked) null else LibraryNote.Opened(NoteText("Note $number", "<p>Made up</p>")))

private val exportedAt = Instant.parse("2026-12-26T09:30:00Z")
private val oneFile = LibraryExporter.export(listOf(note(1), note(2), note(3, isLocked = true)), exportedAt)
private val threeFiles = LibraryExporter.export(List(3) { note(it + 1L) }, exportedAt, limits = LibraryExporter.Limits(1, 10_000))

val settingsSamples: List<Pair<String, @Composable () -> Unit>> = listOf(
    "settings" to ExportState.Idle,
    "exporting" to ExportState.Preparing,
    "export ready" to ExportState.Ready(oneFile),
    "export saved" to ExportState.Ready(oneFile, saved = oneFile.files.toSet()),
    "export in parts" to ExportState.Ready(threeFiles, saved = setOf(threeFiles.files[0]), saveFailed = true),
    "export failed" to ExportState.Failed,
).map { (name, export) ->
    name to {
        SettingsScreen(
            ThemeChoice.LIGHT, {}, TextSizeChoice.DEFAULT, {}, AutoLockChoice.ONE_HOUR, {}, BiometricSetting(BiometricKind.FINGERPRINT, isOn = false), {},
            export, {}, {}, {}, onLetGo = {}, onDone = {},
        )
    }
}
