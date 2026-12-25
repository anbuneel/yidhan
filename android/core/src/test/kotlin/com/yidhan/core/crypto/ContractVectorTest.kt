package com.yidhan.core.crypto

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotEquals
import kotlin.test.assertTrue

/**
 * Every web vector (`scripts/crypto-vectors.mjs`) and every Swift vector
 * (`SwiftVectorTests.swift`) for the wire format, keys, key checks and notes, opened and
 * re-derived here. The IVs are in the files, so sealing again must give the same bytes.
 */
class ContractVectorTest {
    private val web = Fixtures.web
    private val swift = Fixtures.swift

    /** The parts both files hold in the same shape. */
    private val both = listOf("web" to web, "swift" to swift)

    @Test
    fun `the files hold every part`() {
        // A floor, so a file that lost its vectors fails instead of passing on nothing.
        val floors = listOf(
            Triple(web.obj("wireFormat").list("base64Decode"), 41, "web base64 decode"),
            Triple(web.obj("wireFormat").list("base64Encode"), 12, "web base64 encode"),
            Triple(web.obj("keys").list("legacy"), 7, "web legacy keys"),
            Triple(web.obj("keys").list("kek"), 3, "web KEKs"),
            Triple(web.obj("keys").list("vaultWrap"), 3, "web wraps"),
            Triple(web.obj("keys").list("unpairedSurrogate"), 3, "web surrogate passphrases"),
            Triple(web.obj("keyChecks").list("sealed"), 3, "web key checks"),
            Triple(web.obj("keyChecks").list("legacyVersions"), 21, "web key check versions"),
            Triple(web.obj("keyChecks").list("vaults"), 1, "web vaults"),
            Triple(web.obj("notes").list("encrypted"), 14, "web notes"),
            Triple(web.obj("notes").list("loneSurrogate"), 2, "web surrogate notes"),
            Triple(web.obj("notes").list("titles"), 32, "web titles"),
            Triple(web.obj("notes").list("contentLengths"), 5, "web content lengths"),
            Triple(swift.obj("wireFormat").list("base64"), 14, "Swift base64"),
            Triple(swift.obj("keys").list("legacy"), 4, "Swift legacy keys"),
            Triple(swift.obj("keys").list("kek"), 2, "Swift KEKs"),
            Triple(swift.obj("keys").list("vaultWrap"), 3, "Swift wraps"),
            Triple(swift.obj("keyChecks").list("sealed"), 2, "Swift key checks"),
            Triple(swift.obj("keyChecks").list("legacyVersions"), 21, "Swift key check versions"),
            Triple(swift.obj("notes").list("encrypted"), 14, "Swift notes"),
            Triple(swift.obj("notes").list("titles"), 32, "Swift titles"),
        )
        for ((entries, floor, name) in floors) assertTrue(entries.size >= floor, "$name: ${entries.size}")
        println("Contract vectors checked: ${floors.sumOf { it.first.size }}")
    }

    @Test
    fun `parameters match the web`() {
        val parameters = web.obj("parameters")
        val argon2 = parameters.obj("argon2")
        assertEquals("KiB", argon2.text("memorySizeUnit"))
        assertEquals(Argon2Parameters(argon2.int("iterations"), argon2.int("memorySize")), Argon2Parameters.ACCOUNT)
        assertEquals(1, argon2.int("parallelism"))
        assertEquals(MasterKey.BYTES, argon2.int("hashLength"))
        assertEquals(AesGcm.KEY_BYTES, argon2.int("kekHashLength"))
        assertEquals(NoteCipher.ENCRYPTION_VERSION, parameters.int("encryptionVersion"))
        assertEquals(KeyCheckFormat.CURRENT.number, parameters.int("keyCheckFormat"))
        assertEquals(NoteValidation.MAX_TITLE_LENGTH, web.obj("notes").int("maxTitleUtf16Length"))
        assertEquals(NoteValidation.MAX_CONTENT_LENGTH, web.obj("notes").int("maxContentUtf16Length"))
    }

