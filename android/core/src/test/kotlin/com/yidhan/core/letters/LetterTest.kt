package com.yidhan.core.letters

import com.yidhan.core.crypto.AesGcm
import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.bytes
import com.yidhan.core.crypto.flippingBit
import com.yidhan.core.crypto.hex
import com.yidhan.core.crypto.int
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.unhex
import com.yidhan.core.vault.FixedRandom
import java.net.URI
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive

/** Letters: where one must not open or leak first, then every web and Swift vector. */
class LetterTest {
    private val web = Fixtures.web.obj("letters")
    private val swift = Fixtures.swift.obj("letters")
    private val both = listOf("web" to web, "swift" to swift)
    private val plain = web.letter("plain")

    // Where it must not fire

    @Test
    fun `nothing the server gets holds the key`() {
        repeat(20) {
            val letter = LetterCipher.create(plain.payload())
            val key = letter.key.withBytes { it.copyOf() }
            val link = LetterLink.build("https://fake.example", letter.token, letter.key, "A fake letter")
            val parsed = assertNotNull(LetterLink.parse(URI(link).rawPath, URI(link).rawFragment))

            // The columns of the row, and what a browser or the phone asks the server for.
            val sent = listOf(
                letter.token.value,
                letter.encrypted.ciphertext,
                letter.encrypted.iv,
                letter.encrypted.version.toString(),
                parsed.token.value,
                link.substringBefore('#'),
            )
            // What a log line or an error report would print.
            val printed = listOf(letter, letter.key, letter.encrypted, letter.token, parsed, parsed.key).map(Any::toString)
            val spellings = listOf(Base64.encodeUrl(key), Base64.encode(key).trimEnd('='), key.hex(), key.contentToString())
            for (text in sent + printed) {
                for (spelling in spellings) assertFalse(spelling in text, text)
            }
            assertTrue(link.endsWith("#k=${spellings[0]}"), "only the part after # holds the key")

            // The sealed bytes do not hold it raw either.
            val sealed = assertNotNull(Base64.decode(letter.encrypted.ciphertext))
            assertFalse(key.hex() in sealed.hex())
        }
    }

    @Test
    fun `a refusal does not print the link, the key or the note`() {
        val wrong = LetterKey.owning(bytes(32, 7))
        val error = assertFailsWith<LetterException> { LetterCipher.decrypt(plain.encrypted(), plain.token(), wrong) }
        assertEquals("DID_NOT_DECRYPT", error.message)
        assertNull(error.cause)
        assertEquals("LetterPayload", plain.payload().toString())
        assertEquals("LetterToken", plain.token().toString())
    }

    @Test
    fun `a letter does not open under another token`() {
        val other = plain.token().value.let { (if (it[0] == 'A') "B" else "A") + it.drop(1) }
        for (token in listOf(web.letter("escapes").token(), assertNotNull(LetterToken.parse(other)))) {
            assertRefused(LetterException.Reason.DID_NOT_DECRYPT) { LetterCipher.decrypt(plain.encrypted(), token, plain.key()) }
        }
        val token = plain.token().value
        assertEquals(plain.payload(), LetterCipher.decrypt(plain.encrypted(), "share:$token:v1".toByteArray(), plain.key()))
        for (aad in listOf("share:$token:v2", "share:$token", token, "share:${token.lowercase()}:v1")) {
            assertRefused(LetterException.Reason.DID_NOT_DECRYPT, aad) {
                LetterCipher.decrypt(plain.encrypted(), aad.toByteArray(), plain.key())
            }
        }
    }

    @Test
    fun `a letter does not open with a key one bit off or with changed bytes`() {
        for (index in listOf(0, 15, 31)) {
            val key = unhex(plain.text("keyHex")).also { it[index] = (it[index].toInt() xor 1).toByte() }
            assertRefused(LetterException.Reason.DID_NOT_DECRYPT) {
                LetterCipher.decrypt(plain.encrypted(), plain.token(), LetterKey.owning(key))
            }
        }
        val letter = plain.encrypted()
        val changed = listOf(
            letter.copy(ciphertext = flippingBit(letter.ciphertext, 0)),
            letter.copy(ciphertext = flippingBit(letter.ciphertext, -1)),
            letter.copy(iv = flippingBit(letter.iv, 0)),
            letter.copy(iv = Base64.encode(ByteArray(16))),
            letter.copy(ciphertext = "not base64!"),
            letter.copy(ciphertext = ""),
            letter.copy(iv = "!"),
        )
        for (each in changed) {
            assertRefused(LetterException.Reason.DID_NOT_DECRYPT) { LetterCipher.decrypt(each, plain.token(), plain.key()) }
        }
    }

