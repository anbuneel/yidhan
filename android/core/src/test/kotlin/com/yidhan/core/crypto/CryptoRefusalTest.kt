package com.yidhan.core.crypto

import java.util.Locale
import java.util.UUID
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.serialization.ExperimentalSerializationApi
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonUnquotedLiteral
import kotlinx.serialization.json.jsonArray

/**
 * Where the crypto core must refuse. Each test is a way a plausible build could read data it
 * should not, write data the web cannot read, or lose data it could read.
 */
class CryptoRefusalTest {
    private val web = Fixtures.web
    private val note = Fixtures.webNote("plain")
    private val noteId = uuid(note.text("noteId"))
    private val userId = uuid(note.text("userId"))
    private val otherNote = uuid("f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0002")
    private val otherUser = uuid("0a0b0c0d-1111-4222-8333-44445555ffff")
    private val keys = Fixtures.webNoteKeys

    private fun read(keys: MasterKey = this.keys, change: StoredNoteFields.() -> StoredNoteFields = { this }) =
        NoteCipher.read(note.fields().change(), noteId, userId, keys)

    private fun assertPlaintext(message: String, fields: StoredNoteFields, keys: MasterKey = this.keys) {
        val refusal = assertFailsWith<PlaintextNoteException>(message) { NoteCipher.read(fields, noteId, userId, keys) }
        assertEquals(noteId, refusal.noteId)
        assertFalse("leaked" in refusal.toString(), "the error carries the text")
    }

    // AAD

    @Test
    fun `a note does not open under another note id or user id`() {
        assertTrue(read() is ReadNote.Opened)
        for ((note, user) in listOf(otherNote to userId, noteId to otherUser, userId to noteId)) {
            assertFailsWith<NoteDecryptException> {
                NoteCipher.decrypt(this.note.text("ciphertext"), this.note.text("iv"), note, user, keys)
            }
            assertEquals(ReadNote.Locked, NoteCipher.read(this.note.fields(), note, user, keys))
        }
    }

    @Test
    fun `an uppercase id in an AAD does not open, and mixed-case input is lowercased first`() {
        val upper = noteId.value.uppercase(Locale.ROOT)
        for (aad in listOf(NoteCipher.aad(upper, userId.value), NoteCipher.aad(noteId.value, userId.value.uppercase(Locale.ROOT)))) {
            assertFailsWith<NoteDecryptException> {
                keys.withEncryptionKey { NoteCipher.decrypt(note.text("ciphertext"), note.text("iv"), aad, it) }
            }
        }
        for (text in listOf(upper, "F0e1D2c3-AAAA-4bbb-8CCC-ddddEEEE0001", noteId.value)) {
            assertEquals(noteId, LowercaseUuid.parse(text))
            assertEquals(noteId.value, uuid(text).value)
        }
        assertEquals(noteId, LowercaseUuid(UUID.fromString(upper)))

        // The key check and the vault wrap build their AAD from the same type.
        assertEquals("yidhan-key-check:${userId.value}:v2", KeyCheck.aad(uuid(userId.value.uppercase(Locale.ROOT)), KeyCheckFormat.V2).decodeToString())
        assertEquals("vault:${userId.value}:7", VaultWrap.aad(uuid(userId.value.uppercase(Locale.ROOT)), 7).decodeToString())
    }

    @Test
    fun `an id is lowercased the same way on a Turkish phone`() {
        val before = Locale.getDefault()
        try {
            Locale.setDefault(Locale.forLanguageTag("tr"))
            assertEquals("abcdef00-1111-4222-8333-444455556666", LowercaseUuid.parse("ABCDEF00-1111-4222-8333-444455556666")?.value)
        } finally {
            Locale.setDefault(before)
        }
    }

    @Test
    fun `text that is not a UUID is refused`() {
        val refused = listOf(
            "", "not-a-uuid", "1-1-1-1-1", "f0e1d2c3aaaa4bbb8cccddddeeee0001", "{f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0001}",
            " f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0001", "f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee0001\n",
            "f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee000g", "f0e1d2c3-aaaa-4bbb-8ccc-ddddeeee000\uFF11",
        )
        for (text in refused) assertNull(LowercaseUuid.parse(text), text)
    }

