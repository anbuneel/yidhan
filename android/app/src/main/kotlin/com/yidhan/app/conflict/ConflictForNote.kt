package com.yidhan.app.conflict

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.yidhan.app.session.SessionNotice
import com.yidhan.app.session.SessionQuietButton
import com.yidhan.app.session.SessionSheet
import com.yidhan.app.session.SessionTitle
import com.yidhan.core.conflict.ConflictChoice
import com.yidhan.core.conflict.ConflictCopy
import com.yidhan.core.conflict.ConflictPreview
import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.HeldKeys
import com.yidhan.store.LocalNoteDatabase
import com.yidhan.store.sync.ConflictResult
import com.yidhan.store.sync.SyncEngine
import com.yidhan.store.sync.conflictPreview
import com.yidhan.store.sync.dismissConflict
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** What the conflict screen asks of the store and the engine. Each can be called from the main thread. */
interface NoteConflicts {
    /** Null when the note is in no conflict, or not any more. */
    suspend fun preview(noteId: LowercaseUuid): ConflictPreview?

    suspend fun resolve(shown: ConflictPreview, choice: ConflictChoice): ConflictResult

    suspend fun dismiss(noteId: LowercaseUuid)
}

/** [held] is the session's, asked on the main thread for each use: a lock wipes the keys. */
class StoredConflicts(private val store: LocalNoteDatabase, private val engine: SyncEngine, private val held: () -> HeldKeys?) : NoteConflicts {
    private fun keys() = held() ?: throw KeyWipedException()

    override suspend fun preview(noteId: LowercaseUuid): ConflictPreview? {
        val keys = keys()
        return withContext(Dispatchers.IO) { store.conflictPreview(noteId, keys) }
    }

    override suspend fun resolve(shown: ConflictPreview, choice: ConflictChoice) = engine.resolveConflict(shown, choice, keys())

    override suspend fun dismiss(noteId: LowercaseUuid) = withContext(Dispatchers.IO) { store.dismissConflict(noteId) }
}

/**
 * The one way to open the conflict screen: with a note's id. It shows the versions stored now, and
 * the newest ones when either changed before the choice.
 *
 * [onSettled] runs when the conflict has ended, by the choice or before it: reload the note and send
 * what waits. [onNotNow] runs once "Not now" is stored, so no sync opens the screen again.
 */
@Composable
fun ConflictForNote(noteId: LowercaseUuid, conflicts: NoteConflicts, onSettled: () -> Unit, onNotNow: () -> Unit) = key(noteId, conflicts) {
    val scope = rememberCoroutineScope()
    val settled by rememberUpdatedState(onSettled)
    val closed by rememberUpdatedState(onNotNow)
    var preview by remember { mutableStateOf<ConflictPreview?>(null) }
    var readings by remember { mutableIntStateOf(0) }
    var hasFailed by remember { mutableStateOf(false) }

    LaunchedEffect(readings) {
        try {
            val stored = conflicts.preview(noteId)
            if (stored == null) settled() else preview = stored
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            preview = null
            hasFailed = true
        }
    }
    val notNow: () -> Unit = {
        scope.launch {
            try {
                conflicts.dismiss(noteId)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (_: Exception) {
                // It closes all the same. The next sync may open it again.
            }
            closed()
        }
    }

    val shown = preview
    if (shown != null) {
        ConflictScreen(
            shown,
            onChoose = { choice ->
                when (conflicts.resolve(shown, choice)) {
                    ConflictResult.RESOLVED -> settled()
                    ConflictResult.CHANGED -> readings++
                }
            },
            onNotNow = notNow,
        )
    } else {
        BackHandler(onBack = notNow)
        if (hasFailed) SessionSheet {
            SessionTitle(ConflictCopy.TITLE, Modifier.padding(bottom = 16.dp))
            SessionNotice(ConflictCopy.NOT_OPENED, Modifier.padding(bottom = 16.dp))
            SessionQuietButton(ConflictCopy.NOT_NOW, notNow)
        }
    }
}