    @Test
    fun `another version is refused before decrypting`() {
        val wiped = plain.key().apply { wipe() }
        for (version in listOf(0, 2, -1)) {
            // With a wiped key: were it used, this would throw KeyWipedException.
            assertRefused(LetterException.Reason.UNSUPPORTED_VERSION) {
                LetterCipher.decrypt(plain.encrypted().copy(version = version), plain.token(), wiped)
            }
        }
    }

    @Test
    fun `a wiped key is zeroed, opens nothing and makes no link`() {
        val key = plain.key()
        val raw = key.rawForTesting()
        key.wipe()
        assertTrue(key.isWiped)
        assertContentEquals(ByteArray(32), raw)
        assertFailsWith<KeyWipedException> { LetterCipher.decrypt(plain.encrypted(), plain.token(), key) }
        assertFailsWith<KeyWipedException> { LetterLink.build("https://fake.example", plain.token(), key, null) }
    }

    @Test
    fun `a payload of another shape is refused`() {
        val token = assertNotNull(LetterToken.parse("A".repeat(22)))
        val key = LetterKey.owning(bytes(32, 0x11))
        fun open(json: String): LetterPayload {
            val iv = bytes(12, 0x22)
            val sealed = key.withBytes { AesGcm.seal(json.toByteArray(), it, iv, LetterCipher.aad(token)) }
            return LetterCipher.decrypt(EncryptedLetter(Base64.encode(sealed), Base64.encode(iv), 1), token, key)
        }
        val refused = listOf(
            """{"version":2,"title":"t","content":"c","tags":[],"sharedAt":"s"}""",
            """{"version":"1","title":"t","content":"c","tags":[],"sharedAt":"s"}""",
            """{"version":true,"title":"t","content":"c","tags":[],"sharedAt":"s"}""",
            """{"title":"t","content":"c","tags":[],"sharedAt":"s"}""",
            """{"version":1,"title":1,"content":"c","tags":[],"sharedAt":"s"}""",
            """{"version":1,"title":"t","content":null,"tags":[],"sharedAt":"s"}""",
            """{"version":1,"title":"t","content":"c","tags":{},"sharedAt":"s"}""",
            """{"version":1,"title":"t","content":"c","tags":["fake"],"sharedAt":"s"}""",
            """{"version":1,"title":"t","content":"c","tags":[{"name":"n"}],"sharedAt":"s"}""",
            """{"version":1,"title":"t","content":"c","tags":[]}""",
            """{"version":1,"title":"\ud800","content":"c","tags":[],"sharedAt":"s"}""",
            "[]",
            "not json",
        )
        for (json in refused) assertRefused(LetterException.Reason.MALFORMED_PAYLOAD, json) { open(json) }
        // The same shape with the right types opens, so the cases above fail on the type.
        val good = """{"version":1.0,"title":"t","content":"c","tags":[{"name":"n","color":"c"}],"sharedAt":"s"}"""
        assertEquals(LetterPayload("t", "c", listOf(LetterTag("n", "c")), "s"), open(good))
    }

    @Test
    fun `token and key text that is not exact is refused`() {
        val token = plain.text("token")
        for (text in listOf("$token=", "$token\n", token.dropLast(1), token.dropLast(1) + "/", token.dropLast(1) + "\u00E9", "")) {
            assertNull(LetterToken.parse(text), text)
        }
        val key = plain.text("keyFragment")
        assertNotNull(LetterLink.parse("/s/$token", "k=$key"))
        for (text in listOf("$key=", "$key\n", "${key}A", key.dropLast(1), key.dropLast(1) + "=", key.dropLast(1) + "+", " " + key.dropLast(1))) {
            assertNull(LetterLink.parse("/s/$token", "k=$text"), text)
        }
        assertNull(LetterLink.parse("/s/$token\n", "k=$key"))
        assertNull(LetterLink.parse("/s/$token", "#k=$key"))
        assertNull(LetterLink.parse("/s/$token", null))
    }

    // Vectors