    // Base64

    @Test
    fun `long base64 has no line break`() {
        // 60 bytes are 80 characters; android.util.Base64 breaks the line at 76.
        for (count in listOf(57, 58, 60, 80, 1000)) {
            val encoded = Base64.encode(bytes(count, 0xAB))
            assertTrue(encoded.length >= 76)
            assertTrue(encoded.all { it.isLetterOrDigit() || it in "+/=" }, encoded)
            assertTrue(Base64.encodeUrl(bytes(count, 0xFB)).all { it.isLetterOrDigit() || it in "-_" })
        }
        val long = NoteCipher.encrypt(ValidatedNote("title", "x".repeat(10_000)), noteId, userId, keys)
        assertFalse(long.ciphertext.any { it.isWhitespace() })
    }

    @Test
    fun `the two base64 alphabets are not mixed up`() {
        val both = unhex("fbefbeffffff")
        assertEquals("++++////", Base64.encode(both))
        assertEquals("----____", Base64.encodeUrl(both))
        assertNull(Base64.decode("----____"))
        assertContentEquals(both, Base64.decodeUrl("----____"))
        // As the web's fromBase64Url: a length of 4n + 1 is refused, padding is optional.
        assertNull(Base64.decodeUrl("AAAAA"))
        assertContentEquals(ByteArray(1), Base64.decodeUrl("AA"))
        assertContentEquals(ByteArray(1), Base64.decodeUrl("AA=="))
        assertEquals("AA", Base64.encodeUrl(ByteArray(1)))
    }

    // Plaintext and locked notes

    @Test
    fun `a plaintext row is refused, never shown and never locked`() {
        assertPlaintext("no encryption fields", StoredNoteFields(title = "leaked", content = "<p>leaked</p>"))
        assertPlaintext("empty strings", StoredNoteFields("", "", "", "", null, ""))
        assertPlaintext("nothing at all", StoredNoteFields())

        val removals = mapOf<String, StoredNoteFields.() -> StoredNoteFields>(
            "nothing missing" to { this },
            "no payload" to { copy(encryptedPayload = null) },
            "empty payload" to { copy(encryptedPayload = "") },
            "no iv" to { copy(encryptionIv = null) },
            "no version" to { copy(encryptionVersion = null) },
            "newer version" to { copy(encryptionVersion = 2) },
            "no hash" to { copy(contentHash = null) },
            "only a version" to { copy(encryptedPayload = null, encryptionIv = null, contentHash = null) },
            "only a payload" to { copy(encryptionIv = null, encryptionVersion = null, contentHash = null) },
        )
        for ((name, remove) in removals) {
            val row = note.fields().remove()
            assertPlaintext("$name, title", row.copy(title = "leaked"))
            assertPlaintext("$name, content", row.copy(content = "<p>leaked</p>"))
        }
        assertPlaintext("wrong key", note.fields().copy(title = "leaked"), MasterKey.owning(SecureBytes.owning(bytes(64, 7))))
        val wiped = Fixtures.webNoteKeys.apply { wipe() }
        assertPlaintext("wiped key", note.fields().copy(title = "leaked"), wiped)
    }

    @Test
    fun `nothing that holds note text or a key prints it`() {
        val printed = listOf(
            note.fields().copy(title = "leaked"), NoteText("leaked", "leaked"), ReadNote.Opened(NoteText("leaked", "leaked")),
            ValidatedNote("leaked", "leaked"), PassphraseBytes("leaked"), keys, SecureBytes.copying("leaked".toByteArray()),
            KeyCheck.Sealed("leaked", "leaked"), VaultWrap.Wrapped("leaked", "leaked"),
        ).joinToString()
        assertFalse("leaked" in printed, printed)
    }

