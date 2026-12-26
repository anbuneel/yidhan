package com.yidhan.supabase

import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.vault.AccountMetadataStore
import com.yidhan.core.vault.AccountSetup
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.RecoveryKit
import com.yidhan.core.vault.RecoveryUnlock
import com.yidhan.core.vault.RecoveryVector
import com.yidhan.core.vault.VaultMigration
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.core.vault.VaultProcedureException.Reason
import com.yidhan.core.vault.vaultDerivation
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.GET_USER
import com.yidhan.supabase.RecordingServer.Companion.PUT_USER
import com.yidhan.supabase.RecordingServer.Companion.SIGN_IN
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/** The store's own rules at the wire, whatever a vault procedure asks of it. */
class MetadataStoreTest {
    private class Setup(val server: RecordingServer, val gateway: SupabaseAuthGateway, val store: AccountMetadataStore)

    private fun storeTest(account: AccountVector, setup: Boolean = false, mayWrite: () -> Boolean = { true }, body: suspend Setup.() -> Unit) =
        runBlocking {
            val server = RecordingServer(account).apply { writesAllowed = true }
            val gateway = server.gateway()
            gateway.signIn(account.name, PASSWORD)
            val store = if (setup) gateway.accountSetupStore(account.userId, mayWrite) else gateway.metadataStore(account.userId, mayWrite)
            Setup(server, gateway, store).body()
        }

    private val Setup.puts get() = server.lines.count { it == PUT_USER }

    private suspend fun Setup.assertRefuses(reason: MetadataStoreRefusal.Reason, patch: JsonObject) {
        assertEquals(reason, assertFailsWith<MetadataStoreRefusal> { store.writeMetadata(patch) }.reason)
        assertEquals(0, puts)
    }

    private suspend fun Setup.assertStops(reason: Reason, patch: JsonObject, writes: Int = 0) {
        assertEquals(reason, assertFailsWith<VaultProcedureException> { store.writeMetadata(patch) }.reason)
        assertEquals(writes, puts)
    }

    private fun patch(field: String, value: String) = JsonObject(mapOf(field to JsonPrimitive(value)))
    private val iv = patch("encryption_key_check_iv", "AAAAAAAAAAAAAAAA")

    private fun vaultPatch(vault: JsonObject) = JsonObject(mapOf("vault" to vault))
    private val goodVault get() = webAccount("migrated").metadata.getValue("vault").jsonObject

    @Test
    fun `a field no vault procedure writes is refused`() = storeTest(webAccount("migrated")) {
        for (field in listOf("encryption_salt", "encryption_version", "email", "some_future_field")) {
            store.readAccount()
            assertRefuses(MetadataStoreRefusal.Reason.FIELD_NOT_WRITABLE, patch(field, "x"))
            assertRefuses(MetadataStoreRefusal.Reason.FIELD_NOT_WRITABLE, JsonObject(iv + patch(field, "x")))
        }
        assertRefuses(MetadataStoreRefusal.Reason.FIELD_NOT_WRITABLE, JsonObject(emptyMap()))
    }

    @Test
    fun `one read allows one write, and none allows none`() = storeTest(webAccount("migrated")) {
        assertRefuses(MetadataStoreRefusal.Reason.NO_READ_BEFORE_WRITE, iv)
        store.readAccount()
        store.writeMetadata(iv)
        assertEquals(MetadataStoreRefusal.Reason.NO_READ_BEFORE_WRITE, assertFailsWith<MetadataStoreRefusal> { store.writeMetadata(iv) }.reason)
        // The body is the patch and nothing else. Read, read again, write, read back.
        assertEquals(listOf(SIGN_IN, GET_USER, GET_USER, PUT_USER, GET_USER), server.lines)
        assertEquals("""{"data":$iv}""", server.requests.single { it.line == PUT_USER }.body)
        assertEquals(JsonObject(webAccount("migrated").metadata + iv), server.account("migrated").metadata)
    }

