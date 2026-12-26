package com.yidhan.core.vault

import com.yidhan.core.crypto.Argon2Engine
import com.yidhan.core.crypto.Argon2Parameters
import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.KeyCheckFormat
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.hex
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.masterKey
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.testEngine
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.unhex
import com.yidhan.core.crypto.uuid
import java.security.MessageDigest
import java.time.Clock
import java.time.Instant
import java.time.ZoneOffset
import java.util.concurrent.CountDownLatch
import kotlinx.coroutines.CoroutineScope
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

// Shared by the vault tests. Every passphrase, key, recovery key and id here is fake.

val passphraseUnlock = PassphraseUnlock(vaultDerivation)
val recoveryUnlock = RecoveryUnlock(vaultDerivation)
val vaultMigration = VaultMigration(vaultDerivation)

val vaultUser = uuid("0a0b0c0d-1111-4222-8333-444455556666")
val otherVaultUser = uuid("0a0b0c0d-1111-4222-8333-44445555ffff")

/** [count] fixed bytes for a label. Not random: SHA-256 of the label, stretched. */
fun vaultBytes(label: String, count: Int): ByteArray {
    var out = ByteArray(0)
    var block = 0
    while (out.size < count) {
        out += MessageDigest.getInstance("SHA-256").digest("yidhan-fake-kotlin-vault:$label:${block++}".toByteArray())
    }
    return out.copyOf(count)
}

fun fixedClock(iso: String): Clock = Clock.fixed(Instant.parse(iso), ZoneOffset.UTC)

/** Fixed bytes by label and draw number, for accounts the Kotlin tests build themselves. */
internal fun labelledRandom(label: String): VaultRandom {
    var draw = 0
    return VaultRandom { count -> vaultBytes("$label:${draw++}", count) }
}

/** Hands out fixed chunks in order. Fails when the code asks for another length, or for more. */
internal class FixedRandom(private val chunks: ArrayDeque<ByteArray>) : VaultRandom {
    constructor(hex: List<String>) : this(ArrayDeque(hex.map(::unhex)))

    val remaining: Int get() = chunks.size

    override fun bytes(count: Int): ByteArray {
        val next = chunks.removeFirstOrNull() ?: error("the code asked for more random bytes than the vector fixes")
        check(next.size == count) { "the code asked for $count random bytes; the vector has ${next.size} next" }
        return next
    }
}

// Procedures in the vector files

private val webVault get() = Fixtures.web.obj("vault")

class ProcedureVector(val json: JsonObject) {
    val userId = uuid(json.text("userId"))
    val before = json.obj("before")
    val after = json.obj("after")
    val writes = json.list("writes")
    val masterKeyHex = json.text("masterKeyHex")
    val recoveryKeyText get() = json.text("recoveryKeyText")
    val cached get() = AccountMetadata(userId, before)
    val clock get() = fixedClock(json.text("now"))
    internal val random get() = FixedRandom((json.getValue("randomHex") as JsonArray).map { (it as JsonPrimitive).content })

    fun master(): MasterKey = masterKey(masterKeyHex)
    fun store() = FakeAccountStore(userId, before)
}

fun webProcedure(name: String) = ProcedureVector(webVault.list("procedures").single { it.text("name") == name })

// Changing stored metadata

val JsonObject.vault: JsonObject get() = getValue("vault") as JsonObject

/** The same object with one field changed. Null removes it. */
fun JsonObject.with(field: String, value: JsonElement?) = JsonObject(if (value == null) this - field else this + (field to value))

/** The same metadata with one field of the vault changed. Null removes it. */
fun JsonObject.withVaultField(field: String, value: JsonElement?) = with("vault", vault.with(field, value))

fun json(vararg entries: Pair<String, Any?>) = JsonObject(entries.associate { (name, it) -> name to jsonValue(it) })

fun jsonValue(it: Any?): JsonElement = when (it) {
    null -> JsonNull
    is JsonElement -> it
    is String -> JsonPrimitive(it)
    is Number -> JsonPrimitive(it)
    is Boolean -> JsonPrimitive(it)
    is List<*> -> JsonArray(it.map(::jsonValue))
    else -> error("no JSON for $it")
}

// Short forms of the calls the tests make most

/** [deriving] moves real work to another thread, so tests run on real dispatchers. */
fun vaultTest(body: suspend () -> Unit) = runBlocking { body() }

/**
 * Runs [body] while every worker thread is busy, so what it starts through [deriving] has not
 * begun when it returns.
 */
fun <R> CoroutineScope.holdingWorkers(body: () -> R): R {
    val workers = maxOf(2, Runtime.getRuntime().availableProcessors())
    val busy = CountDownLatch(workers)
    val release = CountDownLatch(1)
    repeat(workers) {
        launch(Dispatchers.Default) {
            busy.countDown()
            release.await()
        }
    }
    busy.await()
    return try {
        body()
    } finally {
        release.countDown()
    }
}

suspend fun unlock(passphrase: String, userId: LowercaseUuid, metadata: JsonObject): PassphraseUnlock.Outcome =
    passphraseUnlock.unlock(passphrase.toCharArray(), AccountMetadata(userId, metadata))

suspend fun AccountVector.unlock(with: String = passphrase, metadata: JsonObject = this.metadata) = unlock(with, userId, metadata)

val PassphraseUnlock.Outcome.unlocked: PassphraseUnlock.Unlocked get() = assertIs<PassphraseUnlock.Unlocked>(this)

fun assertWrongPassphrase(outcome: PassphraseUnlock.Outcome, message: String? = null) =
    assertEquals(PassphraseUnlock.WrongPassphrase, outcome, message)

val RecoveryUnlock.Outcome.pending: PendingRecovery get() = assertIs<RecoveryUnlock.Outcome.Opened>(this).pending

suspend fun FakeAccountStore.recover(recoveryKeyText: String, cached: AccountMetadata = AccountMetadata(userId, metadata)) =
    recoveryUnlock.unlock(recoveryKeyText, cached, this)

inline fun assertStops(reason: VaultProcedureException.Reason, message: String? = null, body: () -> Unit) =
    assertEquals(reason, assertFailsWith<VaultProcedureException>(message) { body() }.reason, message)

inline fun assertCannotUnlock(reason: PassphraseUnlockException.Reason, message: String? = null, body: () -> Unit) =
    assertEquals(reason, assertFailsWith<PassphraseUnlockException>(message) { body() }.reason, message)

fun storedSalt(metadata: JsonObject): ByteArray = checkNotNull(Base64.decode(metadata.text("encryption_salt")))

fun validVault(metadata: JsonObject): VaultMetadata = assertIs<VaultMetadata.Read.Valid>(VaultMetadata.read(metadata["vault"])).vault

internal fun legacyCheck(metadata: JsonObject) = LegacyKeyCheckFields(
    metadata.text("encryption_key_check"),
    metadata.text("encryption_key_check_iv"),
    KeyCheckFormat.V2,
)

