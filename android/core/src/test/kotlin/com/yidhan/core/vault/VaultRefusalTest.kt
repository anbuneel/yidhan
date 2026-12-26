package com.yidhan.core.vault

import com.yidhan.core.crypto.Argon2Exception
import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.KeyCheck
import com.yidhan.core.crypto.KeyCheckFormat
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.PassphraseBytes
import com.yidhan.core.crypto.SecureBytes
import com.yidhan.core.crypto.VaultUnwrapException
import com.yidhan.core.crypto.VaultWrap
import com.yidhan.core.crypto.flippingBit
import com.yidhan.core.crypto.hex
import com.yidhan.core.crypto.masterKey
import com.yidhan.core.crypto.testEngine
import com.yidhan.core.crypto.text
import com.yidhan.core.vault.FakeAccountStore.WriteBehaviour
import com.yidhan.core.vault.VaultProcedureException.Reason
import java.time.Clock
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

/**
 * Where the vault procedures must refuse, or must not write. Each test is a way a plausible
 * build could unlock with the wrong key, lose access to an account, or write over something it
 * cannot read.
 *
 * The accounts come from `web-vectors.json`: metadata the web's own procedures wrote.
 */
class VaultRefusalTest {
    /** A vault this build cannot use, in each of the ways it can be unusable. */
    private val brokenVaults: List<Pair<String, JsonElement>> = listOf(
        "malformed" to json("version" to 1, "wrapVersion" to 1),
        "unsupported" to json("version" to 2, "wrapVersion" to 1, "sealed" to "AAAA"),
        "not-an-object" to jsonValue("vault"),
    )

    private val brokenWraps: List<Pair<String, JsonElement>> = listOf(
        "unsupported" to json("version" to 2, "sealed" to "AAAA"),
        "malformed" to json("version" to 1),
        "not-an-object" to jsonValue("wrap"),
    )

    private val recoveryKeyText = webProcedure("recovery-kit-replace").recoveryKeyText
    private val newPassphrase = "Fake kotlin passphrase 06"

    // Unlocking

    @Test
    fun `a wrong passphrase unlocks nothing`() = vaultTest {
        for (name in listOf("unmigrated", "migrated", "new-account")) {
            val account = webAccount(name)
            val right = account.passphrase
            for (wrong in listOf("$right ", " $right", right.uppercase(), right.dropLast(1), "another fake passphrase")) {
                assertWrongPassphrase(account.unlock(wrong), "$name: $wrong")
            }
            // The right one, so the refusals above are the passphrase's doing.
            assertEquals(account.masterKeyHex, account.unlock().unlocked.keys.hex())
        }
    }

    @Test
    fun `an empty passphrase, or a derivation that failed, is not a wrong passphrase`() = vaultTest {
        val noMemory = PassphraseUnlock(KeyDerivation { _, _, _, _ -> throw IllegalStateException("no memory") })
        for (name in listOf("unmigrated", "migrated")) {
            val account = webAccount(name)
            assertEquals(Argon2Exception.Reason.EMPTY_PASSPHRASE, assertFailsWith<Argon2Exception> { account.unlock("") }.reason)
            val failed = assertFailsWith<Argon2Exception> { noMemory.unlock(account.passphrase.toCharArray(), account.account) }
            assertEquals(Argon2Exception.Reason.DERIVATION_FAILED, failed.reason)
        }
    }

    @Test
    fun `keyCheckVersion is a counter, not the format`() = vaultTest {
        // 1 on a first vault. Reading it as format v1 would fail every first vault.
        val migrated = webAccount("migrated")
        val vault = validVault(migrated.metadata)
        assertEquals(1, vault.keyCheckVersion)
        assertFalse(KeyCheck.verify(migrated.master(), vault.keyCheck, vault.keyCheckIv, migrated.userId, KeyCheckFormat.V1))
        for (counter in listOf(1, 2, 3, 7, 1_000_000)) {
            val metadata = migrated.metadata.withVaultField("keyCheckVersion", jsonValue(counter))
            assertEquals(PassphraseUnlock.Path.VAULT, migrated.unlock(metadata = metadata).unlocked.path, "$counter")
        }
        val rewrapped = webAccount("rewrapped")
        assertEquals(2, validVault(rewrapped.metadata).keyCheckVersion)
        assertEquals(PassphraseUnlock.Path.VAULT, rewrapped.unlock().unlocked.path)
    }