    @Test
    fun `a field another device changed stops the write, and one the patch leaves alone does not`() = storeTest(webAccount("migrated")) {
        val account = server.account("migrated")
        store.readAccount()
        account.metadata = JsonObject(account.metadata + patch("encryption_key_check_iv", "BBBBBBBBBBBBBBBB"))
        assertStops(Reason.CHANGED_ELSEWHERE, iv)
        store.readAccount()
        account.metadata = JsonObject(account.metadata + patch("display_name", "someone"))
        store.writeMetadata(iv)
        assertEquals(1, puts)
        assertEquals(JsonPrimitive("someone"), account.metadata["display_name"])
    }

    @Test
    fun `a vault or recovery wrap this build cannot read is never written over`() {
        for (name in listOf("unsupported-vault-valid-legacy", "malformed-vault-valid-legacy", "non-object-vault-valid-legacy")) {
            storeTest(webAccount(name)) {
                store.readAccount()
                assertStops(Reason.UNREADABLE_STORED_VALUE, vaultPatch(goodVault))
            }
        }
        for (name in listOf("migrated-unsupported-recovery-wrap", "migrated-malformed-recovery-wrap")) storeTest(webAccount(name)) {
            val stored = webAccount(name).metadata.getValue("vault").jsonObject
            store.readAccount()
            assertStops(Reason.UNREADABLE_STORED_VALUE, vaultPatch(JsonObject(stored - "recoveryWrap")))
            // Carried over as it is, the rest may change.
            store.readAccount()
            store.writeMetadata(vaultPatch(JsonObject(stored + patch("migratedAt", "2026-01-01T00:00:00.000Z"))))
            assertEquals(1, puts)
        }
    }

    @Test
    fun `an unknown vault field is never dropped and an incomplete vault never written`() = storeTest(webAccount("migrated")) {
        val account = server.account("migrated")
        val stored = JsonObject(goodVault + patch("futureField", "keep me"))
        account.metadata = JsonObject(account.metadata + vaultPatch(stored))
        store.readAccount()
        assertRefuses(MetadataStoreRefusal.Reason.UNKNOWN_FIELD_DROPPED, vaultPatch(goodVault))
        store.readAccount()
        assertRefuses(MetadataStoreRefusal.Reason.INCOMPLETE_VAULT, vaultPatch(JsonObject(stored - "wrappedKey")))
        store.readAccount()
        assertRefuses(MetadataStoreRefusal.Reason.INCOMPLETE_VAULT, JsonObject(mapOf("vault" to JsonNull)))
    }

    private fun JsonObject.number(field: String) = getValue(field).jsonPrimitive.int
    private fun JsonObject.adding(field: String, step: Int) = JsonObject(this + (field to JsonPrimitive(number(field) + step)))

    @Test
    fun `a stored recovery wrap is never dropped, changed in place or replaced out of turn`() = storeTest(RecoveryVector.account) {
        val stored = RecoveryVector.account.metadata.getValue("vault").jsonObject
        val wrap = stored.getValue("recoveryWrap").jsonObject
        fun withWrap(wrap: JsonObject) = JsonObject(stored + ("recoveryWrap" to wrap))
        val otherKey = JsonObject(wrap + patch("wrapIv", "AAAAAAAAAAAAAAAA"))
        val refused = mapOf(
            "dropped" to JsonObject(stored - "recoveryWrap"),
            "null" to JsonObject(stored + ("recoveryWrap" to JsonNull)),
            "changed in place" to withWrap(otherKey),
            "a version back" to withWrap(otherKey.adding("recoveryVersion", -1)),
            "two versions on" to withWrap(otherKey.adding("recoveryVersion", 2)),
            "malformed" to withWrap(JsonObject(wrap.adding("recoveryVersion", 1) - "wrappedKey")),
            "unsupported" to withWrap(wrap.adding("recoveryVersion", 1).adding("version", 1)),
        )
        for ((name, vault) in refused) {
            store.readAccount()
            val refusal = assertFailsWith<MetadataStoreRefusal>(name) { store.writeMetadata(vaultPatch(vault)) }
            assertEquals(MetadataStoreRefusal.Reason.RECOVERY_WRAP_LOST, refusal.reason, name)
        }
        assertEquals(0, puts)
        store.readAccount()
        store.writeMetadata(vaultPatch(withWrap(otherKey.adding("recoveryVersion", 1))))
        assertEquals(1, puts)
    }

