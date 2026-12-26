package com.yidhan.supabase

import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.vault.AccountMetadataStore
import com.yidhan.core.vault.AccountSetup
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.MovedMarker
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
import com.yidhan.supabase.RecordingServer.Companion.VAULTS
import com.yidhan.supabase.RecordingServer.Companion.WRITE_VAULT
import com.yidhan.supabase.RecordingServer.Companion.readVault
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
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

    private val Setup.puts get() = server.requests.count { it.isVaultWrite }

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
        // The answer to the write is the row, so nothing is read again. The body is the whole row with the
        // patch over it, and the next revision. The address names the revision that was read.
        val account = webAccount("migrated")
        val write = "PATCH /rest/v1/account_vaults?user_id=eq.${account.userId}&revision=eq.1&select=user_id,data,revision"
        assertEquals(listOf(SIGN_IN, readVault(account), write), server.lines)
        assertEquals("""{"data":${JsonObject(account.metadata + iv)},"revision":2}""", server.requests.last().body)
        assertEquals(JsonObject(account.metadata + iv), server.account("migrated").vault)
    }

    @Test
    fun `any write by another device since the read stops this one, and stays`() = storeTest(webAccount("migrated")) {
        val account = server.account("migrated")
        for ((number, change) in listOf(patch("encryption_key_check_iv", "BBBBBBBBBBBBBBBB"), patch("some_future_field", "x")).withIndex()) {
            store.readAccount()
            val theirs = JsonObject(checkNotNull(account.vault) + change)
            account.vault = theirs
            assertStops(Reason.CHANGED_ELSEWHERE, iv, writes = number + 1)
            assertEquals(theirs, account.vault)
        }
        // From a new read it goes, and keeps what this build does not know.
        store.readAccount()
        store.writeMetadata(iv)
        assertEquals(JsonPrimitive("x"), account.vault?.get("some_future_field"))
    }

    @Test
    fun `two devices that read the same row cannot both write it`() = storeTest(webAccount("migrated")) {
        val elsewhere = server.gateway().run {
            signIn("migrated", PASSWORD)
            metadataStore(webAccount("migrated").userId) { true }
        }
        store.readAccount()
        elsewhere.readAccount()
        elsewhere.writeMetadata(patch("encryption_key_check_iv", "BBBBBBBBBBBBBBBB"))
        assertStops(Reason.CHANGED_ELSEWHERE, iv, writes = 2)
        assertEquals(JsonPrimitive("BBBBBBBBBBBBBBBB"), server.account("migrated").vault?.get("encryption_key_check_iv"))
        assertEquals(2, server.account("migrated").revision)
    }

    // Who has a key, and where

    /** What the reader makes of an account: "set up", "not set up", or why it threw. */
    private suspend fun SupabaseAuthGateway.answer(): String = try {
        if (metadataReader.readAccount().metadata.isEmpty()) "not set up" else "set up"
    } catch (error: AuthGatewayException) {
        error.reason.name
    } catch (error: VaultProcedureException) {
        error.reason.name
    }

    @Test
    fun `no failed read says that an account is not set up`() {
        val new = webAccount("no-salt")
        storeTest(new) {
            assertEquals("not set up", gateway.answer())
            assertEquals(listOf(SIGN_IN, readVault(new), GET_USER), server.lines)
            val replies = mapOf(Scripted.NoConnection to "NETWORK", Scripted.Reply(500) to "SERVER", Scripted.Reply(403, "42501") to "SERVER", Scripted.Reply(404, "PGRST205") to "SERVER")
            for (part in listOf(VAULTS, GET_USER)) for ((reply, expected) in replies) {
                // The auth server's 403 is about the token, and the next one passes.
                if (part == GET_USER && reply is Scripted.Reply && reply.status == 403) continue
                server.script(part, reply)
                assertEquals(expected, gateway.answer(), "$part $expected")
            }
            // An answer that is no user.
            server.script(GET_USER, Scripted.PretendOnly)
            assertEquals("SERVER", gateway.answer())
            // Each kind of old key, and the marker of a setup whose row this read did not see.
            for (field in listOf(MovedMarker.fields, patch("encryption_salt", "AAAAAAAAAAAAAAAAAAAAAA=="), vaultPatch(goodVault))) {
                server.account(new.name).metadata = field
                assertEquals("KEY_NOT_IN_TABLE", gateway.answer(), "$field")
            }
            server.account(new.name).metadata = patch("full_name", "Fake Name")
            assertEquals("not set up", gateway.answer())
        }
    }

    @Test
    fun `a row that does not read is an error, and never a new account`() = storeTest(webAccount("migrated")) {
        val account = server.account("migrated")
        val good = checkNotNull(account.vault)
        for (bad in listOf(JsonObject(emptyMap()), JsonObject(good - "encryption_salt"), JsonObject(good + patch("encryption_salt", "")), JsonObject(good + MovedMarker.fields))) {
            account.vault = bad
            assertEquals("SERVER", gateway.answer(), "$bad")
        }
        assertFalse(GET_USER in server.lines)
    }

    @Test
    fun `an account with a row is read from the row alone, whatever user_metadata says`() = storeTest(webAccount("migrated")) {
        for (metadata in listOf(MovedMarker.fields, JsonObject(emptyMap()), webAccount("rewrapped").metadata)) {
            server.account("migrated").metadata = metadata
            assertEquals(webAccount("migrated").account, store.readAccount())
        }
        assertFalse(GET_USER in server.lines)
    }

    @Test
    fun `a new name or a sign-in with a provider moves neither the row nor its revision`() = storeTest(webAccount("migrated")) {
        store.readAccount()
        val account = server.account("migrated")
        account.metadata = JsonObject(account.metadata + patch("full_name", "Another Name"))
        gateway.signIn("migrated", PASSWORD)
        store.writeMetadata(iv)
        assertEquals(2, account.revision)
    }

    // The marker

    @Test
    fun `the marker goes only where no key is, for the account that was asked about, and never fails aloud`() = storeTest(webAccount("no-salt")) {
        val account = server.account("no-salt")
        val userId = webAccount("no-salt").userId
        val written = { server.requests.count { it.line == PUT_USER } }
        for (stored in listOf(MovedMarker.fields, patch("encryption_salt", "AAAA"), vaultPatch(goodVault))) {
            account.metadata = stored
            gateway.markMetadataMoved(userId)
            assertEquals(stored, account.metadata)
        }
        account.metadata = patch("full_name", "Fake Name")
        gateway.markMetadataMoved(webAccount("migrated-other-user").userId)
        server.script(GET_USER, Scripted.NoConnection, Scripted.Reply(500), Scripted.PretendOnly)
        repeat(3) { gateway.markMetadataMoved(userId) }
        assertEquals(0, written())
        server.script(PUT_USER, Scripted.NoConnection, Scripted.Reply(500))
        repeat(2) { gateway.markMetadataMoved(userId) }
        assertEquals(patch("full_name", "Fake Name"), account.metadata)
        gateway.markMetadataMoved(userId)
        assertEquals(JsonObject(patch("full_name", "Fake Name") + MovedMarker.fields), account.metadata)
        assertEquals(emptyList(), server.violations)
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
        account.vault = JsonObject(checkNotNull(account.vault) + vaultPatch(stored))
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
        val stored = { checkNotNull(server.account("migrated").vault).getValue("vault").jsonObject }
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
        server.script(WRITE_VAULT, Scripted.LoseTheAnswer)
        assertStops(Reason.NOT_PERSISTED, iv, writes = 1)
        assertEquals(iv["encryption_key_check_iv"], store.readAccount().metadata["encryption_key_check_iv"])
        // No row back, and what is there now cannot be read.
        server.script(WRITE_VAULT, Scripted.PretendOnly)
        server.before = { if (it.isVaultWrite) server.script(VAULTS, Scripted.NoConnection) }
        assertStops(Reason.NOT_PERSISTED, iv, writes = 2)
        server.before = {}
        // The server refuses it: that is an answer.
        store.readAccount()
        server.script(WRITE_VAULT, Scripted.Reply(400, "23514", "server detail"))
        val refused = assertFailsWith<AuthGatewayException> { store.writeMetadata(iv) }
        assertEquals(AuthGatewayException.Reason.SERVER, refused.reason)
        assertEquals("", refused.serverMessage)
    }

    /** OkHttp can send a request again by itself, when a connection drops before the answer. */
    @Test
    fun `a write that was sent twice on the way is this device's own, and is not sent again`() {
        storeTest(webAccount("migrated")) {
            store.readAccount()
            // The first copy lands, and the answer to the second says that no row matched.
            server.script(WRITE_VAULT, Scripted.PretendOnly)
            val account = server.account("migrated")
            server.before = { if (it.isVaultWrite) account.vault = JsonObject(checkNotNull(account.vault) + iv) }
            store.writeMetadata(iv)
            assertEquals(1, puts)
        }
        storeTest(webAccount("no-salt"), setup = true) {
            val account = server.account("no-salt")
            val fields = setupFields
            store.readAccount()
            server.before = { if (it.isVaultWrite) account.vault = fields }
            store.writeMetadata(fields)
            assertEquals(1, puts)
        }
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
        val fields = setupFields
        storeTest(webAccount("no-salt"), setup = true) {
            store.readAccount()
            store.writeMetadata(fields)
            val insert = server.requests.single { it.isVaultWrite }
            // A client may not send the user's id or a revision.
            assertEquals("POST /rest/v1/account_vaults?select=user_id,data,revision" to """{"data":$fields}""", insert.line to insert.body)
            assertEquals(fields to 1L, server.account("no-salt").let { it.vault to it.revision })
        }
        for (name in listOf("unmigrated", "migrated")) storeTest(webAccount(name), setup = true) {
            store.readAccount()
            assertStops(Reason.ALREADY_SET_UP, fields)
        }
        storeTest(webAccount("no-salt-with-vault"), setup = true) {
            assertEquals(AuthGatewayException.Reason.KEY_NOT_IN_TABLE, assertFailsWith<AuthGatewayException> { store.readAccount() }.reason)
            assertRefuses(MetadataStoreRefusal.Reason.NO_READ_BEFORE_WRITE, fields)
        }
        // And no other procedure makes the row.
        storeTest(webAccount("no-salt")) {
            store.readAccount()
            assertStops(Reason.NOT_READY, iv)
        }
    }

    private val setupFields
        get() = JsonObject(patch("encryption_salt", "AAAAAAAAAAAAAAAAAAAAAA==") + mapOf("encryption_version" to JsonPrimitive(1)))

    @Test
    fun `a setup that another device was first to do, or an old app has done, writes nothing over it`() {
        val theirs = webAccount("migrated").metadata
        storeTest(webAccount("no-salt"), setup = true) {
            store.readAccount()
            server.account("no-salt").vault = theirs
            assertStops(Reason.ALREADY_SET_UP, setupFields, writes = 1)
            assertEquals(theirs, server.account("no-salt").vault)
        }
        storeTest(webAccount("no-salt"), setup = true) {
            store.readAccount()
            // The database refuses the insert: 23514.
            server.account("no-salt").metadata = theirs
            val refused = assertFailsWith<AuthGatewayException> { store.writeMetadata(setupFields) }
            assertEquals(AuthGatewayException.Reason.KEY_NOT_IN_TABLE, refused.reason)
            assertNull(server.account("no-salt").vault)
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
