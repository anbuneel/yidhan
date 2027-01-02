package com.yidhan.core.vault

import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.PassphraseBytes
import com.yidhan.core.crypto.flippingBit
import com.yidhan.core.crypto.hex
import com.yidhan.core.crypto.masterKey
import com.yidhan.core.crypto.testEngine
import com.yidhan.core.crypto.text
import com.yidhan.core.vault.FakeAccountStore.WriteBehaviour
import com.yidhan.core.vault.VaultProcedureException.Reason
import java.util.concurrent.CountDownLatch
import kotlin.coroutines.cancellation.CancellationException
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.serialization.json.JsonObject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.job
import kotlinx.coroutines.launch

/**
 * The procedures against the fake store: what each does when it works, and what it does when
 * another device, a lost response, a lock or a second tap gets in the way.
 */
class VaultProcedureTest {
    private val setupPassphrase = "fake kotlin setup passphrase 08"
    private val newPassphrase = "Fake kotlin passphrase 06"

    @Test
    fun `only the app's own six words go without a recovery key`() = vaultTest {
        val suggestion = checkNotNull(PassphraseSuggestion.make())
        for (own in listOf(setupPassphrase, suggestion.uppercase(), suggestion.replace("-", " "), "$suggestion-extra", suggestion.substringBeforeLast("-"))) {
            assertStops(Reason.NOT_SUGGESTED, own) { AccountSetup.prepare(own.toCharArray(), vaultUser, vaultDerivation, suggested = true) }
        }
        // Six list words typed by hand still get a recovery key.
        assertTrue(AccountSetup.prepare(suggestion.toCharArray(), vaultUser, vaultDerivation).recoveryKeyText.isNotEmpty())
    }

    @Test
    fun `a setup without a recovery key leaves the field out and never gets one`() = vaultTest {
        val store = FakeAccountStore(vaultUser, JsonObject(emptyMap()))
        val setup = AccountSetup.prepare(checkNotNull(PassphraseSuggestion.make()).toCharArray(), vaultUser, vaultDerivation, suggested = true)
        assertEquals("", setup.recoveryKeyText)
        assertStops(Reason.SET_UP_WITHOUT_RECOVERY_KEY) { setup.newRecoveryKey() }
        setup.commit(store)
        assertFalse("recoveryWrap" in store.writes.single().vault)
    }

    private suspend fun prepareSetup() = AccountSetup.prepare(setupPassphrase.toCharArray(), vaultUser, vaultDerivation)
    private fun emptyStore() = FakeAccountStore(vaultUser, json())

    private fun assertZeroed(key: MasterKey) {
        assertTrue(key.isWiped)
        assertTrue(key.rawForTesting().all { it == 0.toByte() })
    }

    // Setup

    @Test
    fun `setup writes once and the account then unlocks`() = vaultTest {
        val store = FakeAccountStore(vaultUser, json("some_future_field" to true))
        val setup = prepareSetup()
        val recoveryKeyText = setup.recoveryKeyText
        assertFalse(setup.hasSentWrite)

        val keys = setup.commit(store)
        assertTrue(setup.hasSentWrite)
        assertEquals(jsonValue(true), store.metadata["some_future_field"])

        val unlocked = unlock(setupPassphrase, vaultUser, store.metadata).unlocked
        assertEquals(keys.hex(), unlocked.keys.hex())
        assertEquals(PassphraseUnlock.Path.VAULT, unlocked.path)
        assertNull(unlocked.followUp.migration)
        assertNull(unlocked.followUp.legacyKeyCheckUpgrade)
        assertFalse(unlocked.followUp.offerRecoveryKey)

        // K is random, never derived, and the legacy key check is a retired one.
        val derived = PassphraseBytes(setupPassphrase).use { vaultDerivation.legacyMasterKey(it, storedSalt(store.metadata)) }
        assertNotEquals(keys.hex(), derived.hex())
        val legacy = StoredKeyCheck.select(store.metadata.with("vault", null))
        assertFalse(legacy.verifies(keys, vaultUser))
        assertFalse(legacy.verifies(derived, vaultUser))
        assertNotEquals(store.metadata.text("encryption_salt"), validVault(store.metadata).kekSalt)

        // The recovery key shown is the one that opens it.
        assertNotNull(store.recover(recoveryKeyText).pending)

        // A second commit is the same answer, not a second write.
        assertEquals(keys.hex(), setup.commit(store).hex())
        assertEquals(1, store.writes.size)
        assertStops(Reason.ALREADY_SET_UP) { setup.newRecoveryKey() }
    }