    @Test
    fun `an unknown legacy key check version refuses to unlock`() = vaultTest {
        val unmigrated = webAccount("unmigrated")
        for (stored in listOf<Any>(3, 0, "3", "v2", " 2", true, 1.5, listOf(2))) {
            val metadata = unmigrated.metadata.with("encryption_key_check_version", jsonValue(stored))
            assertCannotUnlock(PassphraseUnlockException.Reason.UNSUPPORTED_KEY_CHECK_FORMAT, "$stored") { unmigrated.unlock(metadata = metadata) }
        }
        // With a broken vault beside it, the legacy path is still the only path.
        val broken = webAccount("malformed-vault-unknown-key-check-version")
        assertCannotUnlock(PassphraseUnlockException.Reason.UNSUPPORTED_KEY_CHECK_FORMAT) { broken.unlock(unmigrated.passphrase) }

        // A vault that opens does not need the legacy fields. One that does not open gets
        // "wrong passphrase", and no key.
        val migrated = webAccount("migrated-unknown-key-check-version")
        assertEquals(PassphraseUnlock.Path.VAULT, migrated.unlock().unlocked.path)
        assertWrongPassphrase(migrated.unlock("fake vault passphrase 02"))
    }

    @Test
    fun `a missing legacy key check refuses to unlock`() = vaultTest {
        val unmigrated = webAccount("unmigrated")
        val broken = listOf(
            "encryption_key_check" to null,
            "encryption_key_check" to jsonValue(""),
            "encryption_key_check" to jsonValue(null),
            "encryption_key_check" to jsonValue(5),
            "encryption_key_check_iv" to null,
            "encryption_key_check_iv" to jsonValue(""),
        )
        for ((field, value) in broken) {
            assertCannotUnlock(PassphraseUnlockException.Reason.INCOMPLETE_KEY_CHECK, "$field $value") {
                unmigrated.unlock(metadata = unmigrated.metadata.with(field, value))
            }
        }
    }

    @Test
    fun `a broken vault with a valid legacy key check unlocks and is not replaced`() = vaultTest {
        val master = webAccount("unmigrated").masterKeyHex
        for (name in listOf("malformed-vault-valid-legacy", "unsupported-vault-valid-legacy", "non-object-vault-valid-legacy")) {
            val unlocked = webAccount(name).unlock().unlocked
            assertEquals(master, unlocked.keys.hex(), name)
            assertEquals(PassphraseUnlock.Path.LEGACY, unlocked.path, name)
            // Permission to unlock is not permission to migrate: no ticket, so nothing can write
            // a vault over the one that is there.
            assertNull(unlocked.followUp.migration, name)
            assertFalse(unlocked.followUp.offerRecoveryKey, name)
        }

        // A well-formed vault whose wrap does not open: the legacy fallback.
        val damaged = webAccount("damaged-wrap-valid-legacy")
        val unlocked = damaged.unlock().unlocked
        assertEquals(master, unlocked.keys.hex())
        assertEquals(PassphraseUnlock.Path.LEGACY_FALLBACK, unlocked.path)
        assertNull(unlocked.followUp.migration)
        assertFalse(unlocked.followUp.offerRecoveryKey)
        assertWrongPassphrase(damaged.unlock("fake vault passphrase 02"))
    }

    @Test
    fun `a broken vault with a retired legacy key check unlocks nothing`() = vaultTest {
        // After a passphrase change neither the old passphrase nor the new one gets through the
        // legacy path.
        for (name in listOf("damaged-wrap-retired-legacy", "malformed-vault-retired-legacy", "new-account-malformed-vault")) {
            val account = webAccount(name)
            for (attempt in account.attempts) assertWrongPassphrase(account.unlock(attempt.text("passphrase")), name)
        }
    }

