package com.yidhan.core.crypto

import com.yidhan.core.backup.kotlinBackupVectors
import com.yidhan.core.backup.kotlinLetterVectors
import com.yidhan.core.vault.kotlinVaultVectors
import java.security.MessageDigest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * Writes `tests/contract-fixtures/kotlin-vectors.json`: what the Kotlin crypto core produces,
 * for the web (`src/lib/__tests__/kotlinVectors.test.ts`) and Swift
 * (`KotlinVectorTests.swift`) to read.
 *
 * The file is committed, and the first test fails when it is stale. To rewrite it, in
 * `android/`:
 *
 *     YIDHAN_WRITE_KOTLIN_VECTORS=1 ./gradlew :core:test --tests '*KotlinVectorTest'
 *
 * Note text, titles, stored key-check versions and the inputs of the vault's small parts are
 * the web file's, so both directions cover the same cases. The accounts are made by
 * `VaultKotlinVectors.kt`, the letters and backups by `LetterBackupKotlinVectors.kt`. Keys,
 * salts and IVs are fixed fake bytes.
 */
class KotlinVectorTest {
    @Test
    fun `the committed file is what this code writes`() {
        val fresh = serialize(build())
        if (System.getenv("YIDHAN_WRITE_KOTLIN_VECTORS") == "1") {
            Fixtures.kotlinVectorsFile.writeText(fresh)
            println("Wrote ${Fixtures.kotlinVectorsFile}")
            return
        }
        assertTrue(Fixtures.kotlinVectorsFile.exists(), STALE)
        assertTrue(Fixtures.kotlinVectorsFile.readText() == fresh, STALE)
    }

    @Test
    fun `what was written opens here`() {
        val vectors = build()
        val keys = masterKey(vectors.obj("notes").text("masterKeyHex"))
        val notes = vectors.obj("notes").list("encrypted")
        assertEquals(Fixtures.web.obj("notes").list("encrypted").size, notes.size)
        for (note in notes) {
            val text = NoteText(note.text("title"), note.text("content"))
            val read = NoteCipher.read(note.fields(), uuid(note.text("noteId")), uuid(note.text("userId")), keys)
            assertEquals(ReadNote.Opened(text), read, note.text("name"))
        }
    }

