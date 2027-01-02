package com.yidhan.core.vault

import com.yidhan.core.crypto.AesGcm
import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.KeyCheck
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.PassphraseBytes
import com.yidhan.core.crypto.hex
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.unhex
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject

/**
 * The vault part of `kotlin-vectors.json`: accounts the Kotlin procedures built, for the web to
 * unlock. Each is made by running the real procedure against the fake store, with fixed fake
 * bytes and a fixed clock.
 *
 * The recovery key text, passphrase policy and metadata classes use the web file's inputs and
 * record what Kotlin answers.
 */
fun kotlinVaultVectors(): JsonObject = runBlocking {
    val passphrase = "fake kotlin vault passphrase 01"
    val accounts = mutableListOf<JsonObject>()

    // An account that has never migrated, as the web's first setup left it.
    val salt = vaultBytes("legacy-salt", 16)
    val master = PassphraseBytes(passphrase).use { vaultDerivation.legacyMasterKey(it, salt) }
    val check = master.withEncryptionKey { KeyCheck.create(it, vaultUser, vaultBytes("legacy-key-check-iv", 12)) }
    val store = FakeAccountStore(
        vaultUser,
        JsonObject(
            LegacyKeyCheckFields(check).jsonFields +
                json("encryption_salt" to Base64.encode(salt), "encryption_version" to 1, "some_future_field" to json("kept" to true)),
        ),
    )

    // Migrated by Kotlin.
    val migration = VaultMigration(vaultDerivation, fixedClock("2026-12-25T08:09:10.011Z"), labelledRandom("migration"))
    val ticket = assertNotNull(unlock(passphrase, vaultUser, store.metadata).unlocked.followUp.migration)
    assertEquals(VaultMigration.Outcome.MIGRATED, migration.migrate(ticket, store))
    accounts += account("migrated", store, passphrase, master)

    // A first recovery key, then a second in its place.
    val first = RecoveryKit.prepare(master, vaultUser, store, false, fixedClock("2026-12-25T08:10:00Z"), labelledRandom("first-kit"))
    first.commit(store)
    accounts += account("with-recovery-key", store, passphrase, master, "recoveryKeyText" to first.recoveryKeyText)
    val second = RecoveryKit.prepare(master, vaultUser, store, true, fixedClock("2026-12-25T08:11:00.500Z"), labelledRandom("second-kit"))
    second.commit(store)
    val keys = arrayOf("recoveryKeyText" to second.recoveryKeyText, "replacedRecoveryKeyText" to first.recoveryKeyText)
    accounts += account("recovery-key-replaced", store, passphrase, master, *keys)

    // The passphrase is forgotten: the recovery key opens the vault and a new one is set.
    val newPassphrase = "Fake kotlin vault passphrase 02"
    val recovery = RecoveryUnlock(vaultDerivation, labelledRandom("rewrap"))
    val cached = AccountMetadata(vaultUser, store.metadata)
    recovery.unlock(second.recoveryKeyText, cached, store).pending.setPassphrase(newPassphrase.toCharArray(), store)
    accounts += account("rewrapped", store, newPassphrase, master, *keys, "oldPassphrase" to passphrase)

    // A v1 legacy key check, upgraded by Kotlin. The web writes its own upgrade when it meets a
    // v1 check, so a web unlock that writes nothing has read this one as v2.
    val v1Iv = vaultBytes("v1-key-check-iv", 12)
    val v1Check = master.withEncryptionKey { AesGcm.seal("yidhan-key-check-v1".encodeToByteArray(), it, v1Iv, ByteArray(0)) }
    val v1Store = FakeAccountStore(
        vaultUser,
        json(
            "encryption_salt" to Base64.encode(salt),
            "encryption_key_check" to Base64.encode(v1Check),
            "encryption_key_check_iv" to Base64.encode(v1Iv),
        ),
    )
    val upgrade = assertNotNull(unlock(passphrase, vaultUser, v1Store.metadata).unlocked.followUp.legacyKeyCheckUpgrade)
    assertEquals(LegacyKeyCheckUpgrade.Outcome.UPGRADED, LegacyKeyCheckUpgrade.upgrade(upgrade, v1Store, labelledRandom("key-check-upgrade")))
    accounts += account("legacy-key-check-upgraded", v1Store, passphrase, master)

    // A new account.
    val setupPassphrase = "fake kotlin setup passphrase 03"
    val newStore = FakeAccountStore(otherVaultUser, json())
    val setup = AccountSetup.prepare(
        setupPassphrase.toCharArray(), otherVaultUser, vaultDerivation, fixedClock("2026-12-25T09:00:00.007Z"), labelledRandom("setup"),
    )
    val setupRecoveryKey = setup.recoveryKeyText
    val newKeys = setup.commit(newStore)
    accounts += account("new-account", newStore, setupPassphrase, newKeys, "recoveryKeyText" to setupRecoveryKey)

    // And one set up with the suggested words, so with no recovery key.
    val words = "abstract-close-figure-lens-possible-spin"
    val wordsStore = FakeAccountStore(otherVaultUser, json())
    val wordsSetup = AccountSetup.prepare(
        words.toCharArray(), otherVaultUser, vaultDerivation, fixedClock("2027-01-01T09:00:00.007Z"), labelledRandom("setup-words"), suggested = true,
    )
    accounts += account("new-account-without-recovery-key", wordsStore, words, wordsSetup.commit(wordsStore))

    val web = Fixtures.web
    val classes = web.obj("vault").obj("metadataClasses")
    json(
        "accounts" to accounts,
        "recoveryKeyText" to json(
            "format" to web.obj("recoveryKeyText").list("format").map {
                it.with("text", jsonValue(RecoveryKey.owning(unhex(it.text("bytesHex"))).text))
            },
            "parse" to web.obj("recoveryKeyText").list("parse").map { vector ->
                vector.with("bytesHex", jsonValue(RecoveryKey.parse(vector.text("input"))?.withBytes { it.hex() }))
            },
        ),
        "passphrasePolicy" to json(
            "minimumLength" to PassphrasePolicy.MINIMUM_LENGTH,
            "cases" to web.obj("passphrasePolicy").list("cases").map { vector ->
                val text = vector.text("passphrase")
                val strength = PassphrasePolicy.strengthOf(text)?.let { json("label" to it.label, "score" to it.score) }
                vector.with("utf16Length", jsonValue(text.length))
                    .with("strength", jsonValue(strength))
                    .with("error", jsonValue(PassphrasePolicy.validate(text)?.message))
            },
        ),
        "metadataClasses" to json(
            "vault" to classes.list("vault").map { it.answered(VaultMetadata.read(it["raw"]).statusName) },
            "recoveryWrap" to classes.list("recoveryWrap").map { it.answered(RecoveryWrapMetadata.read(it["raw"]).statusName) },
        ),
    )
}

/** The web's input with Kotlin's answer, and none of the web's. An absent field has no `raw`. */
private fun JsonObject.answered(status: String) =
    JsonObject(filterKeys { it in setOf("name", "present", "raw") } + ("status" to jsonValue(status)))

/** One account as the store now holds it, with what Kotlin's own unlock makes of it. */
private suspend fun account(
    name: String,
    store: FakeAccountStore,
    passphrase: String,
    master: MasterKey,
    vararg more: Pair<String, String>,
): JsonObject {
    val unlocked = unlock(passphrase, store.userId, store.metadata).unlocked
    assertEquals(master.hex(), unlocked.keys.hex(), name)
    return json(
        "name" to name,
        "userId" to store.userId.value,
        "passphrase" to passphrase,
        *more,
        "masterKeyHex" to master.hex(),
        "metadata" to store.metadata,
        "expect" to json(
            "path" to unlocked.path.name,
            "hasMigration" to (unlocked.followUp.migration != null),
            "offerRecoveryKey" to unlocked.followUp.offerRecoveryKey,
        ),
    )
}