    // Wire format

    @Test
    fun `base64 decodes as atob does`() {
        for (vector in web.obj("wireFormat").list("base64Decode")) {
            assertEquals(vector.textOrNull("bytesHex"), Base64.decode(vector.text("input"))?.hex(), "\"${vector.text("input")}\"")
        }
    }

    @Test
    fun `base64 encodes as the web and Swift do`() {
        for (vector in web.obj("wireFormat").list("base64Encode") + swift.obj("wireFormat").list("base64")) {
            assertEquals(vector.text("encoded"), Base64.encode(unhex(vector.text("bytesHex"))))
            assertEquals(vector.text("bytesHex"), base64(vector.text("encoded")).hex())
        }
    }

    @Test
    fun `base64url matches the share keys the web and Swift wrote`() {
        for ((name, file) in both) {
            for (letter in file.obj("letters").list("letters")) {
                assertEquals(letter.text("keyFragment"), Base64.encodeUrl(unhex(letter.text("keyHex"))), name)
                assertEquals(letter.text("keyHex"), Base64.decodeUrl(letter.text("keyFragment"))?.hex(), name)
                assertEquals(16, Base64.decodeUrl(letter.text("token"))?.size, name)
            }
        }
    }

    // Keys

    @Test
    fun `the legacy derivation matches`() {
        for ((file, vectors) in both) {
            for (vector in vectors.obj("keys").list("legacy")) {
                val name = "$file ${vector.text("name")}"
                PassphraseBytes(vector.text("passphrase")).use { passphrase ->
                    assertEquals(vector.text("passphraseUtf8Hex"), passphrase.storage.hex(), name)
                    val keys = derivation.legacyMasterKey(passphrase, base64(vector.text("salt")))
                    assertEquals(vector.text("encryptionKeyHex"), keys.withEncryptionKey { it.hex() }, name)
                    assertEquals(vector.text("hashKeyHex"), keys.withHashKey { it.hex() }, name)
                    assertEquals(vector.text("encryptionKeyHex") + vector.text("hashKeyHex"), keys.hex(), name)
                }
            }
        }
    }

    @Test
    fun `the KEK derivation matches`() {
        for ((file, vectors) in both) {
            for (vector in vectors.obj("keys").list("kek")) {
                val name = "$file ${vector.text("name")}"
                PassphraseBytes(vector.text("passphrase").toCharArray()).use { passphrase ->
                    assertEquals(vector.text("passphraseUtf8Hex"), passphrase.storage.hex(), name)
                    val kek = derivation.keyEncryptionKey(passphrase, base64(vector.text("kekSalt")))
                    assertEquals(vector.text("kekHex"), kek.hex(), name)
                }
            }
        }
    }

    @Test
    fun `a passphrase with an unpaired surrogate derives what the web derives`() {
        for (vector in web.obj("keys").list("unpairedSurrogate")) {
            val name = vector.text("name")
            val text = utf16(vector.text("passphraseUtf16Hex"))
            assertTrue(text.hasUnpairedSurrogate(), name)
            // The JVM's own encoder writes "?", another passphrase.
            assertNotEquals(vector.text("passphraseUtf8Hex"), text.toByteArray().hex(), name)
            PassphraseBytes(text).use { passphrase ->
                assertEquals(vector.text("passphraseUtf8Hex"), passphrase.storage.hex(), name)
                val keys = derivation.legacyMasterKey(passphrase, base64(vector.text("salt")))
                assertEquals(vector.text("encryptionKeyHex") + vector.text("hashKeyHex"), keys.hex(), name)
            }
        }
    }