    @Test
    fun `two setups share nothing`() = vaultTest {
        val stores = List(2) { emptyStore().also { store -> prepareSetup().commit(store) }.metadata }
        for (field in listOf("encryption_salt", "encryption_key_check", "encryption_key_check_iv")) {
            assertNotEquals(stores[0][field], stores[1][field], field)
        }
        for (field in listOf("kekSalt", "wrappedKey", "wrapIv", "keyCheck", "keyCheckIv", "recoveryWrap")) {
            assertNotEquals(stores[0].vault[field], stores[1].vault[field], field)
        }
    }

    @Test
    fun `the recovery key is gone once setup is saved, and stays while it is not`() = vaultTest {
        val store = emptyStore()
        val setup = prepareSetup()
        val shown = setup.recoveryKeyText
        store.scriptWrites(WriteBehaviour.FAIL)
        assertFailsWith<FakeStoreException> { setup.commit(store) }
        assertEquals(shown, setup.recoveryKeyText)

        val keys = setup.commit(store)
        assertEquals("", setup.recoveryKeyText)
        assertStops(Reason.ALREADY_SET_UP) { setup.newRecoveryKey() }
        // A second tap still gets the account's keys.
        assertEquals(keys.hex(), setup.commit(store).hex())
        assertEquals(keys.hex(), VaultBuilder.openVault(checkNotNull(RecoveryKey.parse(shown)), validVault(store.metadata), vaultUser)?.hex())
    }

    @Test
    fun `setup stops when another device finished first`() = vaultTest {
        val setup = prepareSetup()
        for (name in listOf("new-account", "unmigrated", "migrated")) {
            val store = webAccount(name).store()
            assertStops(Reason.ALREADY_SET_UP, name) { setup.commit(store) }
            assertTrue(store.writes.isEmpty(), name)
        }
        // A valid vault with no salt beside it is still somebody's vault.
        val vaultOnly = FakeAccountStore(vaultUser, webAccount("migrated").metadata.with("encryption_salt", null))
        assertStops(Reason.ALREADY_SET_UP) { setup.commit(vaultOnly) }
        val other = FakeAccountStore(otherVaultUser, json())
        assertStops(Reason.ACCOUNT_CHANGED) { setup.commit(other) }
        assertTrue((vaultOnly.writes + other.writes).isEmpty())
        assertFalse(setup.hasSentWrite)
    }

    @Test
    fun `setup retries after a lost response without a second write`() = vaultTest {
        val store = emptyStore()
        val setup = prepareSetup()
        val recoveryKeyText = setup.recoveryKeyText
        store.scriptWrites(WriteBehaviour.APPLY_THEN_FAIL)
        assertFailsWith<FakeStoreException> { setup.commit(store) }

        // The server may hold the first key's wrap. It is retried, never replaced.
        assertStops(Reason.WRITE_ALREADY_SENT) { setup.newRecoveryKey() }
        assertEquals(recoveryKeyText, setup.recoveryKeyText)

        val keys = setup.commit(store)
        assertEquals(1, store.writes.size)
        assertEquals(keys.hex(), unlock(setupPassphrase, vaultUser, store.metadata).unlocked.keys.hex())
    }

    @Test
    fun `setup retries after a refused write with the same wraps`() = vaultTest {
        val store = emptyStore()
        val setup = prepareSetup()
        store.scriptWrites(WriteBehaviour.FAIL)
        assertFailsWith<FakeStoreException> { setup.commit(store) }
        assertEquals(json(), store.metadata)
        setup.commit(store)
        assertEquals(2, store.writes.size)
        assertEquals(store.writes[0], store.writes[1])
    }

    @Test
    fun `setup that does not read back hands out no keys`() = vaultTest {
        val store = emptyStore()
        store.beforeRead { if (it == 2) store.metadata = json() }
        val setup = prepareSetup()
        assertStops(Reason.NOT_PERSISTED) { setup.commit(store) }
        assertEquals(1, store.writes.size)
    }

