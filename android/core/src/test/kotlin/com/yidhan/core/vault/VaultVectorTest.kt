package com.yidhan.core.vault

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.flag
import com.yidhan.core.crypto.hex
import com.yidhan.core.crypto.int
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.textOrNull
import com.yidhan.core.crypto.unhex
import com.yidhan.core.crypto.uuid
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * The vault, recovery key and passphrase policy parts of `web-vectors.json` and
 * `swift-vectors.json`.
 *
 * The procedure vectors are the web's own service functions run against a fake account. Each
 * records the random bytes it drew and the exact metadata it wrote. The Kotlin procedure is
 * given the same bytes and must write the same patch.
 */
class VaultVectorTest {
    private val web = Fixtures.web
    private val webVault = web.obj("vault")
    private val swiftVault = Fixtures.swift.obj("vault")

    /** The web keeps these two beside the vault, Swift inside it. */
    private val policies = listOf("web" to web.obj("passphrasePolicy"), "swift" to swiftVault.obj("passphrasePolicy"))
    private val recoveryTexts = listOf("web" to web.obj("recoveryKeyText"), "swift" to swiftVault.obj("recoveryKeyText"))
    private val classes = listOf("web" to webVault.obj("metadataClasses"), "swift" to swiftVault.obj("metadataClasses"))

    @Test
    fun `the files hold every vault part`() {
        val floors = listOf(
            Triple(webVault.list("accounts").size, 25, "web accounts"),
            Triple(webAccounts.sumOf { it.attempts.size }, 35, "web unlock attempts"),
            Triple(webVault.list("procedures").size, 6, "web procedures"),
            Triple(swiftVault.list("accounts").size, 6, "Swift accounts"),
            Triple(classes.minOf { it.second.list("vault").size }, 83, "vault classes"),
            Triple(classes.minOf { it.second.list("recoveryWrap").size }, 33, "recovery wrap classes"),
            Triple(recoveryTexts.minOf { it.second.list("format").size }, 7, "recovery key format"),
            Triple(recoveryTexts.minOf { it.second.list("parse").size }, 48, "recovery key parse"),
            Triple(policies.minOf { it.second.list("cases").size }, 74, "policy cases"),
        )
        for ((count, floor, name) in floors) assertTrue(count >= floor, "$name: $count")
    }

    // Reading the metadata

    /** The stored value, or null when the field was absent. */
    private fun JsonObject.stored(): JsonElement? = if (flag("present")) this["raw"] ?: JsonNull else null

    @Test
    fun `stored vaults classify as on the web and in Swift`() {
        for ((file, vectors) in classes) {
            for (vector in vectors.list("vault")) {
                val name = "$file ${vector.text("name")}"
                val read = VaultMetadata.read(vector.stored())
                assertEquals(vector.text("status"), read.statusName, name)
                val vault = (read as? VaultMetadata.Read.Valid)?.vault ?: continue
                assertEquals(vector.int("wrapVersion"), vault.wrapVersion, name)
                assertEquals(vector.int("keyCheckVersion"), vault.keyCheckVersion, name)
                assertEquals(vector.flag("hasRecoveryWrap"), vault.recoveryWrap != null, name)
            }
            for (vector in vectors.list("recoveryWrap")) {
                val name = "$file ${vector.text("name")}"
                val read = RecoveryWrapMetadata.read(vector.stored())
                assertEquals(vector.text("status"), read.statusName, name)
                val version = vector["recoveryVersion"] as? JsonPrimitive
                if (read is RecoveryWrapMetadata.Read.Valid && version != null) {
                    assertEquals(version.content, read.recoveryWrap.recoveryVersion.toString(), name)
                }
            }
        }
    }

    // Recovery key text

    @Test
    fun `recovery key text formats and parses as on the web and in Swift`() {
        for ((file, vectors) in recoveryTexts) {
            for (vector in vectors.list("format")) {
                assertEquals(vector.text("text"), RecoveryKey.owning(unhex(vector.text("bytesHex"))).text, "$file ${vector.text("name")}")
            }
            for (vector in vectors.list("parse")) {
                val parsed = RecoveryKey.parse(vector.text("input"))
                assertEquals(vector.textOrNull("bytesHex"), parsed?.withBytes { it.hex() }, "$file ${vector.text("name")}")
            }
        }
        assertEquals(RecoveryKey.BYTES, web.obj("recoveryKeyText").int("byteCount"))
    }

    // Passphrase policy

