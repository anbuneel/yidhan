package com.yidhan.core.session

import com.yidhan.core.vault.AccountMetadata
import com.yidhan.core.vault.RecoveryKey
import com.yidhan.core.vault.RecoveryKit
import com.yidhan.core.vault.RecoveryWrapMetadata
import com.yidhan.core.vault.VaultMetadata
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.core.vault.VaultProcedureException.Reason
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.serialization.json.JsonObject

/** What the account's row says about its recovery key. */
enum class RecoveryKeyState {
    /** Not read yet, or only without a connection: the copy on this phone never says. */
    UNKNOWN,

    /** The account has no vault this build can wrap a key for yet (a migration to come). */
    NOT_READY,

    /** A readable vault with no recovery key. */
    ABSENT,
    PRESENT,

    /** A damaged recovery wrap or vault, or one from a newer app. Never written over. */
    UNREADABLE;

    companion object {
        internal fun of(account: AccountMetadata): RecoveryKeyState {
            val vault = account.metadata["vault"]
            return when (VaultMetadata.read(vault)) {
                VaultMetadata.Read.Absent -> NOT_READY
                VaultMetadata.Read.Unsupported, VaultMetadata.Read.Malformed -> UNREADABLE
                is VaultMetadata.Read.Valid -> when (RecoveryWrapMetadata.read((vault as? JsonObject)?.get("recoveryWrap"))) {
                    RecoveryWrapMetadata.Read.Absent -> ABSENT
                    is RecoveryWrapMetadata.Read.Valid -> PRESENT
                    RecoveryWrapMetadata.Read.Unsupported, RecoveryWrapMetadata.Read.Malformed -> UNREADABLE
                }
            }
        }
    }
}

/** The library's quiet line for an account with no recovery key (`src/components/RecoveryKeyReminder.tsx`). */
object RecoveryReminder {
    /** Enough notes to be worth protecting. The two starter notes count. */
    const val NOTE_COUNT = 5

    /** Only over a readable vault with no wrap at all, never on a build too old to write, and never again after "Not now". */
    fun isDue(state: RecoveryKeyState, notes: Int, isOutdated: Boolean, isDismissed: Boolean) =
        state == RecoveryKeyState.ABSENT && notes >= NOTE_COUNT && !isOutdated && !isDismissed
}

data class RecoveryKitState(
    /** Null: closed. */
    val step: Step? = null,
    /** The key, grouped, while it is shown or checked. */
    val recoveryKey: String? = null,
    val error: String? = null,
    /** Trying again could make a key. False when only something elsewhere can change that. */
    val canTryAgain: Boolean = false,
    /** A key was there when this opened, and the new one replaces it. */
    val replacesKey: Boolean = false,
    /** A key was saved from Settings, since it opened. */
    val savedKey: Boolean = false,
) {
    enum class Step {
        PREPARING,

        /** No key could be made. [error] says why. */
        FAILED,

        /** The key, shown. */
        SHOW,

        /** The key, typed back. */
        CONFIRM,
        SAVING,
    }

    /** One of these is a secret. */
    override fun toString() = "RecoveryKitState($step)"
}

/**
 * Making or replacing the recovery key of an open vault, from Settings or the library's reminder
 * (`src/components/RecoveryKeyKit.tsx`). It is shown once, typed back, then saved.
 *
 * The key's text lives here only while the screen is up. Every way out (Cancel, a save, a lock, a
 * sign-out) clears it and wipes the kit, and a result that comes later goes nowhere.
 *
 * [AppSession] owns this and calls [drop] on every lock, sign-out and change of account. Same
 * thread as [AppSession].
 */