    @Test
    fun `a new recovery key replaces the one on screen`() = vaultTest {
        val store = emptyStore()
        val setup = prepareSetup()
        val first = setup.recoveryKeyText
        val second = setup.newRecoveryKey()
        assertEquals(second, setup.recoveryKeyText)
        setup.commit(store)
        assertNotNull(store.recover(second).pending)
        assertEquals(RecoveryUnlock.Outcome.WrongKey, store.recover(first))
    }

    @Test
    fun `a recovery key replaced during a commit is not the one written`() = vaultTest {
        val store = emptyStore()
        val setup = prepareSetup()
        store.beforeRead { if (it == 1) setup.newRecoveryKey() }
        assertStops(Reason.DISCARDED) { setup.commit(store) }
        assertTrue(store.writes.isEmpty())
        // The next tap saves the key now on screen.
        val shown = setup.recoveryKeyText
        setup.commit(store)
        assertNotNull(store.recover(shown).pending)
    }

    @Test
    fun `a discarded setup writes nothing and gives no keys`() = vaultTest {
        // Before the commit, while its first read is in flight, and while its write is.
        for (read in 0..2) {
            val store = emptyStore()
            val setup = prepareSetup()
            if (read == 0) setup.discard()
            store.beforeRead { if (it == read) setup.discard() }
            assertStops(Reason.DISCARDED, "read $read") { setup.commit(store) }
            assertEquals(if (read == 2) 1 else 0, store.writes.size, "read $read")
            assertZeroed(setup.built.master)
            assertEquals("", setup.recoveryKeyText)
            assertStops(Reason.DISCARDED) { setup.newRecoveryKey() }
        }
    }

    @Test
    fun `a second tap on save waits for the first and writes nothing more`() = vaultTest {
        val account = webAccount("migrated")
        val setup = prepareSetup()
        val setupStore = emptyStore()
        val kitStore = account.store()
        val kit = RecoveryKit.prepare(account.master(), account.userId, kitStore)
        coroutineScope {
            val keys = List(4) { async(Dispatchers.Default) { setup.commit(setupStore).hex() } }.awaitAll()
            assertEquals(1, keys.toSet().size)
            List(4) { async(Dispatchers.Default) { kit.commit(kitStore) } }.awaitAll()
        }
        assertEquals(1, setupStore.writes.size)
        assertEquals(1, kitStore.writes.size)
    }

    // Migration

    @Test
    fun `migration stops when the account or the vault changed`() = vaultTest {
        val unmigrated = webAccount("unmigrated")
        val ticket = assertNotNull(unmigrated.unlock().unlocked.followUp.migration)

        // Another device migrated first.
        val migrated = webAccount("migrated").store()
        assertEquals(VaultMigration.Outcome.VAULT_ALREADY_PRESENT, vaultMigration.migrate(ticket, migrated))
        // Another account signed in while Argon2id ran.
        val other = FakeAccountStore(otherVaultUser, json())
        assertEquals(VaultMigration.Outcome.ACCOUNT_CHANGED, vaultMigration.migrate(ticket, other))
        assertTrue((migrated.writes + other.writes).isEmpty())

        // The write is accepted and does not read back; then the server refuses it.
        val flaky = unmigrated.store()
        flaky.beforeRead { if (it == 2) flaky.metadata = unmigrated.metadata }
        assertStops(Reason.NOT_PERSISTED) { vaultMigration.migrate(ticket, flaky) }
        val refusing = unmigrated.store()
        refusing.scriptWrites(WriteBehaviour.FAIL)
        assertFailsWith<FakeStoreException> { vaultMigration.migrate(ticket, refusing) }
        assertEquals(unmigrated.metadata, refusing.metadata)

        // The ticket is still good for a retry, and the legacy fields stay.
        assertEquals(VaultMigration.Outcome.MIGRATED, vaultMigration.migrate(ticket, refusing))
        assertEquals(unmigrated.metadata, refusing.metadata.with("vault", null))
        val after = unmigrated.unlock(metadata = refusing.metadata).unlocked
        assertEquals(PassphraseUnlock.Path.VAULT, after.path)
        assertEquals(unmigrated.masterKeyHex, after.keys.hex())
        assertNull(after.followUp.migration)
        assertTrue(after.followUp.offerRecoveryKey)
    }