    @Test
    fun `the passphrase policy matches the web and Swift`() {
        for ((file, vectors) in policies) {
            assertEquals(vectors.int("minimumLength"), PassphrasePolicy.MINIMUM_LENGTH)
            for (vector in vectors.list("cases")) {
                val name = "$file ${vector.text("name")}"
                val passphrase = vector.text("passphrase")
                assertEquals(vector.int("utf16Length"), passphrase.length, "$name: the file changed the passphrase")
                val strength = vector["strength"] as? JsonObject
                assertEquals(strength?.text("label"), PassphrasePolicy.strengthOf(passphrase)?.label, name)
                assertEquals(strength?.int("score"), PassphrasePolicy.strengthOf(passphrase)?.score, name)
                // The web's message, word for word.
                assertEquals(vector.textOrNull("error"), PassphrasePolicy.validate(passphrase)?.message, name)
            }
        }
    }

    // Unlock

    /** How the keys were reached, by account. The web does not report this. */
    private val paths = mapOf(
        "unmigrated" to PassphraseUnlock.Path.LEGACY,
        "unmigrated-v1-key-check" to PassphraseUnlock.Path.LEGACY,
        "unmigrated-v1-key-check-version-as-string" to PassphraseUnlock.Path.LEGACY,
        "unmigrated-key-check-version-as-string" to PassphraseUnlock.Path.LEGACY,
        "malformed-vault-valid-legacy" to PassphraseUnlock.Path.LEGACY,
        "unsupported-vault-valid-legacy" to PassphraseUnlock.Path.LEGACY,
        "non-object-vault-valid-legacy" to PassphraseUnlock.Path.LEGACY,
        "damaged-wrap-valid-legacy" to PassphraseUnlock.Path.LEGACY_FALLBACK,
    )

    @Test
    fun `every web unlock attempt ends the same way here, and writes nothing`() = vaultTest {
        for (account in webAccounts) {
            for (attempt in account.attempts) {
                val passphrase = attempt.text("passphrase")
                val label = "${account.name} with $passphrase"
                val store = account.store()
                val result = attempt.text("result")
                try {
                    when (val outcome = passphraseUnlock.unlock(passphrase.toCharArray(), store)) {
                        PassphraseUnlock.WrongPassphrase -> assertEquals("wrong", result, label)
                        is PassphraseUnlock.Unlocked -> {
                            assertEquals("unlocked", result, label)
                            assertEquals(attempt.text("masterKeyHex"), outcome.keys.hex(), label)
                            assertEquals(attempt.flag("hasMigration"), outcome.followUp.migration != null, label)
                            assertEquals(attempt.flag("offerRecoveryKey"), outcome.followUp.offerRecoveryKey, label)
                            assertEquals(paths[account.name] ?: PassphraseUnlock.Path.VAULT, outcome.path, label)
                            // The web's unlock wrote exactly when this one returns an upgrade ticket.
                            assertEquals(attempt.list("writes").isNotEmpty(), outcome.followUp.legacyKeyCheckUpgrade != null, label)
                        }
                    }
                } catch (refusal: PassphraseUnlockException) {
                    when (refusal.reason) {
                        PassphraseUnlockException.Reason.NOT_SET_UP -> assertEquals("not-set-up", result, label)
                        PassphraseUnlockException.Reason.INCOMPLETE_KEY_CHECK -> assertTrue("incomplete" in attempt.text("error"), label)
                        PassphraseUnlockException.Reason.UNSUPPORTED_KEY_CHECK_FORMAT ->
                            assertTrue("unsupported format" in attempt.text("error"), label)
                        PassphraseUnlockException.Reason.INVALID_SALT -> throw refusal
                    }
                }
                assertTrue(store.writes.isEmpty(), label)
                assertEquals(1, store.readCount, label)
            }
        }
    }

    // Procedures, byte for byte

    private fun assertWroteTheWebsPatch(vector: ProcedureVector, store: FakeAccountStore, random: FixedRandom) {
        assertEquals(vector.writes, store.writes)
        assertEquals(vector.after, store.metadata)
        assertEquals(0, random.remaining)
    }

    @Test
    fun `migration writes the web's patch`() = vaultTest {
        val vector = webProcedure("migration")
        val passphrase = vector.json.text("passphrase")
        val store = vector.store()
        val random = vector.random
        val ticket = assertNotNull(unlock(passphrase, vector.userId, vector.before).unlocked.followUp.migration)
        val migration = VaultMigration(vaultDerivation, vector.clock, random)
        assertEquals(VaultMigration.Outcome.MIGRATED, migration.migrate(ticket, passphrase.toCharArray(), store))
        assertWroteTheWebsPatch(vector, store, random)
        // The legacy fields are not touched.
        assertEquals(setOf("vault"), store.writes.single().keys)
    }

    @Test
    fun `the key check upgrade writes the web's patch`() = vaultTest {
        val vector = webProcedure("legacy-key-check-upgrade")
        val passphrase = vector.json.text("passphrase")
        val store = vector.store()
        val random = vector.random
        val ticket = assertNotNull(unlock(passphrase, vector.userId, vector.before).unlocked.followUp.legacyKeyCheckUpgrade)
        assertEquals(LegacyKeyCheckUpgrade.Outcome.UPGRADED, LegacyKeyCheckUpgrade.upgrade(ticket, store, random))
        assertWroteTheWebsPatch(vector, store, random)
        val again = unlock(passphrase, vector.userId, store.metadata).unlocked
        assertEquals(null, again.followUp.legacyKeyCheckUpgrade)
        assertEquals(vector.masterKeyHex, again.keys.hex())
    }

