package com.yidhan.core.sync

import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/**
 * Advisory minimum Android client version gate (`docs/plans/2026-11-07-public-launch-plan.md`,
 * "Cross-platform launch gates", and `DECISIONS.md`, 2026-12-27).
 *
 * Separate from [SchemaGuard] (`schema_version.version`):
 * - Reads `schema_version.min_android_version` in a separate fail-open request so a missing
 *   column (`42703`) carries on and never becomes [SchemaCompatibility.DatabaseBehind].
 * - Compares against Android `versionCode` (`BuildConfig.VERSION_CODE`).
 * - Enters a separate [ClientVersionStatus.ClientOutdated] state that blocks outgoing sync
 *   sends, creating new letters (and expiry changes), creating/replacing recovery keys,
 *   Settings passphrase change, and first-time setup; skips background vault/key-check
 *   upgrades silently; and keeps local reads, search, local saves, pulls, export, Stop
 *   sharing, account deletion, and recovery-key passphrase reset working.
 * - Persists a confirmed outdated floor across offline drops and app restarts, and clears it
 *   on app upgrade or when the server lowers `min_android_version`.
 */
sealed interface ClientVersionStatus {
    data class Ok(val clientVersion: Int, val minVersion: Int) : ClientVersionStatus

    data class ClientOutdated(val clientVersion: Int, val minVersion: Int) : ClientVersionStatus

    data class Unknown(val reason: ClientVersionUnknownReason) : ClientVersionStatus
}

enum class ClientVersionUnknownReason {
    OFFLINE,
    UNREACHABLE,
    NOT_PROVISIONED,
}

/** What a read of `schema_version.min_android_version` came back with. */
sealed interface ClientVersionRead {
    data object Offline : ClientVersionRead

    data class MinVersion(val minVersion: Int) : ClientVersionRead

    data object NoUsableRow : ClientVersionRead

    data class Refused(val code: String?, val message: String?) : ClientVersionRead

    data object Nothing : ClientVersionRead
}

/** Reads `schema_version.min_android_version` in a separate fail-open request. Never throws, except when cancelled. */
fun interface ClientVersionReader {
    suspend fun read(): ClientVersionRead
}

class ClientOutdatedException(val clientVersion: Int, val minVersion: Int) :
    Exception("Client version $clientVersion is below minimum required $minVersion")

object ClientVersionGuard {
    const val DEFAULT_CLIENT_VERSION = 1

    private val MISSING_CODES = setOf("42703", "42P01", "PGRST205")

    fun evaluate(minVersion: Int, clientVersion: Int): ClientVersionStatus =
        if (clientVersion >= minVersion) {
            ClientVersionStatus.Ok(clientVersion, minVersion)
        } else {
            ClientVersionStatus.ClientOutdated(clientVersion, minVersion)
        }

    fun blocksSends(status: ClientVersionStatus): Boolean = status is ClientVersionStatus.ClientOutdated

    /**
     * Turns a [ClientVersionRead] into a [ClientVersionStatus].
     * Every failure (including `42703`) lands on [ClientVersionStatus.Unknown], never `DatabaseBehind`.
     */
    fun classify(read: ClientVersionRead, clientVersion: Int): ClientVersionStatus = when (read) {
        ClientVersionRead.Offline -> ClientVersionStatus.Unknown(ClientVersionUnknownReason.OFFLINE)
        is ClientVersionRead.MinVersion ->
            if (read.minVersion >= 1) evaluate(read.minVersion, clientVersion)
            else ClientVersionStatus.Unknown(ClientVersionUnknownReason.NOT_PROVISIONED)
        ClientVersionRead.NoUsableRow -> ClientVersionStatus.Unknown(ClientVersionUnknownReason.NOT_PROVISIONED)
        ClientVersionRead.Nothing -> ClientVersionStatus.Unknown(ClientVersionUnknownReason.UNREACHABLE)
        is ClientVersionRead.Refused ->
            if (isMissingColumnOrTable(read)) ClientVersionStatus.Unknown(ClientVersionUnknownReason.NOT_PROVISIONED)
            else ClientVersionStatus.Unknown(ClientVersionUnknownReason.UNREACHABLE)
    }