    @Test
    fun `the key check upgrade stops when the stored check changed`() = vaultTest {
        val v1 = webAccount("unmigrated-v1-key-check")
        val ticket = assertNotNull(v1.unlock().unlocked.followUp.legacyKeyCheckUpgrade)
        val changed = mapOf(
            // A passphrase change on another device retired it. Writing a working one back would
            // let the old passphrase unlock again.
            "retired" to webAccount("rewrapped").metadata,
            "already upgraded" to webProcedure("legacy-key-check-upgrade").after,
            "a version this build does not know" to v1.metadata.with("encryption_key_check_version", jsonValue(3)),
        )
        for ((name, metadata) in changed) {
            val store = FakeAccountStore(v1.userId, metadata)
            assertEquals(LegacyKeyCheckUpgrade.Outcome.KEY_CHECK_CHANGED, LegacyKeyCheckUpgrade.upgrade(ticket, store), name)
            assertTrue(store.writes.isEmpty(), name)
        }
        val other = FakeAccountStore(otherVaultUser, v1.metadata)
        assertEquals(LegacyKeyCheckUpgrade.Outcome.ACCOUNT_CHANGED, LegacyKeyCheckUpgrade.upgrade(ticket, other))
        assertTrue(other.writes.isEmpty())
        assertNull(webAccount("unmigrated").unlock().unlocked.followUp.legacyKeyCheckUpgrade)
    }

    /** Nothing at the call names a passphrase, so none but the unlock's can end up in the vault. */
    @Test
    fun `a migrated vault opens with the passphrase of the unlock, whatever the caller did to its array`() = vaultTest {
        val unmigrated = webAccount("unmigrated")
        val typed = unmigrated.passphrase.toCharArray()
        val unlocked = passphraseUnlock.unlock(typed, unmigrated.account).unlocked
        "another fake passphrase".toCharArray().copyInto(typed, endIndex = minOf(typed.size, 23))
        val store = unmigrated.store()
        assertEquals(VaultMigration.Outcome.MIGRATED, vaultMigration.migrate(assertNotNull(unlocked.followUp.migration), store))
        assertEquals(PassphraseUnlock.Path.VAULT, unmigrated.unlock(metadata = store.metadata).unlocked.path)
        assertWrongPassphrase(unmigrated.unlock(typed.concatToString(), store.metadata))
    }

    @Test
    fun `a wiped ticket writes nothing, also when wiped during the read`() = vaultTest {
        val v1 = webAccount("unmigrated-v1-key-check")
        for (duringRead in listOf(false, true)) {
            val unlocked = v1.unlock().unlocked
            val migration = assertNotNull(unlocked.followUp.migration)
            val upgrade = assertNotNull(unlocked.followUp.legacyKeyCheckUpgrade)
            val store = v1.store()
            if (duringRead) store.beforeRead { unlocked.followUp.wipe() } else unlocked.followUp.wipe()
            assertFailsWith<KeyWipedException> { vaultMigration.migrate(migration, store) }
            assertFailsWith<KeyWipedException> { LegacyKeyCheckUpgrade.upgrade(upgrade, store) }
            assertTrue(store.writes.isEmpty())
            assertZeroed(migration.master)
            assertTrue(migration.passphrase.storage.rawForTesting().all { it == 0.toByte() })
            assertZeroed(upgrade.keys)
            // The unlocked keys are another copy.
            assertEquals(v1.masterKeyHex, unlocked.keys.hex())
        }
    }

    // Recovery kit