    @Test
    fun `a recovery kit writes the web's patch`() = vaultTest {
        for (name in listOf("recovery-kit-first", "recovery-kit-replace")) {
            val vector = webProcedure(name)
            val store = vector.store()
            val random = vector.random
            val kit = RecoveryKit.prepare(vector.master(), vector.userId, store, vector.json.flag("replace"), vector.clock, random)
            assertEquals(vector.recoveryKeyText, kit.recoveryKeyText)
            assertTrue(store.writes.isEmpty(), "nothing is written until the key is confirmed")
            kit.commit(store)
            assertWroteTheWebsPatch(vector, store, random)
        }
    }

    @Test
    fun `a new passphrase after recovery writes the web's patch`() = vaultTest {
        val vector = webProcedure("recovery-reset")
        val store = vector.store()
        val random = vector.random
        val pending = RecoveryUnlock(vaultDerivation, random).unlock(vector.recoveryKeyText, vector.cached, store).pending
        val keys = pending.setPassphrase(vector.json.text("newPassphrase").toCharArray(), store)
        assertEquals(vector.masterKeyHex, keys.hex())
        assertWroteTheWebsPatch(vector, store, random)
    }

    @Test
    fun `account setup writes the web's patch`() = vaultTest {
        val vector = webProcedure("setup")
        val store = vector.store()
        val random = vector.random
        val setup = AccountSetup.prepare(vector.json.text("passphrase").toCharArray(), vector.userId, vaultDerivation, vector.clock, random)
        assertEquals(vector.recoveryKeyText, setup.recoveryKeyText)
        assertEquals(0, store.readCount)
        assertEquals(vector.masterKeyHex, setup.commit(store).hex())
        assertWroteTheWebsPatch(vector, store, random)
    }

    // Swift

    @Test
    fun `every account Swift built opens here as it does there`() = vaultTest {
        for (entry in swiftVault.list("accounts")) {
            val name = entry.text("name")
            val userId = uuid(entry.text("userId"))
            val metadata = entry.obj("metadata")
            val expect = entry.obj("expect")

            val unlocked = unlock(entry.text("passphrase"), userId, metadata).unlocked
            assertEquals(entry.text("masterKeyHex"), unlocked.keys.hex(), name)
            assertEquals(expect.text("path").lowercase(), unlocked.path.name.replace("_", "").lowercase(), name)
            assertEquals(expect.flag("hasMigration"), unlocked.followUp.migration != null, name)
            assertEquals(expect.flag("hasLegacyKeyCheckUpgrade"), unlocked.followUp.legacyKeyCheckUpgrade != null, name)
            assertEquals(expect.flag("offerRecoveryKey"), unlocked.followUp.offerRecoveryKey, name)
            assertEquals(expect.text("vaultStatus"), VaultMetadata.read(metadata["vault"]).statusName, name)
            val check = StoredKeyCheck.select(metadata)
            assertEquals(expect.text("keyCheckSource"), check.source.name.lowercase(), name)
            assertTrue(check.verifies(unlocked.keys, userId), name)

            assertWrongPassphrase(unlock(entry.text("passphrase") + " ", userId, metadata), name)
            entry["oldPassphrase"]?.let { assertWrongPassphrase(unlock(entry.text("oldPassphrase"), userId, metadata), name) }

            val store = FakeAccountStore(userId, metadata)
            entry["recoveryKeyText"]?.let { assertNotNull(store.recover(entry.text("recoveryKeyText")).pending, name) }
            entry["replacedRecoveryKeyText"]?.let {
                assertEquals(RecoveryUnlock.Outcome.WrongKey, store.recover(entry.text("replacedRecoveryKeyText")), name)
            }
        }
    }
}

/** The status names the web uses. */
val VaultMetadata.Read.statusName: String
    get() = when (this) {
        VaultMetadata.Read.Absent -> "absent"
        is VaultMetadata.Read.Valid -> "valid"
        VaultMetadata.Read.Unsupported -> "unsupported"
        VaultMetadata.Read.Malformed -> "malformed"
    }

val RecoveryWrapMetadata.Read.statusName: String
    get() = when (this) {
        RecoveryWrapMetadata.Read.Absent -> "absent"
        is RecoveryWrapMetadata.Read.Valid -> "valid"
        RecoveryWrapMetadata.Read.Unsupported -> "unsupported"
        RecoveryWrapMetadata.Read.Malformed -> "malformed"
    }
