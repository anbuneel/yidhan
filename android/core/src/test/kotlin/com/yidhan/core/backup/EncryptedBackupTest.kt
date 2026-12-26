package com.yidhan.core.backup

import com.yidhan.core.backup.BackupException.Reason
import com.yidhan.core.crypto.AesGcm
import com.yidhan.core.crypto.Argon2Engine
import com.yidhan.core.crypto.Argon2id
import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.PassphraseBytes
import com.yidhan.core.crypto.flag
import com.yidhan.core.crypto.hex
import com.yidhan.core.crypto.int
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.testEngine
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.unhex
import com.yidhan.core.vault.FixedRandom
import com.yidhan.core.vault.fixedClock
import com.yidhan.core.vault.holdingWorkers
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive

/** The `.yidhan` file: where it must not open first, then every web and Swift vector. */
class EncryptedBackupTest {
    private val web = Fixtures.web.obj("backups")
    private val swift = Fixtures.swift.obj("backups")
    private val ascii = web.file("ascii")

    private var derivations = 0
    private var lastKey: ByteArray? = null
    private val backup = EncryptedBackup(
        Argon2Engine { passphrase, salt, parameters, outputBytes ->
            derivations++
            testEngine.derive(passphrase, salt, parameters, outputBytes).also { lastKey = it }
        },
    )

    // Where it must not fire

    @Test
    fun `a wrong passphrase gives one clear reason and restores nothing`() {
        assertRefused(Reason.WrongPassphrase, ascii.text("fileText"), "not the backup passphrase 01")
        // One space more, and another spelling of the same letters, are other passphrases.
        assertRefused(Reason.WrongPassphrase, ascii.text("fileText"), ascii.text("passphrase") + " ")
        val decomposed = web.obj("decomposedPassphrase")
        assertRefused(Reason.WrongPassphrase, web.file(decomposed.text("file")).text("fileText"), decomposed.text("passphrase"))
        assertEquals(3, derivations)
        // The derived key does not outlive the attempt.
        assertContentEquals(ByteArray(32), lastKey)
    }

    @Test
    fun `an empty passphrase neither opens nor writes`() {
        assertRefused(Reason.PassphraseRequired, ascii.text("fileText"), "")
        val error = assertFailsWith<BackupException> { runBlocking { backup.create("{}".toByteArray(), CharArray(0)) } }
        assertEquals(Reason.PassphraseRequired, error.reason)
        assertEquals(0, derivations)
    }

    @Test
    fun `a derivation that cannot run is not a wrong passphrase`() {
        for (failure in listOf(IllegalStateException("fake"), OutOfMemoryError("fake"))) {
            val failing = EncryptedBackup(Argon2Engine { _, _, _, _ -> throw failure })
            val error = assertFailsWith<BackupException> {
                runBlocking { failing.open(ascii.text("fileText").toByteArray(), ascii.text("passphrase").toCharArray()) }
            }
            assertEquals(Reason.CouldNotDeriveKey, error.reason)
        }
    }

    @Test
    fun `a file asking for two lanes is refused, not taken for a wrong passphrase`() {
        // The file is sound and the passphrase is right. The web refuses it for the same reason.
        val lanes = web.obj("parallelismTwo")
        assertFalse(lanes.obj("web").flag("opened"))
        assertEquals("BackupFormatError", lanes.obj("web").text("error"))
        assertEquals("${Reason.UnsupportedParallelism(2).text} Nothing was restored.", lanes.obj("web").text("message"))
        assertRefused(Reason.UnsupportedParallelism(2), lanes.text("fileText"), lanes.text("passphrase"))
        assertNotEquals(Reason.UnsupportedParallelism(2).text, Reason.WrongPassphrase.text)
        assertEquals(0, derivations)
    }

    @Test
    fun `every changed file gets the web's answer, and a bad header derives nothing`() {
        val changed = web.list("changed")
        assertTrue(changed.size >= 33)
        for (entry in changed) {
            val name = entry.text("name")
            derivations = 0
            val error = assertFailsWith<BackupException>(name) { open(entry.text("fileText"), entry.text("passphrase")) }
            // The web says of two lanes that nothing was restored, too.
            val more = if (name == "parallelism-2") " Nothing was restored." else ""
            assertEquals(entry.obj("web").text("message"), error.message + more, name)
            val wrongPassphrase = entry.obj("web").text("error") == "BackupPassphraseError"
            assertEquals(wrongPassphrase, error.reason == Reason.WrongPassphrase, name)
            assertEquals(if (wrongPassphrase) 1 else 0, derivations, name)
        }
    }

    @Test
    fun `the salt is authenticated as the file spells it`() {
        val respelled = web.changed("salt-without-padding").text("fileText")
        val original = EncryptedBackup.readEnvelope(ascii.text("fileText").toByteArray())
        val envelope = EncryptedBackup.readEnvelope(respelled.toByteArray())
        assertContentEquals(original.salt, envelope.salt)
        assertNotEquals(original.saltText, envelope.saltText)
        assertRefused(Reason.WrongPassphrase, respelled, ascii.text("passphrase"))
    }

    @Test
    fun `the format version is authenticated`() {
        val envelope = EncryptedBackup.readEnvelope(ascii.text("fileText").toByteArray())
        val key = PassphraseBytes(ascii.text("passphrase")).use {
            Argon2id(testEngine).derive(it, envelope.salt, AesGcm.KEY_BYTES, envelope.parameters)
        }
        fun openAs(version: Int) = key.withBytes {
            AesGcm.open(envelope.ciphertext, it, envelope.iv, EncryptedBackup.aad(version, envelope.saltText))
        }
        assertEquals(ascii.text("payloadUtf8Hex"), openAs(1).hex())
        assertTrue(runCatching { openAs(2) }.isFailure)
    }