    @Test
    fun `a recovery kit refuses before any key is shown`() = vaultTest {
        val migrated = webAccount("migrated")
        suspend fun prepare(store: FakeAccountStore, keys: MasterKey = migrated.master()) = RecoveryKit.prepare(keys, migrated.userId, store)

        val foreign = masterKey(vaultBytes("foreign-master", 64).hex())
        assertStops(Reason.RECOVERY_KEY_EXISTS) { prepare(webAccount("migrated-with-recovery-wrap").store()) }
        assertStops(Reason.KEYS_DO_NOT_VERIFY) { prepare(migrated.store(), foreign) }
        // No vault yet: the migration has not landed.
        assertStops(Reason.NOT_READY) { prepare(webAccount("unmigrated").store()) }
        assertStops(Reason.ACCOUNT_CHANGED) { prepare(migrated.store().also { it.userId = otherVaultUser }) }

        // Locked before the call, and while its read was in flight.
        val keys = migrated.master()
        val store = migrated.store()
        store.beforeRead { keys.wipe() }
        repeat(2) { assertFailsWith<KeyWipedException> { prepare(store, keys) } }
        assertEquals(1, store.readCount)
    }

    @Test
    fun `a recovery kit stops when another device changed the vault`() = vaultTest {
        val first = webProcedure("recovery-kit-first")
        val second = webProcedure("recovery-kit-replace")
        // A key was stored since; and the key to replace was already replaced.
        for ((vector, replace) in listOf(first to false, second to true)) {
            val store = vector.store()
            val kit = RecoveryKit.prepare(vector.master(), vector.userId, store, replace)
            store.metadata = vector.after
            assertStops(Reason.CHANGED_ELSEWHERE) { kit.commit(store) }
            assertTrue(store.writes.isEmpty())
        }
        // Another account signed in.
        val store = first.store()
        val kit = RecoveryKit.prepare(first.master(), first.userId, store)
        store.userId = otherVaultUser
        assertStops(Reason.ACCOUNT_CHANGED) { kit.commit(store) }
        assertTrue(store.writes.isEmpty())
    }

    @Test
    fun `a recovery kit does not wrap a key the stored vault no longer holds`() = vaultTest {
        val migrated = webAccount("migrated")
        val store = migrated.store()
        val kit = RecoveryKit.prepare(migrated.master(), migrated.userId, store)
        // Another device gave the account a new K. The recovery wrap is as it was: none.
        val other = VaultBuilder.keyCheckUnder(masterKey(vaultBytes("foreign-master", 64).hex()), migrated.userId, labelledRandom("other"))
        store.metadata = migrated.metadata.withVaultField("keyCheck", jsonValue(other.keyCheck)).withVaultField("keyCheckIv", jsonValue(other.keyCheckIv))
        assertStops(Reason.CHANGED_ELSEWHERE) { kit.commit(store) }
        assertTrue(store.writes.isEmpty())
    }

    @Test
    fun `a discarded recovery kit writes nothing and wipes only its own keys`() = vaultTest {
        val migrated = webAccount("migrated")
        for (read in listOf(1, 2)) {
            val store = migrated.store()
            val keys = migrated.master()
            val kit = RecoveryKit.prepare(keys, migrated.userId, store)
            // Before the commit, or while its first read is in flight.
            if (read == 1) kit.discard() else store.beforeRead { kit.discard() }
            assertStops(Reason.DISCARDED) { kit.commit(store) }
            assertTrue(store.writes.isEmpty())
            assertZeroed(kit.master)
            assertTrue(kit.recoveryKey.isWiped)
            assertEquals(migrated.masterKeyHex, keys.hex())
        }
    }

    @Test
    fun `a recovery kit retries a lost response without writing, and a refused write by writing`() = vaultTest {
        val migrated = webAccount("migrated")
        for ((behaviour, writes) in listOf(WriteBehaviour.APPLY_THEN_FAIL to 1, WriteBehaviour.FAIL to 2)) {
            val store = migrated.store()
            val kit = RecoveryKit.prepare(migrated.master(), migrated.userId, store)
            store.scriptWrites(behaviour)
            assertFailsWith<FakeStoreException> { kit.commit(store) }
            kit.commit(store)
            assertEquals(writes, store.writes.size)
            assertEquals(1, validVault(store.metadata).recoveryWrap?.recoveryVersion)
            assertNotNull(store.recover(kit.recoveryKeyText).pending)
            assertZeroed(kit.master)
            // The vault's own fields did not move.
            assertEquals(migrated.metadata.vault, store.metadata.vault.with("recoveryWrap", null))
        }
    }

    // Recovery unlock and the new passphrase

