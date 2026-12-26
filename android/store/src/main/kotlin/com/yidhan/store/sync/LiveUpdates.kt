package com.yidhan.store.sync

import com.yidhan.core.sync.LiveEvent
import com.yidhan.core.sync.LiveServer
import com.yidhan.core.sync.SessionEndedException
import com.yidhan.core.sync.SyncFailureException
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.store.LocalStoreException
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlin.time.TimeMark
import kotlin.time.TimeSource
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/** What [LiveUpdates.run] tells the app. After either, look at [openConflicts] too. */
sealed interface LiveUpdate {
    /** The change came live, and something here changed with it. */
    data class Stored(val event: LiveEvent) : LiveUpdate

    data class Synced(val result: FullSyncResult) : LiveUpdate
}

/**
 * Keeps this device up to date while the app is open (`useNotesSync.ts` and the periodic sync in
 * `useSyncEngine.ts`, `LiveUpdatesFallback.swift`): it stores each change as it comes live, and
 * opens the stream again when it ends.
 *
 * A stream can miss a change, so there is a full sync each time one opens and every [PULL_EVERY].
 */
class LiveUpdates(
    private val engine: SyncEngine,
    private val server: LiveServer,
    private val time: TimeSource = TimeSource.Monotonic,
) {
    private val live = MutableStateFlow(false)

    /** Whether a stream is open. When it is not, changes come with the timed sync only. */
    val isLive: StateFlow<Boolean> = live.asStateFlow()

    /**
     * Runs until it is cancelled: on lock, on sign-out, in the background and offline. Then nothing
     * more is stored, but for a sync that is on its way: [SyncEngine.stop] ends that.
     *
     * Throws [LocalStoreException] and [SessionEndedException], after which another try would fail
     * the same way. [onUpdate] runs in the caller's context.
     */
    suspend fun run(onUpdate: (LiveUpdate) -> Unit): Nothing = coroutineScope {
        suspend fun sync() = onUpdate(LiveUpdate.Synced(engine.fullSync()))

        launch {
            while (true) {
                delay(PULL_EVERY)
                sync()
            }
        }
        follow(onUpdate) { launch { sync() } }
    }

    private suspend fun follow(onUpdate: (LiveUpdate) -> Unit, startSync: () -> Unit): Nothing {
        var failures = 0
        while (true) {
            var openedAt: TimeMark? = null
            try {
                server.events().collect { event ->
                    if (event == LiveEvent.Opened) {
                        openedAt = time.markNow()
                        live.value = true
                        // Not awaited: the changes that come meanwhile wait for the engine by themselves.
                        startSync()
                    } else if (engine.take(event)) {
                        onUpdate(LiveUpdate.Stored(event))
                    }
                }
            } catch (_: SyncFailureException) {
                // Tried again below.
            } catch (_: VaultProcedureException) {
                // Someone else has signed in.
                throw LocalStoreException(LocalStoreException.Reason.WRONG_USER)
            } finally {
                live.value = false
            }
            // A server that closes each stream right after it opens is not asked every two seconds.
            val wasStable = openedAt?.let { it.elapsedNow() >= STABLE_AFTER } == true
            failures = if (wasStable) 1 else failures + 1
            delay(waitAfter(failures))
        }
    }

    internal companion object {
        /** The web's. */
        val PULL_EVERY = 60.seconds
        val STABLE_AFTER = 120.seconds

        /** 2, 4, 8, 16, 32, then 60 seconds, as on the iPhone. */
        fun waitAfter(failures: Int): Duration = minOf(2.seconds * (1 shl (failures - 1).coerceIn(0, 5)), 60.seconds)
    }
}