    @Test
    fun `a half-encrypted row with empty plaintext columns locks`() {
        val removals = listOf<StoredNoteFields.() -> StoredNoteFields>(
            { copy(encryptedPayload = null) },
            { copy(encryptedPayload = "") },
            { copy(encryptionIv = null) },
            { copy(encryptionIv = "") },
            { copy(encryptionVersion = null) },
            { copy(contentHash = null) },
            { copy(contentHash = "") },
            { copy(encryptedPayload = null, encryptionIv = null, contentHash = null) },
            { copy(encryptionIv = null, encryptionVersion = null, contentHash = null) },
            { copy(encryptedPayload = null, encryptionIv = null, encryptionVersion = null) },
        )
        for (empty in listOf("", null)) {
            for ((index, remove) in removals.withIndex()) {
                assertEquals(ReadNote.Locked, read { copy(title = empty, content = empty).remove() }, "removal $index")
            }
        }
    }

    @Test
    fun `ciphertext that will not open locks the note and throws nothing`() {
        assertTrue(read() is ReadNote.Opened)

        assertEquals(ReadNote.Locked, read(MasterKey.owning(SecureBytes.owning(bytes(64, 7)))), "wrong key")
        // The halves of K the wrong way round: the HMAC half is not the note key.
        val swapped = keys.withBytes { it.copyOfRange(32, 64) + it.copyOfRange(0, 32) }
        assertEquals(ReadNote.Locked, read(MasterKey.owning(SecureBytes.owning(swapped))), "swapped halves")

        val sealed = base64(note.text("ciphertext"))
        val iv = base64(note.text("iv"))
        val payloads = listOf(
            flippingBit(note.text("ciphertext"), 0), flippingBit(note.text("ciphertext"), -1),
            Base64.encode(sealed.copyOf(sealed.size - 1)), Base64.encode(sealed.copyOfRange(sealed.size - 16, sealed.size)),
            Base64.encode(sealed.copyOf(15)), "=", "not base64!",
            // The note in the clear, encoded and not.
            Base64.encode(NoteJson.encode("clear title", "<p>clear</p>")), """{"title":"clear title","content":"<p>clear</p>"}""",
            // The IV in front, as CryptoKit's combined form has it.
            Base64.encode(iv + sealed),
        )
        for (payload in payloads) assertEquals(ReadNote.Locked, read { copy(encryptedPayload = payload) }, payload)

        val ivs = listOf(
            flippingBit(note.text("iv"), 0), Base64.encode(iv.copyOf(11)), Base64.encode(iv + 0), Base64.encode(ByteArray(16)), "****",
        )
        for (value in ivs) assertEquals(ReadNote.Locked, read { copy(encryptionIv = value) }, value)
    }

    @Test
    fun `an IV of any length but 12 bytes neither seals nor opens`() {
        // The platform takes these lengths, and another client would not open what they sealed.
        for (length in listOf(1, 8, 11, 13, 16, 32)) {
            val refusals = listOf<(ByteArray) -> ByteArray>(
                { AesGcm.seal(ByteArray(4), bytes(32, 1), it, ByteArray(0)) },
                { AesGcm.open(ByteArray(20), bytes(32, 1), it, ByteArray(0)) },
            ).map { call -> assertFailsWith<AesGcmException>("$length") { call(bytes(length, 2)) }.reason }
            assertEquals(List(2) { AesGcmException.Reason.INVALID_IV_LENGTH }, refusals, "$length")
        }
    }

    @Test
    fun `an unknown note format is not tried`() {
        // The ciphertext would open under format 1.
        for (version in listOf(0, 2, 3, -1, 100)) {
            assertEquals(ReadNote.Locked, read { copy(encryptionVersion = version) }, "$version")
        }
    }

