package com.yidhan.app.crypto

import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.ReadNote
import com.yidhan.core.crypto.SecureBytes
import com.yidhan.core.crypto.StoredNoteFields
import com.yidhan.core.crypto.ValidatedNote
import com.yidhan.core.crypto.VaultWrap
import com.yidhan.core.crypto.fields
import com.yidhan.core.crypto.flippingBit
import com.yidhan.core.crypto.int
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.masterKey
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.unhex
import com.yidhan.core.crypto.uuid
import com.yidhan.core.vault.AccountMetadata
import com.yidhan.core.vault.PassphraseUnlock
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject

/**
 * The web's vectors on Android's own AES-GCM and HMAC. `core`'s tests check the same ones on
 * the JVM, which is another implementation of both.
 */
class AndroidCryptoTest {
    private val notes = webVectors.obj("notes")
    private val keys = masterKey(notes.text("masterKeyHex"))
    private val plain = notes.list("encrypted").first { it.text("name") == "plain" }

    private fun JsonObject.read(fields: StoredNoteFields = fields(), user: String = text("userId"), keys: MasterKey = this@AndroidCryptoTest.keys) =
        NoteCipher.read(fields, uuid(text("noteId")), uuid(user), keys)

    @Test
    fun aNoteThatShouldNotOpenDoesNot() {
        val fields = plain.fields()
        assertIs<ReadNote.Opened>(plain.read())
        assertEquals(ReadNote.Locked, plain.read(user = "0a0b0c0d-1111-4222-8333-44445555ffff"))
        assertEquals(ReadNote.Locked, plain.read(keys = masterKey("07".repeat(64))))
        for (index in listOf(0, -1)) {
            assertEquals(ReadNote.Locked, plain.read(fields.copy(encryptedPayload = flippingBit(plain.text("ciphertext"), index))), "$index")
        }
        for (length in listOf(11, 13, 16)) {
            assertEquals(ReadNote.Locked, plain.read(fields.copy(encryptionIv = Base64.encode(ByteArray(length)))), "IV of $length")
        }
        val wiped = keys.copy().apply { wipe() }
        assertFailsWith<KeyWipedException> { plain.read(keys = wiped) }
    }

    @Test
    fun everyWebNoteOpensAndHashesTheSame() {
        val all = notes.list("encrypted")
        assertTrue(all.size >= 14)
        for (note in all) {
            val text = NoteText(note.text("title"), note.text("content"))
            assertEquals(ReadNote.Opened(text), note.read(), note.text("name"))
            assertEquals(note.text("contentHash"), NoteCipher.contentHash(text.title, text.content, keys), note.text("name"))
        }
    }

    /** The cipher that opened the web's bytes opens these, so the web can too. */
    @Test
    fun aNoteSealedHereOpensAgain() {
        for (note in notes.list("encrypted")) {
            val text = ValidatedNote(note.text("title"), note.text("content"))
            val sealed = NoteCipher.encrypt(text, uuid(note.text("noteId")), uuid(note.text("userId")), keys)
            val fields = StoredNoteFields("", "", sealed.ciphertext, sealed.iv, sealed.version, sealed.contentHash)
            assertEquals(ReadNote.Opened(NoteText(text.title, text.content)), note.read(fields), note.text("name"))
        }
    }

    @Test
    fun everyVaultWrapOpensAndWrapsAgain() {
        for (vector in webVectors.obj("keys").list("vaultWrap")) {
            val kek = SecureBytes.owning(unhex(vector.text("kekHex")))
            val userId = uuid(vector.text("userId"))
            val version = vector.int("wrapVersion")
            val master = masterKey(vector.text("masterKeyHex"))
            assertTrue(VaultWrap.unwrap(vector.text("wrappedKey"), vector.text("wrapIv"), version, kek, userId).sameKeyAs(master), vector.text("name"))
            val again = VaultWrap.wrap(master, kek, userId, version)
            assertTrue(VaultWrap.unwrap(again.wrappedKey, again.wrapIv, version, kek, userId).sameKeyAs(master), vector.text("name"))
        }
    }

    /** The whole unlock as the app runs it: native Argon2id, both derivations, both key-check formats. */
    @Test
    fun everyWebAccountUnlocksToTheWebsKey() = runBlocking {
        val unlock = PassphraseUnlock(KeyDerivation(NativeArgon2()))
        var opened = 0
        for (vector in webVectors.obj("vault").list("accounts")) {
            val account = AccountMetadata(uuid(vector.text("userId")), vector.obj("metadata"))
            for (attempt in vector.list("attempts").filter { it.text("result") == "unlocked" }) {
                assertIs<PassphraseUnlock.Unlocked>(unlock.unlock(attempt.text("passphrase").toCharArray(), account), vector.text("name")).use {
                    assertTrue(it.keys.sameKeyAs(masterKey(attempt.text("masterKeyHex"))), vector.text("name"))
                }
                opened++
            }
        }
        assertTrue(opened >= 15, "$opened")
    }
}
