package com.yidhan.core.backup

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.hex
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.testEngine
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.unhex
import com.yidhan.core.letters.LetterCipher
import com.yidhan.core.letters.LetterLink
import com.yidhan.core.letters.LetterPayload
import com.yidhan.core.letters.tags
import com.yidhan.core.vault.fixedClock
import com.yidhan.core.vault.json
import com.yidhan.core.vault.labelledRandom
import java.time.Instant
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject

/**
 * The letters and backups parts of `kotlin-vectors.json`, for the web and Swift to open. The
 * text in them is the web file's. Keys, tokens, salts and IVs are fixed fake bytes.
 */
fun kotlinLetterVectors(): JsonObject {
    val origin = "https://fake-kotlin-letters.example"
    val letters = Fixtures.web.obj("letters").list("letters").map { input ->
        val name = input.text("name")
        val payload = LetterPayload(input.text("title"), input.text("content"), input.tags(), Instant.parse("2026-12-26T09:08:07.060Z"))
        val letter = LetterCipher.create(payload, labelledRandom("letter:$name"))
        json(
            "name" to name,
            "title" to payload.title,
            "content" to payload.content,
            "tags" to input["tags"],
            "sharedAt" to payload.sharedAt,
            "token" to letter.token.value,
            "keyHex" to letter.key.withBytes { it.hex() },
            "keyFragment" to letter.key.fragmentText(),
            "encryptedPayload" to letter.encrypted.ciphertext,
            "iv" to letter.encrypted.iv,
            "encryptionVersion" to letter.encrypted.version,
            "linkWithSlug" to LetterLink.build(origin, letter.token, letter.key, payload.title),
            "linkWithoutSlug" to LetterLink.build(origin, letter.token, letter.key, null),
        )
    }
    return json("origin" to origin, "letters" to letters)
}

fun kotlinBackupVectors(): JsonObject = runBlocking {
    val payload = unhex(Fixtures.web.obj("backups").list("files").first().text("payloadUtf8Hex"))
    val files = listOf(
        "ascii" to "fake kotlin backup passphrase 01",
        "non-latin-and-emoji" to "\u0bae\u0bca\u0bb4\u0bbf \ud83d\udd11 fake kotlin backup",
    ).map { (name, passphrase) ->
        val file = EncryptedBackup(testEngine, fixedClock("2026-12-26T10:00:00.000Z"), labelledRandom("backup:$name"))
            .create(payload, passphrase.toCharArray())
        json(
            "name" to name,
            "passphrase" to passphrase,
            "passphraseUtf8Hex" to passphrase.toByteArray().hex(),
            "payloadUtf8Hex" to payload.hex(),
            "fileText" to file.decodeToString(),
        )
    }
    json("files" to files)
}