    @Test
    fun `an account with no salt unlocks nothing and writes nothing`() = vaultTest {
        val migrated = webAccount("migrated")
        val notSetUp = listOf(
            json(),
            json("encryption_salt" to null),
            json("encryption_salt" to ""),
            json("some_future_field" to true),
            migrated.metadata.with("encryption_salt", null),
        )
        for (metadata in notSetUp) {
            val store = FakeAccountStore(migrated.userId, metadata)
            assertCannotUnlock(PassphraseUnlockException.Reason.NOT_SET_UP) { passphraseUnlock.unlock(migrated.passphrase.toCharArray(), store) }
            assertTrue(store.writes.isEmpty())
        }
        for (salt in listOf<Any>("not base64!", 7, true, json())) {
            assertCannotUnlock(PassphraseUnlockException.Reason.INVALID_SALT, "$salt") {
                migrated.unlock(metadata = migrated.metadata.with("encryption_salt", jsonValue(salt)))
            }
        }
        // A salt of the wrong length cannot run the legacy derivation.
        val short = webAccount("unmigrated").metadata.with("encryption_salt", jsonValue(Base64.encode(ByteArray(15) { 1 })))
        assertCannotUnlock(PassphraseUnlockException.Reason.INVALID_SALT) { migrated.unlock(metadata = short) }
    }

    @Test
    fun `a vault does not unlock under another user, and the id's letter case does not matter`() = vaultTest {
        for (name in listOf("migrated", "unmigrated", "new-account", "rewrapped")) {
            val account = webAccount(name)
            assertWrongPassphrase(unlock(account.passphrase, otherVaultUser, account.metadata), name)
            val upper = assertNotNull(LowercaseUuid.parse(account.userId.value.uppercase()))
            assertEquals(account.masterKeyHex, unlock(account.passphrase, upper, account.metadata).unlocked.keys.hex(), name)
        }
    }

    // Never written over

    @Test
    fun `an unsupported or malformed vault is never written over`() = vaultTest {
        val unmigrated = webAccount("unmigrated")
        val v1 = webAccount("unmigrated-v1-key-check")
        val withRecovery = webAccount("migrated-with-recovery-wrap")
        val userId = unmigrated.userId

        // Tickets and prepared procedures from accounts in good order. Each is then pointed at a
        // server that holds a broken vault.
        val ticket = assertNotNull(unmigrated.unlock().unlocked.followUp.migration)
        val upgrade = assertNotNull(v1.unlock().unlocked.followUp.legacyKeyCheckUpgrade)
        val setup = AccountSetup.prepare("fake setup passphrase 04".toCharArray(), userId, vaultDerivation)

        for ((name, broken) in brokenVaults) {
            val metadata = unmigrated.metadata.with("vault", broken)
            val migrating = FakeAccountStore(userId, metadata)
            val outcome = vaultMigration.migrate(ticket, migrating)
            assertEquals(VaultMigration.Outcome.VAULT_ALREADY_PRESENT, outcome, name)
            assertTrue(migrating.writes.isEmpty(), "$name: migration")
            // An unlock of that account gives no ticket in the first place.
            assertNull(unmigrated.unlock(metadata = metadata).unlocked.followUp.migration, name)

            // Setup: no salt, so the web would go ahead and write a vault over this one.
            val settingUp = FakeAccountStore(userId, json("vault" to broken))
            assertStops(Reason.UNREADABLE_STORED_VALUE, name) { setup.commit(settingUp) }
            assertTrue(settingUp.writes.isEmpty(), "$name: setup")

            // A recovery key cannot be made for it, or saved once it broke.
            assertStops(Reason.NOT_READY, name) { RecoveryKit.prepare(unmigrated.master(), userId, migrating) }
            val saving = webAccount("migrated").store()
            val kit = RecoveryKit.prepare(unmigrated.master(), userId, saving)
            saving.metadata = saving.metadata.with("vault", broken)
            assertStops(Reason.NOT_READY, name) { kit.commit(saving) }
            assertTrue(saving.writes.isEmpty(), "$name: recovery kit")

            // A recovery-key unlock from cached metadata, then a new passphrase.
            val resetting = FakeAccountStore(userId, withRecovery.metadata.with("vault", broken))
            val pending = resetting.recover(recoveryKeyText, withRecovery.account).pending
            assertStops(Reason.NOT_READY, name) { pending.setPassphrase(newPassphrase.toCharArray(), resetting) }
            assertTrue(resetting.writes.isEmpty(), "$name: re-wrap")

            // The key-check upgrade writes the three legacy fields and leaves the vault as it was.
            val upgrading = FakeAccountStore(userId, v1.metadata.with("vault", broken))
            assertEquals(LegacyKeyCheckUpgrade.Outcome.UPGRADED, LegacyKeyCheckUpgrade.upgrade(upgrade, upgrading))
            assertFalse("vault" in upgrading.writes.single(), "$name: the upgrade must not carry a vault")
            assertEquals(broken, upgrading.metadata["vault"], "$name: upgrade")
        }
    }

