package com.yidhan.core.session

import com.yidhan.core.crypto.hex
import com.yidhan.core.crypto.list
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.FakeAccountStore.WriteBehaviour
import com.yidhan.core.vault.FakeStoreException
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.unlock
import com.yidhan.core.vault.unlocked
import com.yidhan.core.vault.webAccount
import com.yidhan.core.vault.webAccounts
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.serialization.json.JsonPrimitive

private val upgradeFields = setOf("encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version")

/** The migration and the key-check upgrade that follow a passphrase unlock. */
class FollowUpSessionTest {
    private val unmigrated get() = webAccount("unmigrated")

    /** No vault, and a key check in the old format: both follow-ups. */
    private val both get() = webAccount("unmigrated-v1-key-check")

    private val SessionHarness.writtenFields get() = gateway.writes.map { it.keys }

    private fun SessionHarness.assertTicketsWiped(message: String? = null) = returned.forEach {
        assertTrue(it.followUp.migration?.master?.isWiped ?: true, message)
        assertTrue(it.followUp.migration?.passphrase?.storage?.isWiped ?: true, message)
        assertTrue(it.followUp.legacyKeyCheckUpgrade?.keys?.isWiped ?: true, message)
    }

    // Where they should not run

    @Test
    fun `a lock, sign-out or auto-lock before the write sends nothing and wipes the tickets`() {
        for ((name, landing, leave) in waysOut) {
            for (stage in listOf("Argon2id", "the read before the write", "the write")) sessionTest(unmigrated) {
                val gate = Gate()
                when (stage) {
                    "Argon2id" -> beforeDerivation = gate::pass
                    // The setup check, the unlock, then the migration's own read.
                    "the read before the write" -> gateway.beforeRead = { if (it == 3) gate.pass() }
                    else -> gateway.beforeWrite = gate::pass
                }
                unlocked(unmigrated)
                gate.untilArrived()
                assertEquals(Screen.UNLOCKED, screen)
                leave()
                assertTicketsWiped("$name at $stage")
                gate.open()
                settled()
                assertEquals(landing, screen, "$name at $stage")
                assertEquals(emptyList(), gateway.writes, "$name at $stage")
                assertEquals(unmigrated.metadata, gateway.store("unmigrated").metadata, "$name at $stage")
            }
        }
    }

    @Test
    fun `a wrong passphrase writes nothing`() = sessionTest(both) {
        signedIn(both)
        wrongPassphrase()
        settled()
        assertEquals(emptyList(), gateway.writes)
    }

    /** Over every web account: a vault in any form is never written over, and a current account is left alone. */
    @Test
    fun `each account gets the writes the web would send, and no others`() {
        val opening = webAccounts.filter { account -> account.attempts.any { it["result"] == JsonPrimitive("unlocked") } }
        assertEquals(15, opening.size)
        for (account in opening) sessionTest(account) {
            unlocked(account)
            settled()
            val attempt = account.attempts.first { it["result"] == JsonPrimitive("unlocked") }
            val expected = buildList {
                if (attempt.list("writes").isNotEmpty()) add(upgradeFields)
                if (attempt["hasMigration"] == JsonPrimitive(true)) add(setOf("vault"))
            }
            assertEquals(expected, writtenFields, account.name)
            assertEquals(account.masterKeyHex, assertNotNull(heldKeys).hex(), account.name)
            assertTicketsWiped(account.name)
        }
    }

    // What they do

    @Test
    fun `an account with no vault is upgraded, then migrated, and only once`() = sessionTest(both) {
        unlocked(both)
        settled()
        assertEquals(listOf(upgradeFields, setOf("vault")), writtenFields)
        session.lock()
        session.unlock(both.passphrase.toCharArray()).join()
        settled()
        assertEquals(Screen.UNLOCKED, screen)
        assertEquals(PassphraseUnlock.Path.VAULT, returned.last().path)
        assertEquals(2, gateway.writes.size)
        assertEquals(both.masterKeyHex, assertNotNull(heldKeys).hex())
    }

    @Test
    fun `a failed follow-up leaves the vault open, says nothing and runs again at the next unlock`() = sessionTest(both) {
        gateway.store(both.name).scriptWrites(WriteBehaviour.FAIL, WriteBehaviour.FAIL)
        unlocked(both)
        val open = state
        settled()
        // The upgrade's failure did not stop the migration.
        assertEquals(listOf(upgradeFields, setOf("vault")), writtenFields)
        assertEquals(both.metadata, gateway.store(both.name).metadata)
        assertEquals(open, state)
        assertEquals(false, assertNotNull(heldKeys).isWiped)
        assertTicketsWiped()

        session.lock()
        session.unlock(both.passphrase.toCharArray()).join()
        settled()
        assertEquals(4, gateway.writes.size)
        assertOpensFromItsVault(both)
    }

    @Test
    fun `no connection after the unlock writes nothing and keeps the vault open`() = sessionTest(both) {
        gateway.beforeRead = { if (it > 2) throw FakeStoreException("no connection") }
        unlocked(both)
        settled()
        assertEquals(Screen.UNLOCKED, screen)
        assertEquals(emptyList(), gateway.writes)
    }

    @Test
    fun `an unlock right after a lock does not run two migrations`() = sessionTest(unmigrated) {
        val gate = Gate()
        beforeDerivation = gate::pass
        unlocked(unmigrated)
        gate.untilArrived()
        session.lock()
        session.unlock(unmigrated.passphrase.toCharArray()).join()
        gate.open()
        settled()
        assertEquals(listOf<Set<String>>(setOf("vault")), writtenFields)
        assertOpensFromItsVault(unmigrated)
        assertTicketsWiped()
    }

    private suspend fun SessionHarness.assertOpensFromItsVault(account: AccountVector) {
        val outcome = unlock(account.passphrase, account.userId, gateway.store(account.name).metadata).unlocked
        assertEquals(PassphraseUnlock.Path.VAULT, outcome.path)
        outcome.use { assertEquals(account.masterKeyHex, it.keys.hex()) }
    }
}
