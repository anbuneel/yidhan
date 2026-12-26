package com.yidhan.core.store

import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.StoredNoteFields
import com.yidhan.core.session.HeldKeys
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.test.assertTrue

class StarterNotesTest {
    @Test
    fun `a locked vault makes none`() {
        val keys = fakeKey().also { it.wipe() }
        assertFailsWith<NoteSaveException> { StarterNotes.prepare(HeldKeys(keys, ownUser), SAVED_AT) }
    }

    /** The web's literal, in the form its editor stores: no line breaks, and a `<p>` in each `<li>`. */
    @Test
    fun `the notes are the web's, in the same order with the same pins`() {
        val source = File("../../src/components/PassphraseSetup.tsx").readText()
        val block = source.substringAfter("const STARTER_NOTES = [").substringBefore("\n];")
        val web = Regex("title: '(.*)',\\s*content: `([^`]*)`,\\s*pinned: (true|false),").findAll(block).map { it.destructured.toList() }.toList()
        assertEquals(block.split("title:").size - 1, web.size)
        assertEquals(
            web.map { (title, html, pinned) -> listOf(title, html.replace("\n", "").replace(Regex("<li>(.*?)</li>"), "<li><p>$1</p></li>"), pinned) },
            StarterNotes.texts.map { listOf(it.title, it.html, "${it.pinned}") },
        )
    }

    @Test
    fun `each is a new note that opens for editing, a millisecond after the last`() {
        val held = HeldKeys(fakeKey(), ownUser)
        val notes = StarterNotes.prepare(held, SAVED_AT)
        assertEquals(listOf(SAVED_AT, SAVED_AT + 1), notes.map { it.write.savedAt })
        assertEquals(2, notes.map { it.write.noteId }.toSet().size)
        for ((note, text) in notes.zip(StarterNotes.texts)) {
            assertTrue(note.write.isNew)
            assertEquals(ownUser, note.write.userId)
            assertEquals(NoteText(text.title, text.html), note.write.opened())
            val fields = note.write.encrypted.let { StoredNoteFields("", "", it.ciphertext, it.iv, it.version, it.contentHash) }
            assertIs<NoteForEditing.Opening.Editable>(NoteForEditing.open(fields, note.write.noteId, held))
        }
    }
}