    @Test
    fun `a file cut anywhere does not open`() {
        val file = ascii.text("fileText")
        for (length in listOf(0, 1, 50, file.length / 3, file.length - 2, file.length - 1)) {
            assertRefused(Reason.Damaged(), file.take(length), ascii.text("passphrase"))
        }
        assertEquals(0, derivations)
    }

    @Test
    fun `a file over the limit is refused before it is parsed`() {
        val limit = web.obj("sizeLimit")
        assertEquals(limit.int("maxLength"), EncryptedBackup.MAX_FILE_BYTES)
        // Spaces only: parsed, it would be damaged and not too large.
        val over = assertFailsWith<BackupException> { EncryptedBackup.readEnvelope(ByteArray(EncryptedBackup.MAX_FILE_BYTES + 1) { ' '.code.toByte() }) }
        assertEquals(Reason.TooLarge, over.reason)
        assertEquals(limit.obj("over").text("message"), over.message)
    }

    @Test
    fun `text that is not the web's UTF-8 JSON is refused`() {
        val passphrase = ascii.text("passphrase")
        val file = ascii.text("fileText")
        val utf16 = assertFailsWith<BackupException> { EncryptedBackup.readEnvelope(file.toByteArray(Charsets.UTF_16)) }
        assertEquals(Reason.Damaged(), utf16.reason)
        // One bad byte, in a field that nothing else checks.
        val bytes = file.toByteArray()
        bytes[file.indexOf("\"createdAt\": \"") + 15] = -1
        assertEquals(Reason.Damaged(), assertFailsWith<BackupException> { EncryptedBackup.readEnvelope(bytes) }.reason)
        // Nested deep enough to exhaust the parser's stack.
        assertRefused(Reason.Damaged(), "[".repeat(1_000_000), passphrase)
        assertRefused(Reason.Damaged(), "{\"format\":".repeat(1_000_000), passphrase)
        assertRefused(Reason.Damaged("memorySize is not a number"), file.replace("65536", "1e999"), passphrase)
        assertRefused(Reason.Damaged("memorySize is out of range"), file.replace("65536", "-65536"), passphrase)
        assertRefused(Reason.Damaged(), file.replace("\"formatVersion\": 1", "\"formatVersion\": -1e309"), passphrase)
    }

    @Test
    fun `a byte order mark in front does not matter`() {
        assertEquals(ascii.text("payloadUtf8Hex"), open("\uFEFF" + ascii.text("fileText"), ascii.text("passphrase")).hex())
    }

    // Vectors

    @Test
    fun `every web and Swift backup opens to the same payload`() {
        assertTrue(web.list("files").size >= 2)
        assertTrue(swift.list("files").size >= 3)
        for ((name, vectors) in listOf("web" to web, "swift" to swift)) {
            for (file in vectors.list("files")) {
                val payload = open(file.text("fileText"), file.text("passphrase"))
                assertEquals(file.text("payloadUtf8Hex"), payload.hex(), "$name ${file.text("name")}")
            }
        }
    }

    @Test
    fun `a backup made from the web's random bytes is the web's file`() {
        for (file in web.list("files")) {
            val random = FixedRandom(file.getValue("randomHex").jsonArray.map { it.jsonPrimitive.content })
            val written = runBlocking {
                EncryptedBackup(testEngine, fixedClock(file.text("createdAt")), random)
                    .create(unhex(file.text("payloadUtf8Hex")), file.text("passphrase").toCharArray())
            }
            assertEquals(0, random.remaining)
            assertEquals(file.text("fileText"), written.decodeToString(), file.text("name"))
        }
    }

    @Test
    fun `two backups of the same payload share no salt or IV`() = runBlocking {
        val payload = "{\"fake\":true}".toByteArray()
        val passphrase = "fake kotlin backup".toCharArray()
        val files = List(2) { backup.create(payload, passphrase) }
        val (first, second) = files.map(EncryptedBackup::readEnvelope)
        assertNotEquals(first.saltText, second.saltText)
        assertNotEquals(first.iv.hex(), second.iv.hex())
        for (file in files) assertContentEquals(payload, backup.open(file, passphrase))
        assertContentEquals("fake kotlin backup".toCharArray(), passphrase)
    }

    @Test
    fun `a passphrase cleared as soon as the call returns still seals and opens`() = runBlocking {
        val payload = "{\"fake\":true}".toByteArray()
        val typed = "fake kotlin backup"
        // The caller clears its array while the work still waits for a thread.
        val file = holdingWorkers {
            val passphrase = typed.toCharArray()
            async(start = CoroutineStart.UNDISPATCHED) { backup.create(payload, passphrase) }.also { passphrase.fill('\u0000') }
        }.await()
        assertContentEquals(payload, open(file.decodeToString(), typed))
        val opened = holdingWorkers {
            val passphrase = typed.toCharArray()
            async(start = CoroutineStart.UNDISPATCHED) { backup.open(file, passphrase) }.also { passphrase.fill('\u0000') }
        }.await()
        assertContentEquals(payload, opened)
    }

    private fun open(fileText: String, passphrase: String): ByteArray =
        runBlocking { backup.open(fileText.toByteArray(), passphrase.toCharArray()) }

    private fun assertRefused(reason: Reason, fileText: String, passphrase: String) =
        assertEquals(reason, assertFailsWith<BackupException> { open(fileText, passphrase) }.reason)

    private fun JsonObject.file(name: String) = list("files").single { it.text("name") == name }
    private fun JsonObject.changed(name: String) = list("changed").single { it.text("name") == name }
}
