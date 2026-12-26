package com.yidhan.core.store

import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.ReadNote
import com.yidhan.core.crypto.StoredNoteFields
import com.yidhan.core.session.HeldKeys
import java.util.Base64
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

/** The sealed words of a note that could not be saved. */
class KeptWordsTest {
    private val held = HeldKeys(fakeKey(), ownUser)
    private val words = KeptWords(noteOne, NoteText("Fake \"title\" தமிழ்", "<p>a \\ b\u0007 😀</p>"), basedOn = "fake hash")

    @Test
    fun `nothing opens with another key, for another user, changed, cut short or as a note`() {
        val sealed = words.seal(held)
        assertNull(KeptWords.open(sealed, HeldKeys(fakeKey(8), ownUser)))
        assertNull(KeptWords.open(sealed, HeldKeys(fakeKey(), stranger)))
        for (length in listOf(0, 5, 12, 27, sealed.size - 1)) assertNull(KeptWords.open(sealed.copyOf(length), held))
        for (byte in listOf(0, 12, sealed.size - 1)) {
            assertNull(KeptWords.open(sealed.copyOf().also { it[byte] = (it[byte] + 1).toByte() }, held))
        }
        val base64 = Base64.getEncoder()
        val asNote = StoredNoteFields(
            encryptedPayload = base64.encodeToString(sealed.copyOfRange(12, sealed.size)), encryptionIv = base64.encodeToString(sealed.copyOf(12)),
            encryptionVersion = 1, contentHash = "fake hash",
        )
        assertEquals(ReadNote.Locked, NoteCipher.read(asNote, noteOne, ownUser, held.keys))
    }

    @Test
    fun `a note does not open as kept words`() {
        val note = storedFields("T", "<p>x</p>", noteOne, held)
        val sealed = Base64.getDecoder().run { decode(note.encryptionIv) + decode(note.encryptedPayload) }
        assertNull(KeptWords.open(sealed, held))
    }

    @Test
    fun `a wiped key seals and opens nothing`() {
        val sealed = words.seal(held)
        val wiped = HeldKeys(fakeKey().also { it.wipe() }, ownUser)
        assertFailsWith<KeyWipedException> { words.seal(wiped) }
        assertFailsWith<KeyWipedException> { KeptWords.open(sealed, wiped) }
    }

    @Test
    fun `the words, their note and the version they were written over come back, and the file shows none of them`() {
        for (kept in listOf(words, KeptWords(noteTwo, NoteText("", ""), basedOn = null))) {
            val sealed = kept.seal(held)
            assertNotEquals(sealed.toList(), kept.seal(held).toList())
            assertFalse("Fake" in sealed.toString(Charsets.ISO_8859_1))
            val opened = assertNotNull(KeptWords.open(sealed, held))
            assertEquals(listOf(kept.noteId, kept.text, kept.basedOn), listOf(opened.noteId, opened.text, opened.basedOn))
        }
    }
}