    @Test
    fun `a recovery unlock prefers the server's vault and falls back to the cached one`() = vaultTest {
        val first = webProcedure("recovery-kit-first")
        val second = webProcedure("recovery-kit-replace")
        // This device still holds the metadata from before the key was replaced.
        val stale = AccountMetadata(first.userId, first.after)
        val server = FakeAccountStore(second.userId, second.after)
        assertNotNull(server.recover(second.recoveryKeyText, stale).pending)
        assertEquals(RecoveryUnlock.Outcome.WrongKey, server.recover(first.recoveryKeyText, stale))

        // No network: the key the cached vault knows opens it. Nothing is released, because a new
        // passphrase needs the server.
        server.beforeRead { throw FakeStoreException("offline") }
        val pending = server.recover(first.recoveryKeyText, stale).pending
        assertFailsWith<FakeStoreException> { pending.setPassphrase(newPassphrase.toCharArray(), server) }
        assertTrue(server.writes.isEmpty())
    }

    @Test
    fun `a new passphrase keeps the recovery key and shuts out the old passphrase`() = vaultTest {
        val vector = webProcedure("recovery-reset")
        val oldPassphrase = vector.json.text("oldPassphrase")
        val store = vector.store()
        val keys = store.recover(vector.recoveryKeyText).pending.setPassphrase(newPassphrase.toCharArray(), store)

        val legacyFields = setOf("encryption_key_check", "encryption_key_check_iv", "encryption_key_check_version")
        assertEquals(legacyFields + "vault", store.writes.single().keys)
        val before = validVault(vector.before)
        val after = validVault(store.metadata)
        assertEquals(before.wrapVersion + 1, after.wrapVersion)
        assertEquals(before.keyCheckVersion + 1, after.keyCheckVersion)
        assertEquals(before.migratedAt, after.migratedAt)
        assertEquals(before.recoveryWrap, after.recoveryWrap)
        assertNotEquals(before.kekSalt, after.kekSalt)

        assertEquals(keys.hex(), unlock(newPassphrase, vector.userId, store.metadata).unlocked.keys.hex())
        assertWrongPassphrase(unlock(oldPassphrase, vector.userId, store.metadata))
        assertNotNull(store.recover(vector.recoveryKeyText).pending)

        // Why the retired key check travels in the same write: with the old one back and the wrap
        // damaged, the old passphrase unlocks through the legacy fallback.
        val damaged = store.metadata.withVaultField("wrappedKey", jsonValue(flippingBit(after.wrappedKey, 0)))
        assertWrongPassphrase(unlock(oldPassphrase, vector.userId, damaged))
        val notRetired = legacyFields.fold(damaged) { metadata, field -> metadata.with(field, vector.before[field]) }
        assertEquals(PassphraseUnlock.Path.LEGACY_FALLBACK, unlock(oldPassphrase, vector.userId, notRetired).unlocked.path)
    }

    @Test
    fun `a lost response and a retry do not wrap twice`() = vaultTest {
        val vector = webProcedure("recovery-reset")
        val store = vector.store()
        val pending = store.recover(vector.recoveryKeyText).pending
        val base = validVault(vector.before).wrapVersion
        store.scriptWrites(WriteBehaviour.APPLY_THEN_FAIL)
        assertFailsWith<FakeStoreException> { pending.setPassphrase(newPassphrase.toCharArray(), store) }

        // The retry sees its own wrap, finds the passphrase opens it, and sends nothing.
        assertEquals(vector.masterKeyHex, pending.setPassphrase(newPassphrase.toCharArray(), store).hex())
        assertEquals(1, store.writes.size)

        // A different passphrase is a new change, on top of the first.
        pending.setPassphrase("Fake kotlin passphrase 07".toCharArray(), store)
        assertEquals(2, store.writes.size)
        assertEquals(base + 2, validVault(store.metadata).wrapVersion)
        assertWrongPassphrase(unlock(newPassphrase, vector.userId, store.metadata))
        assertNotNull(unlock("Fake kotlin passphrase 07", vector.userId, store.metadata).unlocked)
    }

