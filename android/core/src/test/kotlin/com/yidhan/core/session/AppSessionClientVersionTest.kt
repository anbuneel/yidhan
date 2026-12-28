package com.yidhan.core.session

import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.sync.ClientVersionGate
import com.yidhan.core.sync.ClientVersionRead
import com.yidhan.core.sync.ClientVersionStatus
import com.yidhan.core.sync.InMemoryClientVersionFloorStorage
import com.yidhan.core.vault.RecoveryKit
import com.yidhan.core.vault.RecoveryVector
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.core.vault.webAccount
import com.yidhan.core.vault.webProcedure
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.runBlocking

class AppSessionClientVersionTest {
    private fun runHarness(
        vararg accounts: com.yidhan.core.vault.AccountVector,
        gate: ClientVersionGate = ClientVersionGate(clientVersion = 1),
        block: suspend SessionHarness.() -> Unit,
    ) = runBlocking {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val harness = SessionHarness(scope, FakeAuthGateway(*accounts), clientVersionGate = gate)
            harness.block()
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `first-time setup is blocked when outdated and unblocks when floor lowers`() {
        val noSalt = webAccount("no-salt")
        val storage = InMemoryClientVersionFloorStorage()
        val gate = ClientVersionGate(clientVersion = 1, storage = storage)
        runHarness(noSalt, gate = gate) {
            gateway.minAndroidVersion = ClientVersionRead.MinVersion(2)
            signedIn(noSalt)

            assertEquals(Screen.SET_UP, screen)
            assertEquals(ClientVersionStatus.ClientOutdated(1, 2), session.clientVersionGate.outdated)

            // Preparing setup is refused while outdated.
            session.setup.usePassphrase("correct horse battery staple".toCharArray(), "correct horse battery staple".toCharArray()).join()
            assertEquals(SetupState.Step.PASSPHRASE, session.setup.state.value.step)
            assertNull(session.setup.state.value.recoveryKey)
            assertTrue(gateway.writes.isEmpty())

            // Lowering min_android_version and rechecking unblocks setup.
            gateway.minAndroidVersion = ClientVersionRead.MinVersion(1)
            session.recheckClientVersion().join()
            assertNull(session.clientVersionGate.outdated)
            assertNull(storage.readFloor())

            session.setup.usePassphrase("correct horse battery staple".toCharArray(), "correct horse battery staple".toCharArray()).join()
            assertEquals(SetupState.Step.RECOVERY_KEY, session.setup.state.value.step)
            val recoveryKey = assertNotNull(session.setup.state.value.recoveryKey)
            session.setup.confirmRecoveryKey()

            // If floor rises before save, commit is blocked with zero writes.
            gateway.minAndroidVersion = ClientVersionRead.MinVersion(2)
            session.setup.save(recoveryKey).join()
            assertEquals(SetupState.Step.CONFIRM_RECOVERY_KEY, session.setup.state.value.step)
            assertEquals(ClientVersionStatus.ClientOutdated(1, 2), session.clientVersionGate.outdated)
            assertTrue(gateway.writes.isEmpty())
        }
    }

    @Test
    fun `background vault migration and key-check upgrade skip silently when outdated while unlock succeeds`() {
        val unmigrated = webAccount("unmigrated")
        val gate = ClientVersionGate(clientVersion = 1)
        runHarness(unmigrated, gate = gate) {
            gateway.minAndroidVersion = ClientVersionRead.MinVersion(2)
            signedIn(unmigrated)
            assertEquals(Screen.LOCKED, screen)

            session.unlock(unmigrated.passphrase.toCharArray()).join()
            settled()

            // Unlock itself MUST succeed even when outdated.
            assertEquals(Screen.UNLOCKED, screen)
            assertNotNull(heldKeys)
            // Background migration, key-check upgrade, and marker skipped silently.
            assertTrue(gateway.writes.isEmpty())
            assertTrue(gateway.marked.isEmpty())
        }
    }

    @Test
    fun `recovery-key passphrase reset remains allowed when outdated`() {
        val account = RecoveryVector.account
        val gate = ClientVersionGate(clientVersion = 1).apply { apply(ClientVersionRead.MinVersion(2)) }
        runHarness(account, gate = gate) {
            gateway.minAndroidVersion = ClientVersionRead.MinVersion(2)
            signedIn(account)
            assertEquals(Screen.LOCKED, screen)
            assertEquals(ClientVersionStatus.ClientOutdated(1, 2), session.clientVersionGate.outdated)

            session.useRecoveryKey()
            session.unlockWithRecoveryKey(RecoveryVector.recoveryKeyText).join()
            assertEquals(Screen.NEW_PASSPHRASE, screen)

            session.saveNewPassphrase("new strong recovery passphrase".toCharArray(), "new strong recovery passphrase".toCharArray()).join()
            assertEquals(Screen.UNLOCKED, screen)
            assertNotNull(heldKeys)
            assertTrue(gateway.writes.isNotEmpty())
        }
    }

    @Test
    fun `recovery kit create and replace are blocked when client outdated`() {
        val migrated = webAccount("migrated")
        val gate = ClientVersionGate(clientVersion = 1)
        runHarness(migrated, gate = gate) {
            signedIn(migrated)
            session.unlock(migrated.passphrase.toCharArray()).join()
            val keys = assertNotNull(heldKeys)
            val store = gateway.store(migrated.name)

            gate.apply(ClientVersionRead.MinVersion(2))
            val error = assertFailsWith<VaultProcedureException> {
                RecoveryKit.prepare(keys, migrated.userId, store, replaceExisting = true, clientVersionGate = gate)
            }
            assertEquals(VaultProcedureException.Reason.CLIENT_OUTDATED, error.reason)

            // Prepare while Ok, then floor rises before commit -> commit throws CLIENT_OUTDATED with zero writes.
            gate.apply(ClientVersionRead.MinVersion(1))
            val kit = RecoveryKit.prepare(keys, migrated.userId, store, replaceExisting = true, clientVersionGate = gate)
            val writesBefore = store.writes.size
            gate.apply(ClientVersionRead.MinVersion(2))
            val commitError = assertFailsWith<VaultProcedureException> {
                kit.commit(store)
            }
            assertEquals(VaultProcedureException.Reason.CLIENT_OUTDATED, commitError.reason)
            assertEquals(writesBefore, store.writes.size)
            kit.discard()
        }
    }
}
