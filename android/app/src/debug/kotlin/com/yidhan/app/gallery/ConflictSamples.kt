package com.yidhan.app.gallery

import androidx.compose.runtime.Composable
import com.yidhan.app.conflict.ConflictScreen
import com.yidhan.core.conflict.ConflictPreview
import com.yidhan.core.conflict.ConflictVersion
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteText
import java.util.UUID
import kotlinx.coroutines.delay

// The conflict screen in each state (`ConflictGallery.swift`). Every note is made up, and nothing is saved.

private val mine = ConflictVersion.Opened(
    NoteText("Garden plan", "<p>Plant the tomatoes along the south fence.</p><p>Water every second morning.</p><p>Ask about the shared compost bin.</p>"),
)
private val theirs = ConflictVersion.Opened(NoteText("Garden plan", "<p>Plant the tomatoes along the south fence.</p><p>Water every morning in July.</p>"))

private fun preview(local: ConflictVersion, server: ConflictVersion, isFaded: Boolean = false): ConflictPreview {
    val isDeleted = server == ConflictVersion.Deleted
    return ConflictPreview(
        LowercaseUuid(UUID(0, 1)), local, server, 1_797_000_000_000, if (isDeleted) null else 1_796_990_000_000,
        ConflictPreview.Shown("made up", if (isDeleted) null else "made up too", isServerFaded = isFaded),
    )
}

val conflictSamples: List<Pair<String, @Composable () -> Unit>> = listOf(
    "two versions" to preview(mine, theirs),
    "words match" to preview(mine, mine),
    "faded elsewhere" to preview(mine, theirs, isFaded = true),
    "deleted elsewhere" to preview(mine, ConflictVersion.Deleted),
    "other version locked" to preview(mine, ConflictVersion.Locked),
    "this version locked" to preview(ConflictVersion.Locked, theirs),
).map { (name, preview) ->
    name to @Composable {
        ConflictScreen(preview, onChoose = {
            delay(400)
            error("Every choice fails here")
        }, onNotNow = {})
    }
}