    @Test
    fun `a first recovery wrap is a valid one at version 1`() = storeTest(webAccount("migrated")) {
        val wrap = RecoveryVector.account.metadata.getValue("vault").jsonObject.getValue("recoveryWrap").jsonObject
        for (bad in listOf(JsonObject(wrap + ("recoveryVersion" to JsonPrimitive(2))), JsonObject(wrap - "wrapIv"))) {
            store.readAccount()
            assertRefuses(MetadataStoreRefusal.Reason.RECOVERY_WRAP_LOST, vaultPatch(JsonObject(goodVault + ("recoveryWrap" to bad))))
        }
        store.readAccount()
        store.writeMetadata(vaultPatch(JsonObject(goodVault + ("recoveryWrap" to JsonObject(wrap + ("recoveryVersion" to JsonPrimitive(1)))))))
        assertEquals(1, puts)
    }

    @Test
    fun `a counter never goes down`() = storeTest(webAccount("rewrapped")) {
        val stored = webAccount("rewrapped").metadata.getValue("vault").jsonObject
        for (counter in listOf("wrapVersion", "keyCheckVersion")) {
            assertEquals(2, stored.number(counter))
            store.readAccount()
            assertRefuses(MetadataStoreRefusal.Reason.COUNTER_LOWERED, vaultPatch(stored.adding(counter, -1)))
        }
        store.readAccount()
        store.writeMetadata(vaultPatch(stored.adding("wrapVersion", 1).adding("keyCheckVersion", 1)))
        assertEquals(1, puts)
    }

    /** The migration and the key-check upgrade go through the same rules in [VaultWriteTest]. */
    @Test
    fun `a first recovery key, a new one and a new passphrase all pass the store's rules`() = storeTest(webAccount("migrated")) {
        val account = webAccount("migrated")
        val stored = { server.account("migrated").metadata.getValue("vault").jsonObject }
        RecoveryKit.prepare(account.master(), account.userId, store).commit(store)
        val second = RecoveryKit.prepare(account.master(), account.userId, store, replaceExisting = true)
        second.commit(store)
        assertEquals(2, stored().getValue("recoveryWrap").jsonObject.number("recoveryVersion"))

        val wrap = stored()["recoveryWrap"]
        val opened = RecoveryUnlock(vaultDerivation).unlock(second.recoveryKeyText, store.readAccount(), store)
        val pending = assertIs<RecoveryUnlock.Outcome.Opened>(opened).pending
        pending.setPassphrase(RecoveryVector.newPassphrase.toCharArray(), store).wipe()
        assertEquals(wrap, stored()["recoveryWrap"])
        assertEquals(listOf(2, 2), listOf("wrapVersion", "keyCheckVersion").map { stored().number(it) })
        assertEquals(3, puts)
    }

    @Test
    fun `a new account's setup passes the store's rules`() = storeTest(webAccount("no-salt"), setup = true) {
        val setup = AccountSetup.prepare(RecoveryVector.newPassphrase.toCharArray(), webAccount("no-salt").userId, vaultDerivation)
        setup.use { it.commit(store).wipe() }
        assertEquals(1, puts)
    }