class RecoveryKitFlow internal constructor(
    private val run: (suspend () -> Unit) -> Job,
    private val make: suspend (replaceExisting: Boolean) -> RecoveryKit,
    private val save: suspend (RecoveryKit, onSend: () -> Unit) -> Unit,
    private val refresh: () -> Job,
    /** Null unless the vault is open. */
    private val stored: () -> RecoveryKeyState?,
) {
    private val mutableState = MutableStateFlow(RecoveryKitState())
    val state: StateFlow<RecoveryKitState> = mutableState.asStateFlow()

    /** Not private, so a test can show that it is wiped. */
    internal var kit: RecoveryKit? = null
        private set
    private var fromSettings = false
    private var writeSent = false

    /** Moves on every opening and every exit. A result of an older one is dropped. */
    private var generation = 0

    /**
     * Opens it and makes a key. Replacing one is the reader's choice: only Settings offers it, and
     * only when it has just said that there is one.
     */
    fun open(fromSettings: Boolean): Job = run {
        val before = stored()
        if (before == null || state.value.step != null) return@run
        this.fromSettings = fromSettings
        prepare(replacesKey = fromSettings && before == RecoveryKeyState.PRESENT)
    }

    fun tryAgain(): Job = run {
        if (state.value.step == RecoveryKitState.Step.FAILED && state.value.canTryAgain) prepare(state.value.replacesKey)
    }

    private suspend fun prepare(replacesKey: Boolean) {
        val started = ++generation
        mutableState.value = RecoveryKitState(RecoveryKitState.Step.PREPARING, replacesKey = replacesKey)
        val made = try {
            make(replacesKey)
        } catch (error: Exception) {
            if (error is CancellationException) throw error
            if (generation == started) mutableState.update {
                it.copy(step = RecoveryKitState.Step.FAILED, error = RecoveryKitCopy.text(error, writeSent = false), canTryAgain = RecoveryKitCopy.canTryAgain(error))
            }
            return
        }
        if (generation != started) return made.discard()
        kit = made
        mutableState.update { it.copy(step = RecoveryKitState.Step.SHOW, recoveryKey = made.recoveryKeyText) }
    }

    /** "I've saved it". */
    fun keySaved() = move(RecoveryKitState.Step.SHOW, RecoveryKitState.Step.CONFIRM)

    fun showAgain() = move(RecoveryKitState.Step.CONFIRM, RecoveryKitState.Step.SHOW)

    private fun move(from: RecoveryKitState.Step, to: RecoveryKitState.Step) {
        if (state.value.step == from) mutableState.update { it.copy(step = to, error = null) }
    }

    /**
     * Saves the key once it is typed back. On failure the same key stays, so a retry sends it again
     * or finds that it had landed.
     */
    fun save(typed: String): Job = run {
        val current = kit
        val shown = state.value.recoveryKey
        if (current == null || shown == null || state.value.step != RecoveryKitState.Step.CONFIRM) return@run
        if (!RecoveryKey.textsMatch(typed, shown)) return@run mutableState.update { it.copy(error = SetupCopy.KEY_NOT_MATCHING_YET) }
        val started = generation
        mutableState.update { it.copy(step = RecoveryKitState.Step.SAVING, error = null) }
        try {
            save(current) { if (generation == started) writeSent = true }
        } catch (error: Exception) {
            if (error is CancellationException) throw error
            if (generation == started) mutableState.update { it.copy(step = RecoveryKitState.Step.CONFIRM, error = RecoveryKitCopy.text(error, writeSent)) }
            return@run
        }
        if (generation != started) return@run
        val saidInSettings = fromSettings
        drop()
        mutableState.value = RecoveryKitState(savedKey = saidInSettings)
    }

    /** Cancel. Not while a save runs: its key may be the one that works from here on. */
    fun close() {
        if (state.value.step == null || state.value.step == RecoveryKitState.Step.SAVING) return
        val mayHaveSaved = writeSent
        drop()
        if (mayHaveSaved) refresh()
    }

    /** Settings closed: "Recovery key saved." has been read. */
    fun clearSaved() = mutableState.update { it.copy(savedKey = false) }

    /** Puts everything away. */
    internal fun drop() {
        generation++
        kit?.discard()
        kit = null
        writeSent = false
        fromSettings = false
        mutableState.value = RecoveryKitState()
    }
}

/**
 * The words of the recovery-key screen and its rows (`RecoveryKitCopy` in `RecoveryKitModel.swift`), from
 * `RecoveryKeyKit.tsx`, `RecoveryKeySettings.tsx` and `RecoveryKeyReminder.tsx`. The shown and typed-back
 * steps use [SetupCopy]. No line here ever includes the recovery key or a server message.
 */
object RecoveryKitCopy {
    const val TITLE = "Make a recovery key"
    const val PREPARING = "Making your recovery key…"
    const val REPLACES = "The new key replaces your current one once it is saved."
    const val TRY_AGAIN = "Try again"
    const val CANCEL = "Cancel"

