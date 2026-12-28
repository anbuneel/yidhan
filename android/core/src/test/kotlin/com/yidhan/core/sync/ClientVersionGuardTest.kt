package com.yidhan.core.sync

import com.yidhan.core.letters.FakeLetterServer
import com.yidhan.core.letters.LetterExpiry
import com.yidhan.core.letters.LetterRefusal
import com.yidhan.core.letters.LetterSheet
import com.yidhan.core.letters.LetterSource
import com.yidhan.core.letters.LetterSourceRead
import com.yidhan.core.letters.LetterState
import com.yidhan.core.session.VaultKeyHolder
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.ownUser
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking

class ClientVersionGuardTest {
    @Test
    fun `evaluates versionCode against min_android_version floor`() {
        assertEquals(ClientVersionStatus.Ok(1, 1), ClientVersionGuard.evaluate(1, 1))
        assertEquals(ClientVersionStatus.Ok(3, 1), ClientVersionGuard.evaluate(1, 3))
        assertEquals(ClientVersionStatus.ClientOutdated(1, 2), ClientVersionGuard.evaluate(2, 1))
        assertTrue(ClientVersionGuard.blocksSends(ClientVersionStatus.ClientOutdated(1, 2)))
        assertFalse(ClientVersionGuard.blocksSends(ClientVersionStatus.Ok(2, 2)))
        assertFalse(ClientVersionGuard.blocksSends(ClientVersionStatus.Unknown(ClientVersionUnknownReason.OFFLINE)))
        assertFalse(ClientVersionGuard.blocksSends(ClientVersionStatus.Unknown(ClientVersionUnknownReason.UNREACHABLE)))
        assertFalse(ClientVersionGuard.blocksSends(ClientVersionStatus.Unknown(ClientVersionUnknownReason.NOT_PROVISIONED)))
    }

    @Test
    fun `missing column 42703 fails open and never blocks`() {
        val missing = ClientVersionRead.Refused("42703", """column schema_version.min_android_version does not exist""")
        assertEquals(
            ClientVersionStatus.Unknown(ClientVersionUnknownReason.NOT_PROVISIONED),
            ClientVersionGuard.classify(missing, clientVersion = 1),
        )
        assertFalse(ClientVersionGuard.blocksSends(ClientVersionGuard.classify(missing, 1)))

        for (code in listOf("42P01", "PGRST205")) {
            val status = ClientVersionGuard.classify(ClientVersionRead.Refused(code, null), 1)
            assertEquals(ClientVersionStatus.Unknown(ClientVersionUnknownReason.NOT_PROVISIONED), status)
            assertFalse(ClientVersionGuard.blocksSends(status))
        }

        val cacheMiss = ClientVersionRead.Refused(null, "Could not find the 'min_android_version' column of 'schema_version' in the schema cache")
        assertEquals(
            ClientVersionStatus.Unknown(ClientVersionUnknownReason.NOT_PROVISIONED),
            ClientVersionGuard.classify(cacheMiss, 1),
        )
    }

    @Test
    fun `network and row errors fail open`() {
        assertEquals(ClientVersionStatus.Unknown(ClientVersionUnknownReason.OFFLINE), ClientVersionGuard.classify(ClientVersionRead.Offline, 1))
        assertEquals(ClientVersionStatus.Unknown(ClientVersionUnknownReason.UNREACHABLE), ClientVersionGuard.classify(ClientVersionRead.Nothing, 1))
        assertEquals(ClientVersionStatus.Unknown(ClientVersionUnknownReason.NOT_PROVISIONED), ClientVersionGuard.classify(ClientVersionRead.NoUsableRow, 1))
        assertEquals(ClientVersionStatus.Unknown(ClientVersionUnknownReason.NOT_PROVISIONED), ClientVersionGuard.classify(ClientVersionRead.MinVersion(0), 1))
        assertEquals(ClientVersionStatus.Unknown(ClientVersionUnknownReason.UNREACHABLE), ClientVersionGuard.classify(ClientVersionRead.Refused("08006", "connection failure"), 1))
    }