    @Test
    fun `a write that is not confirmed is never called done or undone`() = storeTest(webAccount("migrated")) {
        store.readAccount()
        server.script(PUT_USER, Scripted.PretendOnly)
        assertStops(Reason.NOT_PERSISTED, iv, writes = 1)
        store.readAccount()
        server.script(PUT_USER, Scripted.LoseTheAnswer)
        assertStops(Reason.NOT_PERSISTED, iv, writes = 2)
        assertEquals(iv["encryption_key_check_iv"], store.readAccount().metadata["encryption_key_check_iv"])
        // The write lands and the read-back fails.
        server.before = { if (it.line == PUT_USER) server.script(GET_USER, Scripted.NoConnection) }
        assertStops(Reason.NOT_PERSISTED, iv, writes = 3)
        server.before = {}
        // The server refuses it: that is an answer.
        store.readAccount()
        server.script(PUT_USER, Scripted.Reply(422, "validation_failed", "server detail"))
        val refused = assertFailsWith<AuthGatewayException> { store.writeMetadata(iv) }
        assertEquals(AuthGatewayException.Reason.SERVER, refused.reason)
        assertEquals("", refused.serverMessage)
    }

    @Test
    fun `no write goes out once the session says stop, or for another account`() {
        storeTest(webAccount("migrated"), mayWrite = { false }) {
            store.readAccount()
            assertStops(Reason.DISCARDED, iv)
        }
        storeTest(webAccount("migrated")) {
            val elsewhere = gateway.metadataStore(webAccount("migrated-other-user").userId) { true }
            assertEquals(Reason.ACCOUNT_CHANGED, assertFailsWith<VaultProcedureException> { elsewhere.readAccount() }.reason)
        }
    }

    @Test
    fun `setup writes only into an account that was never set up`() {
        val fields = JsonObject(patch("encryption_salt", "AAAAAAAAAAAAAAAAAAAAAA==") + mapOf("encryption_version" to JsonPrimitive(1)))
        storeTest(webAccount("no-salt"), setup = true) {
            store.readAccount()
            store.writeMetadata(fields)
            assertEquals(1, puts)
        }
        for (name in listOf("no-salt-with-vault", "unmigrated", "migrated")) storeTest(webAccount(name), setup = true) {
            store.readAccount()
            assertStops(Reason.ALREADY_SET_UP, fields)
        }
    }

    @Test
    fun `the real migration writes once, and the account then opens from its vault`() = storeTest(webAccount("unmigrated")) {
        val account = webAccount("unmigrated")
        val unlock = PassphraseUnlock(vaultDerivation)
        val before = assertIs<PassphraseUnlock.Unlocked>(unlock.unlock(account.passphrase.toCharArray(), store))
        VaultMigration(vaultDerivation).migrate(assertNotNull(before.followUp.migration), store)
        assertEquals(1, puts)
        val after = assertIs<PassphraseUnlock.Unlocked>(unlock.unlock(account.passphrase.toCharArray(), store))
        assertEquals(PassphraseUnlock.Path.VAULT, after.path)
        assertTrue(after.keys.sameKeyAs(before.keys))
        before.close()
        after.close()
    }

    @Test
    fun `stored equality takes a number by value and text by its characters`() {
        fun equal(a: String, b: String) = SupabaseMetadataStore.storedEqual(Json.parseToJsonElement(a), Json.parseToJsonElement(b))
        for ((a, b) in listOf("1" to "1.0", "null" to "null", """{"a":[1,"x"]}""" to """{"a":[1.0,"x"]}""")) assertTrue(equal(a, b), "$a $b")
        for ((a, b) in listOf(
            "1" to "\"1\"", "1" to "true", "\"\u00e9\"" to "\"e\u0301\"", "null" to "\"null\"", "[1]" to "[1,2]",
            """{"a":null}""" to "{}", "0" to "null",
        )) assertFalse(equal(a, b), "$a $b")
        assertTrue(SupabaseMetadataStore.storedEqual(null, null))
        assertFalse(SupabaseMetadataStore.storedEqual(null, JsonNull))
    }
}