    @Test
    fun `a vault wrap opens, and wraps again to the same bytes`() {
        for ((file, vectors) in both) {
            for (vector in vectors.obj("keys").list("vaultWrap")) {
                val name = "$file ${vector.text("name")}"
                val kek = SecureBytes.owning(unhex(vector.text("kekHex")))
                val userId = uuid(vector.text("userId"))
                val version = vector.int("wrapVersion")
                val keys = VaultWrap.unwrap(vector.text("wrappedKey"), vector.text("wrapIv"), version, kek, userId)
                assertEquals(vector.text("masterKeyHex"), keys.hex(), name)

                val again = VaultWrap.wrap(keys, kek, userId, version, base64(vector.text("wrapIv")))
                assertEquals(VaultWrap.Wrapped(vector.text("wrappedKey"), vector.text("wrapIv")), again, name)
                // ciphertext || tag with no nonce in front: 64 + 16 bytes.
                assertEquals(80, base64(again.wrappedKey).size)
            }
        }
    }

    // Key checks

    @Test
    fun `key checks verify, and are made again to the same bytes`() {
        for ((file, vectors) in both) {
            for (vector in vectors.obj("keyChecks").list("sealed")) {
                val name = "$file ${vector.text("name")}"
                val key = unhex(vector.text("encryptionKeyHex"))
                val userId = uuid(vector.text("userId"))
                val format = KeyCheckFormat.entries.single { it.number == vector.int("format") }
                assertTrue(KeyCheck.verify(key, vector.text("keyCheck"), vector.text("keyCheckIv"), userId, format), name)

                // New key checks are always the current format, so only those can be made again.
                if (format == KeyCheckFormat.CURRENT) {
                    val again = KeyCheck.create(key, userId, base64(vector.text("keyCheckIv")))
                    assertEquals(KeyCheck.Sealed(vector.text("keyCheck"), vector.text("keyCheckIv")), again, name)
                    assertEquals(KeyCheckFormat.V2, again.format)
                }
            }
        }
    }

    @Test
    fun `encryption_key_check_version reads as on the web and in Swift`() {
        for ((file, vectors) in both) {
            for (vector in vectors.obj("keyChecks").list("legacyVersions")) {
                val format = KeyCheckFormat.ofLegacyKeyCheck(vector.storedVersion())
                assertEquals(vector.intOrNull("format"), format?.number, "$file ${vector.text("name")}")
            }
        }
    }

    @Test
    fun `a vault the web built opens from its passphrase`() {
        for (account in web.obj("keyChecks").list("vaults")) {
            val vault = account.obj("vault")
            val userId = uuid(account.text("userId"))
            PassphraseBytes(account.text("passphrase")).use { passphrase ->
                val kek = derivation.keyEncryptionKey(passphrase, base64(vault.text("kekSalt")))
                val keys = VaultWrap.unwrap(vault.text("wrappedKey"), vault.text("wrapIv"), vault.int("wrapVersion"), kek, userId)
                assertEquals(account.text("masterKeyHex"), keys.hex())
                // A migrated vault adopts the legacy K.
                assertTrue(derivation.legacyMasterKey(passphrase, base64(account.text("legacySalt"))).sameKeyAs(keys))

                val format = KeyCheckFormat.ofVaultKeyCheck(vault.int("keyCheckVersion"))
                assertTrue(KeyCheck.verify(keys, vault.text("keyCheck"), vault.text("keyCheckIv"), userId, format))
                val legacy = account.obj("legacyKeyCheck")
                assertTrue(
                    KeyCheck.verify(
                        keys,
                        legacy.text("encryption_key_check"),
                        legacy.text("encryption_key_check_iv"),
                        userId,
                        checkNotNull(KeyCheckFormat.ofLegacyKeyCheck(legacy["encryption_key_check_version"])),
                    ),
                )
            }
        }
    }

    // Notes