    @Test
    fun `persists outdated floor across offline drops and restarts and clears on upgrade or lowered floor`() {
        val storage = InMemoryClientVersionFloorStorage()
        val gate = ClientVersionGate(clientVersion = 1, storage = storage)
        assertFalse(gate.blocksSends)
        assertNull(storage.readFloor())

        // Confirmed outdated persists the floor.
        assertEquals(ClientVersionStatus.ClientOutdated(1, 3), gate.apply(ClientVersionRead.MinVersion(3)))
        assertTrue(gate.blocksSends)
        assertEquals(3, storage.readFloor())

        // Offline drop or unreachable check retains the confirmed outdated state.
        assertEquals(ClientVersionStatus.ClientOutdated(1, 3), gate.apply(ClientVersionRead.Offline))
        assertEquals(ClientVersionStatus.ClientOutdated(1, 3), gate.apply(ClientVersionRead.Nothing))
        assertEquals(ClientVersionStatus.ClientOutdated(1, 3), gate.apply(ClientVersionRead.Refused("42703", null)))
        assertTrue(gate.blocksSends)

        // App restart on the same versionCode restores the confirmed floor immediately.
        val restarted = ClientVersionGate(clientVersion = 1, storage = storage)
        assertEquals(ClientVersionStatus.ClientOutdated(1, 3), restarted.status)
        assertTrue(restarted.blocksSends)

        // Lowering min_android_version clears the block and persisted floor.
        assertEquals(ClientVersionStatus.Ok(1, 1), restarted.apply(ClientVersionRead.MinVersion(1)))
        assertFalse(restarted.blocksSends)
        assertNull(storage.readFloor())

        // Persisting again and then upgrading versionCode clears the floor on launch.
        restarted.apply(ClientVersionRead.MinVersion(2))
        assertEquals(2, storage.readFloor())
        val upgraded = ClientVersionGate(clientVersion = 2, storage = storage)
        assertFalse(upgraded.blocksSends)
        assertNull(storage.readFloor())
    }

    @Test
    fun `sync line hides retry and shows update caption when client outdated`() {
        val line = SyncLine.of(
            pending = 0,
            blocked = 2,
            blockedError = "[42501] denied",
            isOnline = true,
            isStuck = false,
            isRetrying = false,
            isDatabaseBehind = false,
            isClientOutdated = true,
        )
        assertEquals(SyncLine.Retry.CLIENT_OUTDATED, (line as SyncLine.Blocked).retry)
    }

    @Test
    fun `letter sheet blocks create and expiry change while allowing stop sharing when outdated`() = runBlocking {
        val time = Instant.parse("2027-01-15T08:00:00.250Z")
        val server = FakeLetterServer { time }
        val keys = VaultKeyHolder().apply { hold(fakeKey(), ownUser) }
        val scope = CoroutineScope(Dispatchers.Unconfined)
        val source = LetterSource("Title", "<p>Body</p>", emptyList(), "hash-1")
        val gate = ClientVersionGate(clientVersion = 1)

        // First create a live letter while up to date.
        val initial = LetterSheet(noteOne, server, { LetterSourceRead.Ready(source) }, keys, scope, { time }, clientVersionGate = gate)
        initial.load()?.join()
        initial.create()?.join()
        assertNotNull(initial.state.value.link)
        initial.close()

        // Floor rises: client is now outdated.
        gate.apply(ClientVersionRead.MinVersion(2))
        val sheet = LetterSheet(noteOne, server, { LetterSourceRead.Ready(source) }, keys, scope, { time }, clientVersionGate = gate)
        sheet.load()?.join()
        assertEquals(LetterSheet.Phase.READY, sheet.state.value.phase)
        assertTrue(sheet.state.value.letter is LetterState.Live)
        assertEquals(LetterRefusal.CLIENT_OUTDATED, sheet.state.value.refusal)

        // Create and expiry change are blocked with zero writes.
        assertNull(sheet.create())
        assertNull(sheet.changeExpiry(LetterExpiry.THIRTY_DAYS))

        // Stop sharing MUST remain allowed!
        sheet.stop()?.join()
        assertEquals(LetterState.Stopped, sheet.state.value.letter)
        sheet.close()
        keys.clear()
    }
}