    // The settings row.
    const val SETTINGS_TITLE = "Recovery key"
    const val MAKE = "Make a recovery key"
    const val MAKE_NEW = "Make a new recovery key"
    const val SAVED = "Recovery key saved."
    const val PRESENT = "You have a recovery key. It opens your notes if you forget your passphrase."
    const val ABSENT = "You don’t have a recovery key. Without one, no one can open your notes if you lose your passphrase."

    /** `UNREADABLE_RECOVERY_KEY`, with the address: the app has no Support page. */
    const val UNREADABLE = "Yidhan can’t read the recovery key record in your account, so it won’t replace it. Your passphrase still opens " +
        "your notes, so keep it safe. To have the record repaired, write to us at yidhan.vercel.app/support."
    const val UNKNOWN = "Checking for your recovery key needs a connection."
    const val OUTDATED = "Update Yidhan before making or replacing a recovery key."

    // The library's line.
    const val REMINDER = "If you lose your passphrase, only a recovery key can open your notes. You don’t have one yet."
    const val NOT_NOW = "Not now"

    // Failures.
    const val OFFLINE = "You’re offline. Saving a recovery key needs a connection. Nothing has changed."
    const val NOT_READY = "A recovery key can’t be made just yet. Lock your notes, unlock with your passphrase, then try again."
    const val EXISTS = "You already have a recovery key, made on another device. You can replace it in Settings, under Recovery key."
    const val CLIENT_OUTDATED = "Update Yidhan before making a recovery key."
    const val CHANGED = "Your recovery key or encryption key was changed on another device. Unlock again, then make a new recovery key."
    const val FAILED = "The recovery key didn’t save. Try again."

    /** A write went out and nothing confirmed it. Either key may be the one that works. */
    const val MAY_NOT_HAVE_SAVED = "This recovery key may not have saved. Keep it, and any older one, and try again."

    /** The line under the row in Settings. */
    fun status(state: RecoveryKeyState, isOutdated: Boolean, wasSaved: Boolean): String = when {
        isOutdated -> OUTDATED
        wasSaved -> SAVED
        else -> when (state) {
            RecoveryKeyState.UNKNOWN -> UNKNOWN
            RecoveryKeyState.NOT_READY -> NOT_READY
            RecoveryKeyState.ABSENT -> ABSENT
            RecoveryKeyState.PRESENT -> PRESENT
            RecoveryKeyState.UNREADABLE -> UNREADABLE
        }
    }

    /** The row's action, or null where making a key could not work. */
    fun action(state: RecoveryKeyState, isOutdated: Boolean): String? = when {
        isOutdated -> null
        state == RecoveryKeyState.ABSENT -> MAKE
        state == RecoveryKeyState.PRESENT -> MAKE_NEW
        else -> null
    }

    /** `errorMessage` in `RecoveryKeyKit.tsx`. Never the error's own text. */
    internal fun text(error: Exception, writeSent: Boolean): String {
        val reason = (error as? VaultProcedureException)?.reason
        return when {
            reason == Reason.NOT_READY || reason == Reason.KEYS_DO_NOT_VERIFY -> NOT_READY
            reason == Reason.RECOVERY_KEY_EXISTS -> EXISTS
            reason == Reason.UNREADABLE_STORED_VALUE -> UNREADABLE
            reason == Reason.CHANGED_ELSEWHERE || reason == Reason.ACCOUNT_CHANGED -> CHANGED
            writeSent || reason == Reason.NOT_PERSISTED -> MAY_NOT_HAVE_SAVED
            reason == Reason.CLIENT_OUTDATED -> CLIENT_OUTDATED
            (error as? AuthGatewayException)?.reason == AuthGatewayException.Reason.NETWORK -> OFFLINE
            else -> FAILED
        }
    }

    internal fun canTryAgain(error: Exception) = when ((error as? VaultProcedureException)?.reason) {
        Reason.RECOVERY_KEY_EXISTS, Reason.UNREADABLE_STORED_VALUE, Reason.CHANGED_ELSEWHERE, Reason.ACCOUNT_CHANGED,
        Reason.NOT_READY, Reason.KEYS_DO_NOT_VERIFY -> false
        else -> true
    }
}