    private fun isMissingColumnOrTable(read: ClientVersionRead.Refused): Boolean {
        if (read.code in MISSING_CODES) return true
        val text = read.message.orEmpty().lowercase()
        val mentionsTarget = "min_android_version" in text || "schema_version" in text
        return mentionsTarget && ("does not exist" in text || "not find" in text)
    }
}

/** Persists a confirmed outdated `min_android_version` floor across offline drops and restarts. */
interface ClientVersionFloorStorage {
    fun readFloor(): Int?
    fun writeFloor(minVersion: Int?)
}

class InMemoryClientVersionFloorStorage(initialFloor: Int? = null) : ClientVersionFloorStorage {
    private val lock = Any()
    private var floor: Int? = initialFloor

    override fun readFloor(): Int? = synchronized(lock) { floor }

    override fun writeFloor(minVersion: Int?) = synchronized(lock) {
        floor = minVersion
    }
}

/**
 * Shared, thread-safe client version state for [com.yidhan.core.session.AppSession],
 * sync engine, and letter sheet. Separate from [SchemaGate]: never blocks local saves or pulls.
 */
class ClientVersionGate(
    clientVersion: Int = ClientVersionGuard.DEFAULT_CLIENT_VERSION,
    private val storage: ClientVersionFloorStorage? = null,
) {
    val clientVersion: Int = clientVersion.coerceAtLeast(1)
    private val lock = Any()
    private val mutableState: MutableStateFlow<ClientVersionStatus>

    init {
        val persisted = storage?.readFloor()
        val initial = when {
            persisted == null -> ClientVersionStatus.Unknown(ClientVersionUnknownReason.UNREACHABLE)
            this.clientVersion < persisted -> ClientVersionStatus.ClientOutdated(this.clientVersion, persisted)
            else -> {
                // This build is now at or above the persisted floor (app was upgraded).
                storage.writeFloor(null)
                ClientVersionStatus.Unknown(ClientVersionUnknownReason.UNREACHABLE)
            }
        }
        mutableState = MutableStateFlow(initial)
    }

    val state: StateFlow<ClientVersionStatus> = mutableState.asStateFlow()

    val status: ClientVersionStatus get() = mutableState.value

    val blocksSends: Boolean get() = ClientVersionGuard.blocksSends(mutableState.value)

    val outdated: ClientVersionStatus.ClientOutdated?
        get() = mutableState.value as? ClientVersionStatus.ClientOutdated

    fun checkSendable() {
        val current = outdated ?: return
        throw ClientOutdatedException(current.clientVersion, current.minVersion)
    }

    fun apply(read: ClientVersionRead): ClientVersionStatus =
        update(ClientVersionGuard.classify(read, clientVersion))

    fun update(incoming: ClientVersionStatus): ClientVersionStatus = synchronized(lock) {
        val current = mutableState.value
        val resolved = when (incoming) {
            is ClientVersionStatus.ClientOutdated -> {
                storage?.writeFloor(incoming.minVersion)
                incoming
            }
            is ClientVersionStatus.Ok -> {
                storage?.writeFloor(null)
                incoming
            }
            is ClientVersionStatus.Unknown -> {
                if (current is ClientVersionStatus.ClientOutdated && clientVersion < current.minVersion) {
                    // Retain confirmed outdated restriction across offline drops or unreachable checks.
                    current
                } else {
                    incoming
                }
            }
        }
        mutableState.value = resolved
        resolved
    }
}

object ClientVersionCopy {
    const val OUTDATED_TITLE = "Update required to sync."
    const val OUTDATED_BODY = "Your edits are saved on this device, and syncing will resume after you update Yidhan."
    const val CHECK_AGAIN = "Check again"
    const val CHECKING = "Checking..."
    const val SETUP_TITLE = "Update Yidhan to set up your account."
    const val SETUP_BODY = "This version of Yidhan is too old to set up a new account. Update Yidhan from Google Play, then try again."

    fun versions(current: Int, minimum: Int) = "Version $current · minimum required $minimum"
}
