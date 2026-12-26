package com.yidhan.core.store

import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.NoteDecryptException
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.PlaintextNoteException
import com.yidhan.core.crypto.StoredNoteFields
import com.yidhan.core.crypto.flippingBit
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.NoteForEditing.Opening
import kotlin.concurrent.thread
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue

/** What may be opened to edit, and what a save holds. */
class NoteForEditingTest {
    private val held = HeldKeys(fakeKey(), ownUser)
    private val stored = storedFields("T", "<p>a</p>")

    @Test
    fun `ciphertext that does not open is locked, and holds nothing to save`() {
        val damaged = stored.copy(encryptedPayload = flippingBit(stored.encryptedPayload!!, 0))
        val newer = stored.copy(encryptionVersion = 2)
        assertEquals(Opening.Locked, NoteForEditing.open(damaged, noteOne, held))
        assertEquals(Opening.Locked, NoteForEditing.open(newer, noteOne, held))
        assertEquals(Opening.Locked, NoteForEditing.open(stored, noteTwo, held))
        assertEquals(Opening.Locked, NoteForEditing.open(stored, noteOne, HeldKeys(fakeKey(9), ownUser)))
        assertEquals(Opening.Locked, NoteForEditing.open(stored, noteOne, HeldKeys(fakeKey(), stranger)))
    }

    @Test
    fun `a wiped key is not a locked note`() {
        val wiped = HeldKeys(fakeKey().apply { wipe() }, ownUser)
        assertFailsWith<KeyWipedException> { NoteForEditing.open(stored, noteOne, wiped) }
    }

    @Test
    fun `a plaintext row fails`() {
        assertFailsWith<PlaintextNoteException> { NoteForEditing.open(StoredNoteFields("plain", "<p>plain</p>"), noteOne, held) }
        assertFailsWith<PlaintextNoteException> { NoteForEditing.open(stored.copy(title = "plain"), noteOne, held) }
    }

    @Test
    fun `a note the gate refuses is read-only`() {
        for (html in listOf("<p style=\"text-align:center;\">x</p>", "<p><a href=\"https://a.example\">x</a></p>", "<p>a<br />b</p>", "<ul><li><hr><p>a</p></li></ul>")) {
            assertIs<Opening.ReadOnly>(NoteForEditing.open(storedFields("", html), noteOne, held), html)
        }
    }

    @Test
    fun `an editable note opens with its title and its stored bytes`() {
        val note = assertIs<Opening.Editable>(NoteForEditing.open(stored, noteOne, held)).note
        assertEquals(listOf("T", "<p>a</p>"), listOf(note.title, note.body.storedHtml))
        assertFalse(note.isNew)
        val new = NoteForEditing.new(ownUser)
        assertEquals(listOf("", ""), listOf(new.title, new.body.storedHtml))
        assertTrue(new.isNew)
    }

    @Test
    fun `a save is encrypted for its own note, with the title trimmed`() {
        val write = fakeWrite("  Title  ", "<p>body</p>")
        assertEquals(NoteText("Title", "<p>body</p>"), write.opened())
        assertFailsWith<NoteDecryptException> {
            storedFields("", "").copy(encryptedPayload = write.encrypted.ciphertext, encryptionIv = write.encrypted.iv).opened(noteTwo)
        }
    }

    /** The session's thread rules this out in the app. If a wipe comes from another thread, a save is whole or refused. */
    @Test
    fun `a wipe on another thread never leaves half a save or a note that reads as locked`() {
        repeat(300) {
            val key = fakeKey()
            val wipe = thread { key.wipe() }
            try {
                assertEquals("<p>${"a".repeat(2000)}</p>", fakeWrite("T", "<p>${"a".repeat(2000)}</p>", keys = key).opened().content)
            } catch (error: NoteSaveException) {
                assertEquals(SaveFailure.LOCKED, error.failure)
            }
            wipe.join()
            val key2 = fakeKey()
            val wipe2 = thread { key2.wipe() }
            try {
                assertIs<Opening.Editable>(NoteForEditing.open(stored, noteOne, HeldKeys(key2, ownUser)))
            } catch (_: KeyWipedException) {
                // The vault locked first.
            }
            wipe2.join()
        }
    }
}