    @Test
    fun `an unsupported or malformed recovery wrap is never written over`() = vaultTest {
        val migrated = webAccount("migrated")
        for ((name, wrap) in brokenWraps) {
            val metadata = migrated.metadata.withVaultField("recoveryWrap", wrap)
            // Asked to replace or not.
            for (replace in listOf(false, true)) {
                val store = FakeAccountStore(migrated.userId, metadata)
                assertStops(Reason.UNREADABLE_STORED_VALUE, name) { RecoveryKit.prepare(migrated.master(), migrated.userId, store, replace) }
            }
            // Prepared while there was no wrap; another device stored this one since.
            val store = migrated.store()
            val kit = RecoveryKit.prepare(migrated.master(), migrated.userId, store)
            store.metadata = metadata
            assertStops(Reason.UNREADABLE_STORED_VALUE, name) { kit.commit(store) }
            assertTrue(store.writes.isEmpty(), name)
            // The unlock never offers to make a key over it either.
            assertFalse(migrated.unlock(metadata = metadata).unlocked.followUp.offerRecoveryKey, name)
        }
    }

    @Test
    fun `a new passphrase carries over a recovery wrap it cannot read`() = vaultTest {
        val account = webAccount("migrated-with-recovery-wrap")
        val store = account.store()
        val pending = store.recover(recoveryKeyText).pending
        val newer = json("version" to 2, "sealed" to "AAAA", "more" to listOf(1, null))
        store.metadata = account.metadata.withVaultField("recoveryWrap", newer)
        pending.setPassphrase(newPassphrase.toCharArray(), store)
        assertEquals(newer, store.writes.single().vault["recoveryWrap"])
        assertEquals(newer, store.metadata.vault["recoveryWrap"])
    }

    @Test
    fun `an unknown field survives every write`() = vaultTest {
        // The bug the plan names: decode the vault into a class, encode it back, write.
        val vector = webProcedure("recovery-reset")
        val unknown = json("deep" to listOf(1, "two", null, true), "number" to kotlinx.serialization.json.Json.parseToJsonElement("1.50"))
        val recoveryWrap = (vector.before.vault["recoveryWrap"] as JsonObject).with("futureHint", jsonValue("kept"))
        val before = vector.before
            .withVaultField("anotherFutureField", unknown)
            .withVaultField("recoveryWrap", recoveryWrap)
            .with("another_future_field", unknown)
        val vault = before.vault
        assertTrue("anotherFutureField" !in validVault(before).jsonFields)

        // A new passphrase: the raw object with the new fields laid over it.
        val resetting = FakeAccountStore(vector.userId, before)
        resetting.recover(vector.recoveryKeyText).pending.setPassphrase(newPassphrase.toCharArray(), resetting)
        val reset = resetting.writes.single().vault
        assertEquals(vault.keys, reset.keys)
        for (field in listOf("futureField", "anotherFutureField", "recoveryWrap", "migratedAt")) assertEquals(vault[field], reset[field], field)
        // Its own number text too: 1.50 is not rewritten as 1.5.
        assertTrue(""""number":1.50""" in reset.toString())

        // A new recovery key replaces `recoveryWrap` and nothing else.
        val saving = FakeAccountStore(vector.userId, before)
        RecoveryKit.prepare(vector.master(), vector.userId, saving, replaceExisting = true).commit(saving)
        val saved = saving.writes.single().vault
        assertEquals(vault.keys, saved.keys)
        assertEquals(vault - "recoveryWrap", saved - "recoveryWrap")
        assertNotEquals(vault["recoveryWrap"], saved["recoveryWrap"])

        for (store in listOf(resetting, saving)) {
            assertEquals(unknown, store.metadata["another_future_field"])
            assertEquals(before["some_future_field"], store.metadata["some_future_field"])
        }
    }

    // Wraps

