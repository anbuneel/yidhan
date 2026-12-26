package com.yidhan.core.crypto

import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** After a wipe a key opens nothing, checks nothing and encrypts nothing. */
class KeyMemoryTest {
    private val note = Fixtures.webNote("plain")
    private val noteId = uuid(note.text("noteId"))
    private val userId = uuid(note.text("userId"))

    @Test
    fun `a wipe zeroes the bytes and every read throws`() {
        val memory = SecureBytes.copying(bytes(32, 5))
        val raw = memory.rawForTesting()
        assertContentEquals(bytes(32, 5), raw)
        memory.wipe()
        memory.wipe()
        assertTrue(memory.isWiped)
        assertContentEquals(ByteArray(32), raw)
        assertFailsWith<KeyWipedException> { memory.withBytes { it.size } }
        assertFailsWith<KeyWipedException> { memory.copy() }
    }

    @Test
    fun `owning takes the array over and copying does not`() {
        val source = bytes(4, 1)
        SecureBytes.copying(source).wipe()
        assertContentEquals(bytes(4, 1), source)
        SecureBytes.owning(source).wipe()
        assertContentEquals(ByteArray(4), source)
    }

    @Test
    fun `a wiped master key does nothing`() {
        val keys = Fixtures.webNoteKeys
        val raw = keys.rawForTesting()
        val check = KeyCheck.create(keys, userId)
        assertTrue(KeyCheck.verify(keys, check.keyCheck, check.keyCheckIv, userId, check.format))
        keys.wipe()

        assertTrue(keys.isWiped)
        assertContentEquals(ByteArray(64), raw)
        // Not a locked note: the note is fine, and the reader is gone.
        assertFailsWith<KeyWipedException> { NoteCipher.read(note.fields(), noteId, userId, keys) }
        assertFailsWith<KeyWipedException> { NoteCipher.decrypt(note.text("ciphertext"), note.text("iv"), noteId, userId, keys) }
        assertFalse(KeyCheck.verify(keys, check.keyCheck, check.keyCheckIv, userId, check.format))
        assertFailsWith<KeyWipedException> { NoteCipher.encrypt(ValidatedNote("a", "b"), noteId, userId, keys) }
        assertFailsWith<KeyWipedException> { NoteCipher.contentHash("a", "b", keys) }
        assertFailsWith<KeyWipedException> { KeyCheck.create(keys, userId) }
        assertFailsWith<KeyWipedException> { VaultWrap.wrap(keys, SecureBytes.owning(bytes(32, 1)), userId, 1) }
        assertFailsWith<KeyWipedException> { keys.copy() }
        assertFalse(keys.sameKeyAs(keys))
    }

    @Test
    fun `a zeroed key does not encrypt under 64 zero bytes`() {
        // The web's own hazard: a copy taken after a lock is all zeros and still works.
        val keys = Fixtures.webNoteKeys.apply { wipe() }
        val result = runCatching { NoteCipher.encrypt(ValidatedNote("a", "b"), noteId, userId, keys) }
        assertTrue(result.exceptionOrNull() is KeyWipedException)
    }

    @Test
    fun `wiping one copy leaves the other`() {
        val keys = Fixtures.webNoteKeys
        val copy = keys.copy()
        assertTrue(copy.sameKeyAs(keys))
        copy.wipe()
        assertTrue(NoteCipher.read(note.fields(), noteId, userId, keys) is ReadNote.Opened)
        assertFalse(copy.sameKeyAs(keys))
        assertFalse(keys.sameKeyAs(copy))
    }

    @Test
    fun `the key halves handed out are zeroed after use, also when the use fails`() {
        val keys = Fixtures.webNoteKeys
        lateinit var half: ByteArray
        keys.withEncryptionKey { half = it }
        assertContentEquals(ByteArray(32), half)
        assertFailsWith<IllegalStateException> {
            keys.withHashKey {
                half = it
                assertFalse(it.all { byte -> byte == 0.toByte() })
                error("fails")
            }
        }
        assertContentEquals(ByteArray(32), half)
        assertFalse(keys.isWiped)
    }

    @Test
    fun `a key wiped while it was in use gives no result`() {
        for (withHalf in listOf<MasterKey.((ByteArray) -> String) -> String>({ withEncryptionKey(it) }, { withHashKey(it) })) {
            val keys = Fixtures.webNoteKeys
            assertEquals("read", keys.withHalf { "read" })
            // A lock on another thread, after the half was copied out and before the text came back.
            assertFailsWith<KeyWipedException> {
                keys.withHalf {
                    keys.wipe()
                    "read"
                }
            }
        }
    }

    @Test
    fun `comparing two keys from two threads does not deadlock`() {
        val first = SecureBytes.owning(bytes(64, 1))
        val second = SecureBytes.owning(bytes(64, 1))
        val threads = listOf(first to second, second to first).map { (a, b) ->
            thread(isDaemon = true) { repeat(20_000) { check(a.contentEquals(b)) } }
        }
        for (thread in threads) {
            thread.join(20_000)
            assertFalse(thread.isAlive, "deadlock")
        }
        assertFalse(first.contentEquals(SecureBytes.owning(bytes(64, 2))))
        assertFalse(first.contentEquals(SecureBytes.owning(bytes(63, 1))))
    }

    @Test
    fun `a passphrase is wiped by use`() {
        val passphrase = PassphraseBytes("fake")
        passphrase.use { }
        assertFailsWith<KeyWipedException> { derivation.legacyMasterKey(passphrase, bytes(16, 1)) }
    }
}