    @Test
    fun `a closed recovery gives no keys`() = vaultTest {
        val vector = webProcedure("recovery-reset")
        // Before the call, during its first read, during Argon2id, and while the write is in flight.
        for (read in 0..3) {
            val store = vector.store()
            val pending = store.recover(vector.recoveryKeyText).pending
            val at = store.readCount + read
            if (read == 0) pending.discard() else store.beforeRead { if (it == at) pending.discard() }
            assertStops(Reason.DISCARDED, "read $read") { pending.setPassphrase(newPassphrase.toCharArray(), store) }
            assertEquals(if (read == 3) 1 else 0, store.writes.size, "read $read")
            assertZeroed(pending.master)
        }
    }

    // Cancellation and key memory

    @Test
    fun `a cancelled recovery unlock does not go on with the cached vault`() = vaultTest {
        val vector = webProcedure("recovery-reset")
        val store = vector.store()
        var outcome: RecoveryUnlock.Outcome? = null
        coroutineScope {
            launch {
                val job = coroutineContext.job
                store.beforeRead {
                    job.cancel()
                    throw FakeStoreException("closed")
                }
                outcome = store.recover(vector.recoveryKeyText)
            }
        }
        assertNull(outcome)
    }

    @Test
    fun `keys derived for a cancelled caller are closed`() = vaultTest {
        val started = CountDownLatch(1)
        val finish = CountDownLatch(1)
        var closed = false
        coroutineScope {
            val job = launch(Dispatchers.IO) {
                // Typed: a bare call here would be inferred as Unit and drop the result itself.
                val keys: AutoCloseable = deriving {
                    started.countDown()
                    finish.await()
                    AutoCloseable { closed = true }
                }
                error("a cancelled caller received $keys")
            }
            started.await()
            job.cancel(CancellationException("locked"))
            finish.countDown()
            job.cancelAndJoin()
        }
        assertTrue(closed)
    }

    @Test
    fun `closing an unlock wipes the keys and every ticket`() = vaultTest {
        val unlocked = webAccount("unmigrated-v1-key-check").unlock().unlocked
        unlocked.close()
        assertZeroed(unlocked.keys)
        assertZeroed(assertNotNull(unlocked.followUp.migration).master)
        assertZeroed(assertNotNull(unlocked.followUp.legacyKeyCheckUpgrade).keys)
    }

    @Test
    fun `the caller's passphrase is read once and not changed`() = vaultTest {
        // The caller zeroes its array as soon as it likes: here, while the account is being read.
        val account = webAccount("migrated")
        val passphrase = account.passphrase.toCharArray()
        val store = account.store()
        store.beforeRead {
            assertEquals(account.passphrase, passphrase.concatToString())
            passphrase.fill('\u0000')
        }
        val uncached = PassphraseUnlock(KeyDerivation(testEngine))
        assertEquals(account.masterKeyHex, uncached.unlock(passphrase, store).unlocked.keys.hex())
    }

    // Restore paths

    @Test
    fun `restore paths verify against the right key check`() {
        val foreign = masterKey(vaultBytes("foreign-master", 64).hex())
        val vault = StoredKeyCheck.Source.VAULT
        val legacy = StoredKeyCheck.Source.LEGACY
        val expected = listOf(
            Triple("migrated", vault, true),
            Triple("rewrapped", vault, true),
            Triple("damaged-wrap-valid-legacy", vault, true),
            Triple("unmigrated", legacy, true),
            Triple("unmigrated-v1-key-check", legacy, true),
            Triple("malformed-vault-valid-legacy", legacy, true),
            // A version this build does not know, a missing check: refuse.
            Triple("unmigrated-unknown-key-check-version", legacy, false),
            Triple("unmigrated-missing-key-check", legacy, false),
            Triple("unmigrated-empty-key-check-iv", legacy, false),
            // A broken vault beside a retired legacy key check: nothing to verify against.
            Triple("malformed-vault-retired-legacy", legacy, false),
        )
        val master = webAccount("migrated").master()
        for ((name, source, verifies) in expected) {
            val account = webAccount(name)
            val check = StoredKeyCheck.select(account.metadata)
            assertEquals(source, check.source, name)
            assertEquals(verifies, check.verifies(master, account.userId), name)
            assertFalse(check.verifies(foreign, account.userId), name)
            // A v1 key check has no user id in it, so it is the one that verifies under any.
            assertEquals(name == "unmigrated-v1-key-check", check.verifies(master, otherVaultUser), name)
        }
    }
}