    @Test
    fun `a recovery wrap does not open as a passphrase wrap, nor the reverse`() {
        val master = masterKey(vaultBytes("wrap-kinds:master", 64).hex())
        // One 32-byte key used both ways, and the same version number, so only the AAD prefix
        // tells the two wraps apart.
        val key = vaultBytes("wrap-kinds:key", 32)
        val recoveryKey = RecoveryKey.owning(key.copyOf())
        val kek = SecureBytes.copying(key)
        val recoveryWrap = RecoveryWrap.wrap(master, recoveryKey, vaultUser, 1, Clock.systemUTC(), VaultRandom.SYSTEM)
        val passphraseWrap = VaultWrap.wrap(master, kek, vaultUser, 1)

        // Each opens as what it is.
        assertEquals(master.hex(), RecoveryWrap.unwrap(recoveryWrap, recoveryKey, vaultUser)?.hex())
        assertEquals(master.hex(), VaultWrap.unwrap(passphraseWrap.wrappedKey, passphraseWrap.wrapIv, 1, kek, vaultUser).hex())
        // Neither opens as the other.
        assertFailsWith<VaultUnwrapException> { VaultWrap.unwrap(recoveryWrap.wrappedKey, recoveryWrap.wrapIv, 1, kek, vaultUser) }
        val asRecovery = recoveryWrap.copy(wrappedKey = passphraseWrap.wrappedKey, wrapIv = passphraseWrap.wrapIv)
        assertNull(RecoveryWrap.unwrap(asRecovery, recoveryKey, vaultUser))

        // And a recovery wrap is bound to its user, its version, its key and its bytes.
        assertNull(RecoveryWrap.unwrap(recoveryWrap, recoveryKey, otherVaultUser))
        assertNull(RecoveryWrap.unwrap(recoveryWrap.copy(recoveryVersion = 2), recoveryKey, vaultUser))
        assertNull(RecoveryWrap.unwrap(recoveryWrap, RecoveryKey.owning(vaultBytes("wrap-kinds:other", 32)), vaultUser))
        assertNull(RecoveryWrap.unwrap(recoveryWrap.copy(wrappedKey = flippingBit(recoveryWrap.wrappedKey, 40)), recoveryKey, vaultUser))
    }

    @Test
    fun `a wrap that opens still has to pass the vault key check`() = vaultTest {
        // A recovery wrap from another account's K, placed in this vault under this user's id.
        val migrated = webAccount("migrated")
        val vault = validVault(migrated.metadata)
        val foreign = masterKey(vaultBytes("foreign-master", 64).hex())
        val recoveryKey = RecoveryKey.owning(vaultBytes("foreign-recovery-key", 32))
        val foreignWrap = RecoveryWrap.wrap(foreign, recoveryKey, migrated.userId, 1, Clock.systemUTC(), VaultRandom.SYSTEM)
        assertNotNull(RecoveryWrap.unwrap(foreignWrap, recoveryKey, migrated.userId))
        assertNull(VaultBuilder.openVault(recoveryKey, vault.copy(recoveryWrap = foreignWrap), migrated.userId))
        val planted = FakeAccountStore(migrated.userId, migrated.metadata.withVaultField("recoveryWrap", foreignWrap.toJson()))
        assertEquals(RecoveryUnlock.Outcome.WrongKey, planted.recover(recoveryKey.text))

        // The passphrase opens the wrap; the key check beside it was made under another key. The
        // vault path hands out nothing, and the legacy fields still verify.
        val check = KeyCheck.create(foreign, migrated.userId)
        fun JsonObject.withForeignCheck() = withVaultField("keyCheck", jsonValue(check.keyCheck)).withVaultField("keyCheckIv", jsonValue(check.keyCheckIv))
        val viaLegacy = migrated.unlock(metadata = migrated.metadata.withForeignCheck()).unlocked
        assertEquals(PassphraseUnlock.Path.LEGACY_FALLBACK, viaLegacy.path)
        assertEquals(migrated.masterKeyHex, viaLegacy.keys.hex())
        // With the legacy key check retired there is nothing left to verify against.
        val rewrapped = webAccount("rewrapped")
        assertWrongPassphrase(rewrapped.unlock(metadata = rewrapped.metadata.withForeignCheck()))
    }

    // Recovery key unlock