    @Test
    fun `notes open to their text, and their JSON and hash match`() {
        for ((file, vectors) in both) {
            val keys = masterKey(vectors.obj("notes").text("masterKeyHex"))
            for (note in vectors.obj("notes").list("encrypted")) {
                val name = "$file ${note.text("name")}"
                val text = NoteText(note.text("title"), note.text("content"))
                val noteId = uuid(note.text("noteId"))
                val userId = uuid(note.text("userId"))
                assertEquals(text, NoteCipher.decrypt(note.text("ciphertext"), note.text("iv"), noteId, userId, keys), name)
                assertEquals(ReadNote.Opened(text), NoteCipher.read(note.fields(), noteId, userId, keys), name)
                assertEquals(note.text("plaintextJsonHex"), NoteJson.encode(text.title, text.content).hex(), name)
                assertEquals(note.text("contentHash"), NoteCipher.contentHash(text.title, text.content, keys), name)
            }
        }
    }

    @Test
    fun `notes encrypt again to the same bytes`() {
        for ((file, vectors) in both) {
            val keys = masterKey(vectors.obj("notes").text("masterKeyHex"))
            for (note in vectors.obj("notes").list("encrypted")) {
                val name = "$file ${note.text("name")}"
                val validated = ValidatedNote(note.text("title"), note.text("content"))
                if (validated.title != note.text("title")) {
                    // The web's encryptNote does not trim; its callers do.
                    assertEquals("web untrimmed-title", name)
                    continue
                }
                val expected = EncryptedNote(note.text("ciphertext"), note.text("iv"), note.text("contentHash"), note.int("version"))
                val again = NoteCipher.encrypt(validated, uuid(note.text("noteId")), uuid(note.text("userId")), keys, base64(note.text("iv")))
                assertEquals(expected, again, name)
            }
        }
    }

    @Test
    fun `a web note with an unpaired surrogate reads as locked, and its JSON and hash match`() {
        val keys = Fixtures.webNoteKeys
        for (note in web.obj("notes").list("loneSurrogate")) {
            val name = note.text("name")
            val noteId = uuid(note.text("noteId"))
            val userId = uuid(note.text("userId"))
            assertEquals(ReadNote.Locked, NoteCipher.read(note.fields(), noteId, userId, keys), name)

            // The ciphertext is sound: it opens to the bytes the web encrypted.
            val json = keys.withEncryptionKey {
                AesGcm.open(base64(note.text("ciphertext")), it, base64(note.text("iv")), NoteCipher.aad(noteId.value, userId.value))
            }
            assertEquals(note.text("plaintextJsonHex"), json.hex(), name)

            val title = utf16(note.text("titleUtf16Hex"))
            val content = utf16(note.text("contentUtf16Hex"))
            assertEquals(note.text("plaintextJsonHex"), NoteJson.encode(title, content).hex(), name)
            assertEquals(note.text("contentHash"), NoteCipher.contentHash(title, content, keys), name)
        }
    }

    @Test
    fun `the title rule matches`() {
        for ((file, vectors) in both) {
            for (vector in vectors.obj("notes").list("titles")) {
                val name = "$file ${vector.text("name")}"
                val input = vector.text("input")
                val expected = vector.textOrNull("output")
                if (expected == null) {
                    val refusal = assertFailsWith<NoteValidationException>(name) { NoteValidation.validatedTitle(input) }
                    assertEquals(NoteValidationException.Reason.TITLE_TOO_LONG, refusal.reason)
                } else {
                    assertEquals(expected, NoteValidation.validatedTitle(input), name)
                }
            }
        }
        for (vector in web.obj("notes").list("titles")) {
            assertEquals(vector.int("inputUtf16Length"), vector.text("input").length, vector.text("name"))
        }
    }

    @Test
    fun `the content cap matches the web`() {
        for (vector in web.obj("notes").list("contentLengths")) {
            val content = vector.text("unit").repeat(vector.int("count"))
            assertEquals(vector.int("utf16Length"), content.length)
            val accepted = runCatching { NoteValidation.checkContentLength(content) }.isSuccess
            assertEquals(vector.flag("accepted"), accepted, vector.text("name"))
        }
    }
}