    private fun build(): JsonObject {
        val web = Fixtures.web

        val base64 = (listOf(0, 1, 2, 3, 4, 5, 12, 16, 31, 32, 33, 64, 80).map { fakeBytes("base64:$it", it) } + ByteArray(256) { it.toByte() })
            .map { json("bytesHex" to it.hex(), "encoded" to Base64.encode(it)) }

        val passphrases = listOf(
            "ascii" to "fake kotlin passphrase 01",
            "composed" to "caf\u00e9 fake kotlin passphrase",
            "decomposed" to "cafe\u0301 fake kotlin passphrase",
            "non-latin-and-emoji" to "\u0baf\u0bbf\u0ba4\u0ba9\u0bcd \ud83d\udd11 fake",
        )
        val salt = fakeBytes("legacy-salt", 16)
        fun legacy(name: String, passphrase: String, text: Pair<String, String>) = PassphraseBytes(passphrase).use { bytes ->
            val keys = derivation.legacyMasterKey(bytes, salt)
            json(
                "name" to name,
                text,
                "passphraseUtf8Hex" to bytes.storage.hex(),
                "salt" to Base64.encode(salt),
                "encryptionKeyHex" to keys.withEncryptionKey { it.hex() },
                "hashKeyHex" to keys.withHashKey { it.hex() },
            )
        }
        val legacy = passphrases.map { (name, passphrase) -> legacy(name, passphrase, "passphrase" to passphrase) }
        // Half an emoji, as UTF-16 hex: JSON text cannot carry it to every reader.
        val unpairedSurrogate = listOf("high-half" to "fake \ud83d kotlin", "low-half-last" to "fake kotlin \udd11")
            .map { (name, passphrase) -> legacy(name, passphrase, "passphraseUtf16Hex" to utf16Hex(passphrase)) }

        val kekSalt = fakeBytes("kek-salt", 16)
        val kek = passphrases.take(2).map { (name, passphrase) ->
            PassphraseBytes(passphrase).use { bytes ->
                json(
                    "name" to name,
                    "passphrase" to passphrase,
                    "passphraseUtf8Hex" to bytes.storage.hex(),
                    "kekSalt" to Base64.encode(kekSalt),
                    "kekHex" to derivation.keyEncryptionKey(bytes, kekSalt).hex(),
                )
            }
        }
        val vaultWrap = listOf(Triple("first-wrap", userId, 1), Triple("later-wrap", userId, 12), Triple("other-user", otherUserId, 1))
            .map { (name, user, version) ->
                val wrapKek = fakeBytes("wrap-kek:$name", 32)
                val master = fakeBytes("wrap-master:$name", 64)
                val wrapped = VaultWrap.wrap(masterKey(master.hex()), SecureBytes.copying(wrapKek), user, version, fakeBytes("wrap-iv:$name", 12))
                json(
                    "name" to name,
                    "userId" to user.value,
                    "wrapVersion" to version,
                    "kekHex" to wrapKek.hex(),
                    "masterKeyHex" to master.hex(),
                    "wrappedKey" to wrapped.wrappedKey,
                    "wrapIv" to wrapped.wrapIv,
                )
            }

        val sealed = listOf("v2" to userId, "v2-other-user" to otherUserId).map { (name, user) ->
            val key = fakeBytes("key-check-key:$name", 32)
            val check = KeyCheck.create(key, user, fakeBytes("key-check-iv:$name", 12))
            json(
                "name" to name,
                "format" to check.format.number,
                "userId" to user.value,
                "encryptionKeyHex" to key.hex(),
                "keyCheck" to check.keyCheck,
                "keyCheckIv" to check.keyCheckIv,
            )
        }
        val legacyVersions = web.obj("keyChecks").list("legacyVersions").map { vector ->
            // The web's entry with the format as this code reads it.
            JsonObject(vector + ("format" to value(KeyCheckFormat.ofLegacyKeyCheck(vector.storedVersion())?.number)))
        }

        val master = fakeBytes("note-master", 64)
        val keys = masterKey(master.hex())
        val encrypted = web.obj("notes").list("encrypted").map { note ->
            val name = note.text("name")
            val validated = ValidatedNote(note.text("title"), note.text("content"))
            val result = NoteCipher.encrypt(validated, noteId, userId, keys, fakeBytes("note-iv:$name", 12))
            json(
                "name" to name,
                "noteId" to noteId.value,
                "userId" to userId.value,
                "title" to validated.title,
                "content" to validated.content,
                "plaintextJsonHex" to NoteJson.encode(validated.title, validated.content).hex(),
                "ciphertext" to result.ciphertext,
                "iv" to result.iv,
                "contentHash" to result.contentHash,
                "version" to result.version,
            )
        }
        val titles = web.obj("notes").list("titles").map { vector ->
            val output = try {
                NoteValidation.validatedTitle(vector.text("input"))
            } catch (_: NoteValidationException) {
                null
            }
            json("name" to vector.text("name"), "input" to vector.text("input"), "output" to output)
        }

        return json(
            "about" to JsonArray(
                listOf(
                    "Golden vectors written by the Kotlin crypto core. Do not edit.",
                    "Rewrite in android/ with: YIDHAN_WRITE_KOTLIN_VECTORS=1 ./gradlew :core:test --tests '*KotlinVectorTest'",
                    "Every passphrase, key, salt, IV and id in this file is fake.",
                ).map(::JsonPrimitive),
            ),
            "wireFormat" to json("base64" to JsonArray(base64)),
            "keys" to json(
                "legacy" to JsonArray(legacy),
                "unpairedSurrogate" to JsonArray(unpairedSurrogate),
                "kek" to JsonArray(kek),
                "vaultWrap" to JsonArray(vaultWrap),
            ),
            "keyChecks" to json("sealed" to JsonArray(sealed), "legacyVersions" to JsonArray(legacyVersions)),
            "notes" to json("masterKeyHex" to master.hex(), "encrypted" to JsonArray(encrypted), "titles" to JsonArray(titles)),
            "vault" to kotlinVaultVectors(),
            "letters" to kotlinLetterVectors(),
            "backups" to kotlinBackupVectors(),
        )
    }

    internal companion object {
        const val STALE = "kotlin-vectors.json is stale. In android/, run: " +
            "YIDHAN_WRITE_KOTLIN_VECTORS=1 ./gradlew :core:test --tests '*KotlinVectorTest'"

        val userId = uuid("0a0b0c0d-1111-4222-8333-444455556666")
        val otherUserId = uuid("0a0b0c0d-1111-4222-8333-44445555ffff")
        val noteId = uuid("f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0001")

        /** [count] fixed bytes for a label. Not random: SHA-256 of the label, stretched. */
        fun fakeBytes(label: String, count: Int): ByteArray {
            var out = ByteArray(0)
            var block = 0
            while (out.size < count) {
                out += MessageDigest.getInstance("SHA-256").digest("yidhan-fake-kotlin-vector:$label:${block++}".toByteArray())
            }
            return out.copyOf(count)
        }

        fun json(vararg entries: Pair<String, Any?>) = JsonObject(entries.associate { (name, it) -> name to value(it) })

        fun value(it: Any?): JsonElement = when (it) {
            null -> JsonNull
            is JsonElement -> it
            is String -> JsonPrimitive(it)
            is Int -> JsonPrimitive(it)
            else -> error("no JSON for $it")
        }

        /** Every character outside printable ASCII escaped, so no tool re-encodes the file. */
        @OptIn(ExperimentalSerializationApi::class)
        fun serialize(vectors: JsonObject): String {
            val pretty = Json {
                prettyPrint = true
                prettyPrintIndent = "  "
            }
            val text = pretty.encodeToString(JsonElement.serializer(), vectors)
            return text.map { if (it >= '\u007F') "\\u%04x".format(it.code) else it.toString() }.joinToString("") + "\n"
        }
    }
}