    @Test
    fun `a decrypted blob that is not a note locks`() {
        fun readBlob(blob: ByteArray): ReadNote {
            val iv = bytes(12, 3)
            val sealed = keys.withEncryptionKey { AesGcm.seal(blob, it, iv, NoteCipher.aad(noteId.value, userId.value)) }
            return read { copy(encryptedPayload = Base64.encode(sealed), encryptionIv = Base64.encode(iv)) }
        }
        assertEquals(ReadNote.Opened(NoteText("t", "c")), readBlob("""{"content":"c","later":[1],"title":"t"}""".toByteArray()))

        val blobs = listOf(
            "", "null", "[]", "42", "\"text\"", "{}", """{"title":"only a title"}""", """{"content":"only content"}""",
            """{"title":1,"content":"x"}""", """{"title":"x","content":null}""", """{"title":"x","content":["y"]}""",
            """{"title":bare,"content":"x"}""", """{"title":true,"content":"x"}""",
            """{"title":"x","content":"y"""", """{"title":"x","content":"y"} trailing""", "not json",
            """{"title":"\ud83d","content":"high half"}""", """{"title":"x","content":"\udc00 low half"}""",
            """{"title":"x","content":"\udd11\ud83d swapped"}""",
        )
        for (blob in blobs) assertEquals(ReadNote.Locked, readBlob(blob.toByteArray()), blob)
        assertEquals(ReadNote.Locked, readBlob(unhex("7bfffe7d")), "not UTF-8")
        val badText = "{\"title\":\"".toByteArray() + unhex("ff") + "\",\"content\":\"x\"}".toByteArray()
        assertEquals(ReadNote.Locked, readBlob(badText), "a title that is not UTF-8")
    }

    // Passphrases and key checks

    @Test
    fun `a wrong passphrase fails the key check and opens no wrap`() {
        val account = web.obj("keyChecks").list("vaults").first()
        val vault = account.obj("vault")
        val user = uuid(account.text("userId"))
        val right = account.text("passphrase")
        for (wrong in listOf("$right ", " $right", right.uppercase(Locale.ROOT), right.dropLast(1), "another fake passphrase")) {
            PassphraseBytes(wrong).use { passphrase ->
                // The derivation gives 64 bytes for any passphrase. The key check says they are not K.
                val derived = derivation.legacyMasterKey(passphrase, base64(account.text("legacySalt")))
                assertNotEquals(account.text("masterKeyHex"), derived.hex())
                assertFalse(KeyCheck.verify(derived, vault.text("keyCheck"), vault.text("keyCheckIv"), user, KeyCheckFormat.V2), wrong)

                val kek = derivation.keyEncryptionKey(passphrase, base64(vault.text("kekSalt")))
                assertFailsWith<VaultUnwrapException>(wrong) {
                    VaultWrap.unwrap(vault.text("wrappedKey"), vault.text("wrapIv"), vault.int("wrapVersion"), kek, user)
                }
            }
        }
    }

    @Test
    fun `a passphrase is not trimmed or normalised`() {
        val legacy = web.obj("keys").list("legacy")
        val composed = legacy.first { it.text("name") == "composed-shared-salt" }
        val decomposed = legacy.first { it.text("name") == "decomposed-shared-salt" }
        assertEquals(composed.text("salt"), decomposed.text("salt"))
        assertNotEquals(composed.text("encryptionKeyHex"), decomposed.text("encryptionKeyHex"))
        assertEquals("636166c3a9", PassphraseBytes("caf\u00e9").storage.hex())
        assertEquals("63616665cc81", PassphraseBytes("cafe\u0301").storage.hex())
        assertEquals("20097820", PassphraseBytes(" \tx ").storage.hex())
        // One, two, three and four bytes, from text and from characters.
        val text = "a\u00df\u0baf\ud83d\udd11"
        assertEquals("61c39fe0aeaff09f9491", PassphraseBytes(text).storage.hex())
        assertEquals("61c39fe0aeaff09f9491", PassphraseBytes(text.toCharArray()).storage.hex())
        // A surrogate at the very end, and two high halves before a low one.
        assertEquals("61efbfbd", PassphraseBytes("a\ud83d").storage.hex())
        assertEquals("efbfbdf09f9491", PassphraseBytes("\ud83d\ud83d\udd11").storage.hex())
    }

    @Test
    fun `an empty passphrase, a wrong salt length and a bad cost are refused`() {
        fun refusal(block: () -> Unit) = assertFailsWith<Argon2Exception> { block() }.reason
        val passphrase = PassphraseBytes("fake passphrase")
        val salt = bytes(16, 1)
        assertEquals(Argon2Exception.Reason.EMPTY_PASSPHRASE, refusal { derivation.legacyMasterKey(PassphraseBytes(""), salt) })
        assertEquals(Argon2Exception.Reason.EMPTY_PASSPHRASE, refusal { derivation.keyEncryptionKey(PassphraseBytes(CharArray(0)), salt) })
        for (count in listOf(0, 8, 15, 17, 32)) {
            assertEquals(Argon2Exception.Reason.INVALID_SALT_LENGTH, refusal { derivation.legacyMasterKey(passphrase, bytes(count, 1)) })
            assertEquals(Argon2Exception.Reason.INVALID_SALT_LENGTH, refusal { derivation.keyEncryptionKey(passphrase, bytes(count, 1)) })
        }
        val argon2id = Argon2id(testEngine)
        for (cost in listOf(Argon2Parameters(0, 65_536), Argon2Parameters(3, 7), Argon2Parameters(3, Int.MAX_VALUE), Argon2Parameters(3, -1))) {
            assertEquals(Argon2Exception.Reason.INVALID_PARAMETERS, refusal { argon2id.derive(passphrase, salt, 32, cost) }, "$cost")
        }
        assertEquals(Argon2Exception.Reason.INVALID_OUTPUT_LENGTH, refusal { argon2id.derive(passphrase, salt, 8) })
    }

    @Test
    fun `another cost derives another key`() {
        // 64 KiB is what a library that takes bytes makes of the web's 65536.
        val vector = web.obj("keys").list("legacy").first()
        val expected = vector.text("encryptionKeyHex") + vector.text("hashKeyHex")
        val argon2id = Argon2id(testEngine)
        PassphraseBytes(vector.text("passphrase")).use { passphrase ->
            for (cost in listOf(Argon2Parameters(3, 64), Argon2Parameters(2, 65_536))) {
                assertNotEquals(expected, argon2id.derive(passphrase, base64(vector.text("salt")), 64, cost).hex(), "$cost")
            }
        }
    }

    @Test
    fun `an engine that fails gives no key and is not a wrong passphrase`() {
        val salt = bytes(16, 1)
        val engines = listOf(
            Argon2Engine { _, _, _, _ -> throw IllegalStateException("no library") },
            Argon2Engine { _, _, _, _ -> throw OutOfMemoryError() },
            Argon2Engine { _, _, _, _ -> ByteArray(16) },
        )
        for (engine in engines) {
            val refusal = assertFailsWith<Argon2Exception> { KeyDerivation(engine).legacyMasterKey(PassphraseBytes("fake"), salt) }
            assertEquals(Argon2Exception.Reason.DERIVATION_FAILED, refusal.reason)
        }
    }

    @Test
    fun `the engine's copy of the passphrase is zeroed`() {
        var seen: ByteArray? = null
        val engine = Argon2Engine { passphrase, _, _, outputBytes ->
            seen = passphrase
            assertEquals("fake", passphrase.decodeToString())
            ByteArray(outputBytes)
        }
        KeyDerivation(engine).legacyMasterKey(PassphraseBytes("fake"), bytes(16, 1))
        assertContentEquals(ByteArray(4), seen)
    }

    @Test
    fun `a vault with keyCheckVersion 1 verifies with format v2 and not as v1`() {
        val account = web.obj("keyChecks").list("vaults").first()
        val vault = account.obj("vault")
        val k = masterKey(account.text("masterKeyHex"))
        assertEquals(1, vault.int("keyCheckVersion"))
        fun verify(format: KeyCheckFormat) =
            KeyCheck.verify(k, vault.text("keyCheck"), vault.text("keyCheckIv"), uuid(account.text("userId")), format)
        assertTrue(verify(KeyCheckFormat.ofVaultKeyCheck(1)))
        assertFalse(verify(KeyCheckFormat.V1))
        for (generation in listOf(2, 3, 50)) assertEquals(KeyCheckFormat.V2, KeyCheckFormat.ofVaultKeyCheck(generation))
    }

    @OptIn(ExperimentalSerializationApi::class)
    @Test
    fun `an unknown encryption_key_check_version gives no format`() {
        fun format(json: String) = KeyCheckFormat.ofLegacyKeyCheck(Json.parseToJsonElement("[$json]").jsonArray.single())
        // JavaScript has one number type.
        assertEquals(KeyCheckFormat.V1, format("1.0"))
        assertEquals(KeyCheckFormat.V2, format("20e-1"))
        val unknown = listOf(
            "3", "\"3\"", "0", "-1", "1.5", "true", "false", "\"true\"", "\"\"", "\" 1\"", "\"01\"", "\"1.0\"", "\"v2\"",
            "\"\uFF11\"", "[1]", "{\"version\":2}", "1e999",
        )
        for (json in unknown) assertNull(format(json), json)
        // What toDouble() reads and JSON does not.
        for (text in listOf("1f", "2d", "0x1p0", "NaN", "01", "+1")) {
            assertNull(KeyCheckFormat.ofLegacyKeyCheck(JsonUnquotedLiteral(text)), text)
        }
    }

    @Test
    fun `a key check does not verify for another user, key, format or changed bytes`() {
        for (check in web.obj("keyChecks").list("sealed")) {
            val key = unhex(check.text("encryptionKeyHex"))
            val format = KeyCheckFormat.entries.single { it.number == check.int("format") }
            val other = KeyCheckFormat.entries.single { it != format }
            assertTrue(KeyCheck.verify(key, check.text("keyCheck"), check.text("keyCheckIv"), uuid(check.text("userId")), format))
            assertFalse(KeyCheck.verify(key, check.text("keyCheck"), check.text("keyCheckIv"), uuid(check.text("userId")), other), check.text("name"))
        }

        val check = web.obj("keyChecks").list("sealed").first { it.text("name") == "v2" }
        val rightKey = unhex(check.text("encryptionKeyHex"))
        val rightUser = uuid(check.text("userId"))
        val rightBlob = check.text("keyCheck")
        val rightIv = check.text("keyCheckIv")
        fun verify(blob: String = rightBlob, iv: String = rightIv, user: LowercaseUuid = rightUser, key: ByteArray = rightKey) =
            KeyCheck.verify(key, blob, iv, user, KeyCheckFormat.V2)
        assertTrue(verify())
        assertFalse(verify(user = otherUser))
        assertFalse(verify(key = bytes(32, 9)))
        // 16 bytes are a valid AES-128 key, so the platform would accept the length.
        assertFalse(verify(key = rightKey.copyOf(16)))
        for (changed in listOf(flippingBit(rightBlob, 0), flippingBit(rightBlob, -1), rightBlob.dropLast(4), "", "not base64!")) assertFalse(verify(blob = changed), changed)
        for (changed in listOf(flippingBit(rightIv, 0), "", Base64.encode(ByteArray(16)))) assertFalse(verify(iv = changed), changed)

        // The right key and AAD around another text.
        val fixedIv = bytes(12, 5)
        val other = AesGcm.seal("yidhan-key-check-v2".toByteArray(), rightKey, fixedIv, KeyCheck.aad(rightUser, KeyCheckFormat.V2))
        assertFalse(verify(blob = Base64.encode(other), iv = Base64.encode(fixedIv)))
    }

    @Test
    fun `a key check is under K and never under the KEK`() {
        val account = web.obj("keyChecks").list("vaults").first()
        val vault = account.obj("vault")
        val kek = derivation.keyEncryptionKey(PassphraseBytes(account.text("passphrase")), base64(vault.text("kekSalt")))
        assertFalse(kek.withBytes { KeyCheck.verify(it, vault.text("keyCheck"), vault.text("keyCheckIv"), uuid(account.text("userId")), KeyCheckFormat.V2) })
    }

    // Vault wrap

    @Test
    fun `a wrap does not open for another user, version, KEK or changed bytes`() {
        val wrap = web.obj("keys").list("vaultWrap").first { it.text("name") == "later-wrap" }
        val rightKey = wrap.text("wrappedKey")
        val rightIv = wrap.text("wrapIv")
        val rightVersion = wrap.int("wrapVersion")
        val rightKek = SecureBytes.owning(unhex(wrap.text("kekHex")))
        val rightUser = uuid(wrap.text("userId"))
        fun unwrap(
            key: String = rightKey,
            iv: String = rightIv,
            version: Int = rightVersion,
            kek: SecureBytes = rightKek,
            user: LowercaseUuid = rightUser,
        ) = VaultWrap.unwrap(key, iv, version, kek, user)
        assertEquals(wrap.text("masterKeyHex"), unwrap().hex())

        val refused = listOf<() -> MasterKey>(
            { unwrap(user = otherUser) },
            // A replaced wrap cannot be passed off as the current one, or the reverse.
            { unwrap(version = rightVersion - 1) },
            { unwrap(version = rightVersion + 1) },
            { unwrap(version = 0) },
            { unwrap(kek = SecureBytes.owning(bytes(32, 2))) },
            { unwrap(kek = SecureBytes.owning(unhex(wrap.text("kekHex")).copyOf(16))) },
            { unwrap(key = flippingBit(rightKey, 0)) },
            { unwrap(key = flippingBit(rightKey, -1)) },
            { unwrap(iv = flippingBit(rightIv, 11)) },
            { unwrap(key = "not base64!") },
            { unwrap(iv = "") },
        )
        for ((index, attempt) in refused.withIndex()) assertFailsWith<VaultUnwrapException>("case $index") { attempt() }

        // A wrap that opens to something that is not 64 bytes is not a key.
        val iv = bytes(12, 4)
        for (count in listOf(0, 32, 63, 65)) {
            val sealed = rightKek.withBytes { AesGcm.seal(bytes(count, 1), it, iv, VaultWrap.aad(rightUser, rightVersion)) }
            assertFailsWith<VaultUnwrapException>("$count bytes") { unwrap(key = Base64.encode(sealed), iv = Base64.encode(iv)) }
            assertFailsWith<IllegalArgumentException>("$count bytes") { MasterKey.owning(SecureBytes.owning(bytes(count, 1))) }
        }
        assertFailsWith<IllegalArgumentException> { VaultWrap.wrap(keys, rightKek, rightUser, 0) }
    }

    // Randomness and limits

    @Test
    fun `public encryption draws a fresh IV every time`() {
        val same = ValidatedNote("same", "<p>same</p>")
        val kek = SecureBytes.owning(bytes(32, 6))
        val ivs = HashSet<String>()
        repeat(64) {
            ivs += NoteCipher.encrypt(same, noteId, userId, keys).iv
            ivs += KeyCheck.create(keys, userId).keyCheckIv
            ivs += VaultWrap.wrap(keys, kek, userId, 1).wrapIv
        }
        assertEquals(64 * 3, ivs.size)
        assertTrue(ivs.all { base64(it).size == 12 })
    }

    @Test
    fun `a note the web or the phones could not read back cannot be encrypted`() {
        fun refusal(title: String, content: String) = assertFailsWith<NoteValidationException> { ValidatedNote(title, content) }.reason
        assertEquals(NoteValidationException.Reason.TITLE_TOO_LONG, refusal("a".repeat(201), ""))
        // 101 emoji are 202 code units. Counting code points would let them through.
        assertEquals(NoteValidationException.Reason.TITLE_TOO_LONG, refusal("\ud83d\ude00".repeat(101), ""))
        assertEquals(NoteValidationException.Reason.CONTENT_TOO_LONG, refusal("", "a".repeat(500_001)))
        assertEquals(NoteValidationException.Reason.UNPAIRED_SURROGATE, refusal("half \ud83d", ""))
        assertEquals(NoteValidationException.Reason.UNPAIRED_SURROGATE, refusal("", "<p>\udc00</p>"))
        assertEquals("\ud83d\ude00", ValidatedNote("\ud83d\ude00", "\ud83d\ude00").title)
    }

    @Test
    fun `Kotlin's trim would not match the web`() {
        // Why the trim is written by hand.
        for (title in listOf("\u001ctitle\u001f", "\ufefftitle")) {
            assertNotEquals(title.trim(), NoteValidation.validatedTitle(title))
        }
    }
}