    @Test
    fun `a malformed recovery key is refused before anything is read`() = vaultTest {
        val account = webAccount("migrated-with-recovery-wrap")
        val bare = recoveryKeyText.replace("-", "")
        val malformed = listOf(
            "",
            bare.dropLast(1),
            bare + "A",
            recoveryKeyText.dropLast(5),
            "9" + bare.drop(1),
            "!" + bare.drop(1),
            // The last character's spare bits are set.
            bare.dropLast(1) + "B",
            bare.dropLast(1) + "8",
            // En dashes.
            recoveryKeyText.replace("-", "\u2013"),
        )
        for (text in malformed) {
            val store = account.store()
            assertEquals(RecoveryUnlock.Outcome.InvalidKey, store.recover(text), text)
            assertEquals(0, store.readCount, text)
        }

        // One wrong letter inside the alphabet is a well-formed key for some other vault.
        val store = account.store()
        val oneWrong = recoveryKeyText.replaceRange(3, 4, if (recoveryKeyText[3] == 'A') "C" else "A")
        assertEquals(RecoveryUnlock.Outcome.WrongKey, store.recover(oneWrong))
        // The key that was replaced no longer opens the vault.
        val replaced = webProcedure("recovery-reset").json.text("replacedRecoveryKeyText")
        assertEquals(RecoveryUnlock.Outcome.WrongKey, store.recover(replaced))
        assertNotNull(store.recover(recoveryKeyText).pending)
        assertTrue(store.writes.isEmpty())
    }

    @Test
    fun `a recovery key opens nothing without a recovery wrap, a salt or the same account`() = vaultTest {
        val unavailable = listOf(
            "migrated", "unmigrated", "migrated-unsupported-recovery-wrap", "migrated-malformed-recovery-wrap",
            "malformed-vault-valid-legacy", "no-salt",
        )
        for (name in unavailable) assertEquals(RecoveryUnlock.Outcome.Unavailable, webAccount(name).store().recover(recoveryKeyText), name)

        val account = webAccount("migrated-with-recovery-wrap")
        val store = account.store()
        store.userId = otherVaultUser
        assertStops(Reason.ACCOUNT_CHANGED) { store.recover(recoveryKeyText, account.account) }
    }

    @Test
    fun `a recovery unlock releases no keys until the new wrap is stored`() = vaultTest {
        val vector = webProcedure("recovery-reset")
        val store = vector.store()
        val pending = store.recover(vector.recoveryKeyText).pending
        assertTrue(store.writes.isEmpty())

        // A passphrase the policy refuses: no read, no write, no keys.
        val reads = store.readCount
        for (weak in listOf("", "fake pass 1", "abcdefghijkl")) {
            assertFailsWith<PassphrasePolicyException>(weak) { pending.setPassphrase(weak.toCharArray(), store) }
        }
        assertEquals(reads, store.readCount)

        // The server refuses the write: no keys.
        store.scriptWrites(WriteBehaviour.FAIL)
        assertFailsWith<FakeStoreException> { pending.setPassphrase(newPassphrase.toCharArray(), store) }
        assertEquals(vector.before, store.metadata)

        // The write is accepted but does not read back: no keys.
        val readBack = store.readCount + 3
        store.beforeRead { if (it == readBack) store.metadata = vector.before }
        assertStops(Reason.NOT_PERSISTED) { pending.setPassphrase(newPassphrase.toCharArray(), store) }

        // Only a stored, read-back wrap hands the keys over.
        store.beforeRead {}
        assertEquals(vector.masterKeyHex, pending.setPassphrase(newPassphrase.toCharArray(), store).hex())
    }

    @Test
    fun `a new passphrase stops when the account changed elsewhere`() = vaultTest {
        val vector = webProcedure("recovery-reset")
        // What the other device wrote: the web's own new passphrase for the same account.
        val elsewhere = vector.after

        // Changed before this device started, and while Argon2id ran.
        for (read in 1..2) {
            val store = vector.store()
            val pending = store.recover(vector.recoveryKeyText).pending
            val changed = store.readCount + read
            store.beforeRead { if (it == changed) store.metadata = elsewhere }
            assertStops(Reason.CHANGED_ELSEWHERE, "read $read") { pending.setPassphrase(newPassphrase.toCharArray(), store) }
            assertTrue(store.writes.isEmpty())
            assertEquals(elsewhere, store.metadata)
        }

        val store = vector.store()
        val pending = store.recover(vector.recoveryKeyText).pending
        store.userId = otherVaultUser
        assertStops(Reason.ACCOUNT_CHANGED) { pending.setPassphrase(newPassphrase.toCharArray(), store) }
        assertTrue(store.writes.isEmpty())
    }

