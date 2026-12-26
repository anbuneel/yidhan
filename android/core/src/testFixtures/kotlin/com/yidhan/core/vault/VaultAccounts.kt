package com.yidhan.core.vault

import com.yidhan.core.crypto.Argon2Engine
import com.yidhan.core.crypto.Argon2Parameters
import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.hex
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.masterKey
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.testEngine
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.uuid
import java.util.concurrent.ConcurrentHashMap
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

// The web's test accounts, for the vault, session and Supabase tests. Every passphrase, key and
// id here is fake.

/**
 * Real Argon2id, run once for each input. The tests unlock the same few accounts many times,
 * and each run takes 64 MiB and a good part of a second.
 */
val vaultDerivation = KeyDerivation(
    object : Argon2Engine {
        private val known = ConcurrentHashMap<List<Any>, ByteArray>()

        override fun derive(
            passphrase: ByteArray,
            salt: ByteArray,
            parameters: Argon2Parameters,
            outputBytes: Int,
        ): ByteArray = known.computeIfAbsent(listOf(passphrase.hex(), salt.hex(), parameters, outputBytes)) {
            testEngine.derive(passphrase, salt, parameters, outputBytes)
        }.copyOf()
    },
)

// Accounts in the vector files

class AccountVector(private val json: JsonObject) {
    val name = json.text("name")
    val userId = uuid(json.text("userId"))
    val metadata = json.obj("metadata")
    val attempts get() = json.list("attempts")
    val account get() = AccountMetadata(userId, metadata)

    fun store() = FakeAccountStore(userId, metadata)

    private val opening get() = attempts.first { it.text("result") == "unlocked" }

    /** The first passphrase the web unlocked with, and the `K` it reached. */
    val passphrase get() = opening.text("passphrase")
    val masterKeyHex get() = opening.text("masterKeyHex")
    fun master(): MasterKey = masterKey(masterKeyHex)
}

private val webVault get() = Fixtures.web.obj("vault")
val webAccounts by lazy { webVault.list("accounts").map(::AccountVector) }

fun webAccount(name: String) = webAccounts.single { it.name == name }

/**
 * The web's recovery-key reset (`recovery-reset`): an account with a recovery wrap, the key
 * that opens it, and the passphrases before and after.
 */
object RecoveryVector {
    private val json = webVault.list("procedures").single { it.text("name") == "recovery-reset" }
    val recoveryKeyText = json.text("recoveryKeyText")

    /** A key the account had before. It parses, and opens nothing now. */
    val replacedKeyText = json.text("replacedRecoveryKeyText")
    val newPassphrase = json.text("newPassphrase")
    val account = AccountVector(
        JsonObject(
            mapOf(
                "name" to JsonPrimitive("recovery-reset"),
                "userId" to json.getValue("userId"),
                "metadata" to json.getValue("before"),
                "attempts" to JsonArray(
                    listOf(
                        JsonObject(
                            mapOf(
                                "passphrase" to json.getValue("oldPassphrase"),
                                "result" to JsonPrimitive("unlocked"),
                                "masterKeyHex" to json.getValue("masterKeyHex"),
                            ),
                        ),
                    ),
                ),
            ),
        ),
    )
}