    @Test
    fun `every web and Swift letter opens`() {
        assertTrue(web.list("letters").size >= 4)
        assertTrue(swift.list("letters").size >= 4)
        for ((file, vectors) in both) {
            for (letter in vectors.list("letters")) {
                val opened = LetterCipher.decrypt(letter.encrypted(), letter.token(), letter.key())
                assertEquals(letter.payload(), opened, "$file ${letter.text("name")}")
            }
        }
    }

    @Test
    fun `a letter made from the web's random bytes is the web's letter`() {
        for (letter in web.list("letters")) {
            val name = letter.text("name")
            val payload = LetterPayload(letter.text("title"), letter.text("content"), letter.tags(), Instant.parse(letter.text("sharedAt")))
            assertEquals(letter.text("payloadUtf8Hex"), payload.toJson().hex(), name)
            val random = FixedRandom(letter.getValue("randomHex").jsonArray.map { it.jsonPrimitive.content })
            val created = LetterCipher.create(payload, random)
            assertEquals(0, random.remaining, name)
            assertEquals(letter.token(), created.token, name)
            assertEquals(letter.text("keyHex"), created.key.withBytes { it.hex() }, name)
            assertEquals(letter.encrypted(), created.encrypted, name)
        }
    }

    @Test
    fun `two letters share no key, token or IV`() {
        val first = LetterCipher.create(plain.payload())
        val second = LetterCipher.create(plain.payload())
        assertNotEquals(first.token, second.token)
        assertNotEquals(first.encrypted.iv, second.encrypted.iv)
        assertNotEquals(first.key.fragmentText(), second.key.fragmentText())
        assertEquals(plain.payload(), LetterCipher.decrypt(first.encrypted, first.token, first.key))
    }

    @Test
    fun `links are built and read as on the web and in Swift`() {
        for ((file, vectors) in both) {
            for (letter in vectors.list("letters")) {
                val name = "$file ${letter.text("name")}"
                for ((title, expected) in listOf(letter.text("title") to "linkWithSlug", null to "linkWithoutSlug")) {
                    val link = LetterLink.build(vectors.text("origin"), letter.token(), letter.key(), title)
                    assertEquals(letter.text(expected), link, name)
                    val parsed = assertNotNull(LetterLink.parse(URI(link).rawPath, URI(link).rawFragment), name)
                    assertEquals(letter.token(), parsed.token, name)
                    assertEquals(letter.text("keyHex"), parsed.key.withBytes { it.hex() }, name)
                }
            }
        }
    }

    @Test
    fun `links read as on the web, and one without a whole key is refused`() {
        val links = web.list("links")
        var refused = 0
        for (link in links) {
            val fragment = link.text("hash").ifEmpty { null }?.drop(1)
            val parsed = LetterLink.parse(link.text("pathname"), fragment)
            val expected = link["result"].takeUnless { it is JsonNull } as JsonObject?
            // The web reads a link with a bad key as one with no key, and would look in its
            // session storage. The app has none, so it refuses the link.
            if (expected == null || expected.text("keyHex").isEmpty()) {
                assertNull(parsed, link.text("name"))
                refused++
                continue
            }
            assertEquals(expected.text("token"), parsed?.token?.value, link.text("name"))
            assertEquals(expected.text("keyHex"), parsed?.key?.withBytes { it.hex() }, link.text("name"))
        }
        assertTrue(refused >= 18 && links.size - refused >= 4, "$refused of ${links.size} refused")
    }

    @Test
    fun `slugs match the web`() {
        assertTrue(web.list("slugs").size >= 20)
        for (vector in web.list("slugs")) assertEquals(vector.text("slug"), LetterLink.slug(vector.text("title")), vector.text("title"))
    }

    private fun assertRefused(reason: LetterException.Reason, message: String? = null, body: () -> Unit) =
        assertEquals(reason, assertFailsWith<LetterException>(message) { body() }.reason, message)

    private fun JsonObject.letter(name: String) = list("letters").single { it.text("name") == name }
    private fun JsonObject.token() = assertNotNull(LetterToken.parse(text("token")))
    private fun JsonObject.key() = LetterKey.owning(unhex(text("keyHex")))
    private fun JsonObject.encrypted() = EncryptedLetter(text("encryptedPayload"), text("iv"), int("encryptionVersion"))
    private fun JsonObject.payload() = LetterPayload(text("title"), text("content"), tags(), text("sharedAt"))
}

internal fun JsonObject.tags() = list("tags").map { LetterTag(it.text("name"), it.text("color")) }