    // Passphrase policy

    @Test
    fun `setup refuses a weak passphrase`() = vaultTest {
        val emoji = "\uD83D\uDE00"
        val refused = listOf(
            "fake pass 1" to PassphrasePolicy.Violation.TOO_SHORT,
            "abcdefghijkl" to PassphrasePolicy.Violation.TOO_FEW_CHARACTER_CLASSES,
            // 12 code units and one class.
            emoji.repeat(6) to PassphrasePolicy.Violation.TOO_FEW_CHARACTER_CLASSES,
            // 11 code units.
            "aaaaa" + emoji.repeat(3) to PassphrasePolicy.Violation.TOO_SHORT,
        )
        for ((passphrase, violation) in refused) {
            val refusal = assertFailsWith<PassphrasePolicyException>(passphrase) {
                AccountSetup.prepare(passphrase.toCharArray(), vaultUser, vaultDerivation)
            }
            assertEquals(violation, refusal.violation, passphrase)
        }
        // Nine characters, 12 code units: passes, as on the web.
        assertNull(PassphrasePolicy.validate("aaaaaa" + emoji.repeat(3)))
    }

    // Keys that did not verify

    @Test
    fun `keys a wrong passphrase derived are wiped`() = vaultTest {
        for (name in listOf("unmigrated", "migrated", "damaged-wrap-valid-legacy")) {
            // The very arrays the engine returned: the keys own them.
            val derived = mutableListOf<ByteArray>()
            val unlock = PassphraseUnlock(
                KeyDerivation { passphrase, salt, parameters, count -> testEngine.derive(passphrase, salt, parameters, count).also { derived += it } },
            )
            assertWrongPassphrase(unlock.unlock("another fake passphrase".toCharArray(), webAccount(name).account), name)
            assertTrue(derived.isNotEmpty(), name)
            for (key in derived) assertTrue(key.all { it == 0.toByte() }, name)
        }
    }

    @Test
    fun `a key that fails the vault key check is wiped`() {
        val migrated = webAccount("migrated")
        val vault = validVault(migrated.metadata)
        val foreign = masterKey(vaultBytes("foreign-master", 64).hex())
        assertNull(VaultBuilder.verified(foreign, vault, migrated.userId))
        assertTrue(foreign.isWiped)
        val right = migrated.master()
        assertEquals(migrated.masterKeyHex, VaultBuilder.verified(right, vault, migrated.userId)?.hex())
    }

    // The builders' own refusals

    /** Memory that goes bad between a wrap and its reopen check stands in for a wrap that is wrong. */
    @Test
    fun `a wrap that does not open again to the same key is never returned`() {
        val migrated = webAccount("migrated")
        val vault = validVault(migrated.metadata)
        fun ByteArray.flip(index: Int) = set(index, (get(index).toInt() xor 1).toByte())

        // The passphrase wrap. The third draw is the key check's IV, after the wrap is sealed.
        for (broken in listOf("nothing", "the KEK", "the HMAC half of K")) {
            lateinit var kek: ByteArray
            val master = migrated.master()
            val builder = VaultBuilder(KeyDerivation { passphrase, salt, parameters, count -> testEngine.derive(passphrase, salt, parameters, count).also { kek = it } })
            var draw = 0
            val random = VaultRandom { count ->
                if (++draw == 3) when (broken) {
                    "the KEK" -> kek.flip(0)
                    "the HMAC half of K" -> master.rawForTesting().flip(40)
                }
                vaultBytes("reopen:$draw", count)
            }
            fun build() {
                PassphraseBytes(newPassphrase).use { builder.rewrappedVault(it, master, vault, storedSalt(migrated.metadata), migrated.userId, random) }
            }
            if (broken == "nothing") build() else assertStops(Reason.SELF_CHECK_FAILED, broken) { build() }
            assertTrue(draw >= 3, broken)
        }

        // The recovery wrap. It reads the clock last.
        for (broken in listOf("nothing", "the recovery key", "the HMAC half of K")) {
            val master = migrated.master()
            val recoveryKey = RecoveryKey.owning(vaultBytes("reopen-key", RecoveryKey.BYTES))
            val clock = object : Clock() {
                override fun getZone() = ZoneOffset.UTC
                override fun withZone(zone: ZoneId?) = this
                override fun instant(): Instant {
                    when (broken) {
                        "the recovery key" -> recoveryKey.withBytes { it.flip(0) }
                        "the HMAC half of K" -> master.rawForTesting().flip(40)
                    }
                    return Instant.EPOCH
                }
            }
            fun wrap() {
                RecoveryWrap.wrapChecked(master, recoveryKey, migrated.userId, 1, clock, labelledRandom("reopen"))
            }
            if (broken == "nothing") wrap() else assertStops(Reason.SELF_CHECK_FAILED, broken) { wrap() }
        }
    }

