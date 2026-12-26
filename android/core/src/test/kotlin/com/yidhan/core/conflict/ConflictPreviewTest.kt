package com.yidhan.core.conflict

import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.PlaintextNoteException
import com.yidhan.core.crypto.StoredNoteFields
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.opened
import com.yidhan.core.store.ownUser
import com.yidhan.core.store.storedFields
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** `conflictPreview.ts`, `EncryptedConflictModal.test.tsx` and `NoteConflictTests.swift`. */
class ConflictPreviewTest {
    private val held = HeldKeys(fakeKey(), ownUser)
    private val here = storedFields("Mine", "<p>here</p>")
    private val there = storedFields("Theirs", "<p>there</p>")
    private val shown = ConflictPreview.Shown("a", "b")

    private fun open(server: StoredNoteFields? = there, local: StoredNoteFields = here, held: HeldKeys = this.held) =
        ConflictPreview.open(noteOne, local, server, 1, 2, shown, held)

    @Test
    fun `a version that does not open is locked, and nothing can be chosen`() {
        val other = storedFields("Theirs", "<p>there</p>", noteTwo)
        for (preview in listOf(open(other), open(local = other), open(there.copy(encryptionVersion = 2)), open(null, local = other))) {
            assertFalse(preview.canChoose)
        }
        assertEquals(ConflictVersion.Locked, open(other).server)
    }

    @Test
    fun `a plaintext version and a wiped key throw`() {
        assertFailsWith<PlaintextNoteException> { open(there.copy(title = "Plain")) }
        assertFailsWith<KeyWipedException> { open(held = HeldKeys(fakeKey().also { it.wipe() }, ownUser)) }
    }

    @Test
    fun `both versions open, and neither is ever printed`() {
        val preview = open()
        assertTrue(preview.canChoose)
        assertEquals(ConflictVersion.Opened(NoteText("Mine", "<p>here</p>")), preview.local)
        assertFalse("here" in "$preview ${preview.local} ${preview.server}")
        assertTrue(open(null).run { canChoose && isDeletedElsewhere })
    }

    @Test
    fun `the copy is the version not chosen, as a new note`() {
        fun copy(preview: ConflictPreview, choice: ConflictChoice) = preview.copyOfUnchosen(choice, held, 5)?.let {
            assertTrue(it.isNew)
            assertNotEquals(noteOne, it.noteId)
            it.opened()
        }
        assertEquals(NoteText("Theirs (conflict copy)", "<p>there</p>"), copy(open(), ConflictChoice.LOCAL))
        assertEquals(NoteText("Mine (conflict copy)", "<p>here</p>"), copy(open(), ConflictChoice.SERVER))
        assertEquals(NoteText("Mine (copy)", "<p>here</p>"), copy(open(), ConflictChoice.BOTH))
        assertNull(copy(open(null), ConflictChoice.LOCAL))
        assertNull(copy(open(null), ConflictChoice.SERVER))
        assertEquals(NoteText("Mine (copy)", "<p>here</p>"), copy(open(null), ConflictChoice.BOTH))
    }

    @Test
    fun `a long title is cut to fit its suffix, never inside an emoji`() {
        assertEquals("a (copy)", ConflictPreview.copyTitle("a", " (copy)"))
        assertEquals("x".repeat(193) + " (copy)", ConflictPreview.copyTitle("x".repeat(200), " (copy)"))
        assertEquals("x".repeat(192) + " (copy)", ConflictPreview.copyTitle("x".repeat(192) + "🌿🌿🌿🌿", " (copy)"))
        assertEquals("x".repeat(191) + "🌿 (copy)", ConflictPreview.copyTitle("x".repeat(191) + "🌿🌿🌿🌿", " (copy)"))
    }

    // What differs

    @Test
    fun `paragraphs are the innermost blocks, without the empty ones`() {
        assertEquals(
            listOf("Title", "One two", "a", "b", "quoted", "code"),
            ConflictText.paragraphs(
                "<h2>Title</h2><p>One <strong>two</strong></p><p> </p><ul><li><p>a</p><ul><li><p>b</p></li></ul></li></ul><blockquote><p>quoted</p></blockquote><pre><code>code</code></pre>",
            ),
        )
        assertEquals(listOf("bare words"), ConflictText.paragraphs("bare <em>words</em>"))
        assertEquals(emptyList(), ConflictText.paragraphs(""))
        assertEquals(listOf("seen"), ConflictText.paragraphs("<p>seen<script>hidden()</script></p>"))
    }

    @Test
    fun `changes count a paragraph that is there twice`() {
        val changes = ConflictText.changes(local = "<p>a</p><p>a</p><p>new</p>", server = "<p>a</p><p>old</p>")
        assertEquals(listOf("old") to listOf("a", "new"), changes.onlyServer to changes.onlyLocal)
        val same = ConflictText.changes("<p>a</p><p>b</p>", "<p>b</p><p><em>a</em></p>")
        assertEquals(emptyList(), same.onlyServer + same.onlyLocal)
    }

    @Test
    fun `counts words across paragraphs`() {
        assertEquals(4, ConflictText.wordCount("<p>one  two</p><p>three\u00a0four</p>"))
        assertEquals(0, ConflictText.wordCount("<p></p>"))
    }
}