    @Test
    fun `stored wraps, salts and metadata are not printed`() {
        val account = RecoveryVector.account
        val vault = validVault(account.metadata)
        val printed = listOf(
            account.account, vault, VaultMetadata.read(account.metadata["vault"]), vault.recoveryWrap,
            RecoveryWrapMetadata.read(account.metadata.vault["recoveryWrap"]), legacyCheck(account.metadata),
        ).joinToString()
        val stored = listOf(vault.kekSalt, vault.wrappedKey, vault.wrapIv, vault.keyCheck, vault.keyCheckIv, account.metadata.text("encryption_salt")) +
            checkNotNull(vault.recoveryWrap).let { listOf(it.wrappedKey, it.wrapIv) }
        for (value in stored) assertFalse(value in printed, printed)
    }

    @Test
    fun `no vault is built for a key that is not the account's`() {
        val migrated = webAccount("migrated")
        val vault = validVault(migrated.metadata)
        val salt = storedSalt(migrated.metadata)
        val builder = VaultBuilder(vaultDerivation)
        PassphraseBytes(newPassphrase).use { passphrase ->
            for (wrong in listOf(vaultBytes("foreign-master", 64), ByteArray(64)).map { masterKey(it.hex()) }) {
                assertStops(Reason.KEYS_DO_NOT_VERIFY) {
                    builder.migratedVault(passphrase, wrong, salt, migrated.userId, legacyCheck(migrated.metadata), Clock.systemUTC(), VaultRandom.SYSTEM)
                }
                assertStops(Reason.KEYS_DO_NOT_VERIFY) { builder.rewrappedVault(passphrase, wrong, vault, salt, migrated.userId, VaultRandom.SYSTEM) }
            }
            // The right key under another user's id does not verify either.
            assertStops(Reason.KEYS_DO_NOT_VERIFY) {
                builder.rewrappedVault(passphrase, migrated.master(), vault, salt, otherVaultUser, VaultRandom.SYSTEM)
            }
        }
    }

    @Test
    fun `the KEK salt is never the legacy salt or the current one`() {
        val migrated = webAccount("migrated")
        val vault = validVault(migrated.metadata)
        val legacySalt = storedSalt(migrated.metadata)
        val current = checkNotNull(Base64.decode(vault.kekSalt))
        val fresh = vaultBytes("fresh-kek-salt", 16)
        fun random(vararg chunks: ByteArray) = FixedRandom(ArrayDeque(chunks.map { it.copyOf() }))
        val iv = ByteArray(12) { 7 }
        val builder = VaultBuilder(vaultDerivation)
        PassphraseBytes(newPassphrase).use { passphrase ->
            val rewrapping = random(legacySalt, current, legacySalt, fresh, iv, iv, ByteArray(32), iv)
            val rewrapped = builder.rewrappedVault(passphrase, migrated.master(), vault, legacySalt, migrated.userId, rewrapping)
            assertEquals(Base64.encode(fresh), rewrapped.vault.kekSalt)
            assertEquals(0, rewrapping.remaining)

            val migrating = random(legacySalt, fresh, iv, iv)
            val first = builder.migratedVault(
                passphrase, migrated.master(), legacySalt, migrated.userId, legacyCheck(migrated.metadata), Clock.systemUTC(), migrating,
            )
            assertEquals(Base64.encode(fresh), first.kekSalt)
            assertEquals(0, migrating.remaining)
        }
    }
}
