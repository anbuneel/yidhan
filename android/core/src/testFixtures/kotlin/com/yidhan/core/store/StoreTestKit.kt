package com.yidhan.core.store

import com.yidhan.core.crypto.EncryptedNote
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.StoredNoteFields
import com.yidhan.core.crypto.ValidatedNote
import com.yidhan.core.crypto.masterKey
import com.yidhan.core.crypto.uuid
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.session.HeldKeys
import kotlin.test.assertIs

// Shared by the save and local store tests. Every key, id and note text here is made up.

val ownUser = uuid("0a0b0c0d-1111-4222-8333-0000000167a6")
val stranger = uuid("0a0b0c0d-1111-4222-8333-0000000167b6")
val noteOne = uuid("f0e1d2c3-aaaa-4bbb-8ccc-000000000001")
val noteTwo = uuid("f0e1d2c3-aaaa-4bbb-8ccc-000000000002")
const val SAVED_AT = 1_800_000_000_000L

/** A new object every time, so a test can wipe its own. */
fun fakeKey(byte: Int = 7): MasterKey = masterKey("%02x".format(byte).repeat(MasterKey.BYTES))

fun storedFields(title: String, html: String, noteId: LowercaseUuid = noteOne, held: HeldKeys = HeldKeys(fakeKey(), ownUser)): StoredNoteFields {
    val sealed = NoteCipher.encrypt(ValidatedNote(title, html), noteId, held.userId, held.keys)
    return StoredNoteFields("", "", sealed.ciphertext, sealed.iv, sealed.version, sealed.contentHash)
}

/** A stored note, opened for editing. */
fun openedNote(html: String, title: String = "Fake title", noteId: LowercaseUuid = noteOne, userId: LowercaseUuid = ownUser): NoteForEditing {
    val held = HeldKeys(fakeKey(), userId)
    return assertIs<NoteForEditing.Opening.Editable>(NoteForEditing.open(storedFields(title, html, noteId, held), noteId, held)).note
}

/** A save as the pipeline makes it. [isNew] says whether the store may still have no row for [noteId]. */
fun fakeWrite(
    title: String,
    html: String,
    noteId: LowercaseUuid = noteOne,
    userId: LowercaseUuid = ownUser,
    isNew: Boolean = false,
    at: Long = SAVED_AT,
    keys: MasterKey = fakeKey(),
    iv: ByteArray? = null,
): NoteWrite {
    val note = openedNote("<p></p>", noteId = noteId, userId = userId)
    val held = HeldKeys(keys, userId)
    return if (iv == null) NoteSavePipeline.prepare(title, html, note, isNew, held, at) else NoteSavePipeline.prepare(title, html, note, isNew, held, at, iv)
}

fun StoredNoteFields.opened(noteId: LowercaseUuid = noteOne, userId: LowercaseUuid = ownUser, keys: MasterKey = fakeKey()): NoteText =
    NoteCipher.decrypt(encryptedPayload!!, encryptionIv!!, noteId, userId, keys)

fun NoteWrite.opened(keys: MasterKey = fakeKey()): NoteText = NoteCipher.decrypt(encrypted.ciphertext, encrypted.iv, noteId, userId, keys)

/** An editor holding [html], which compares with what it last handed over, as the real one does. */
class FakeDraft(private val stored: String) : NoteDraft {
    constructor(note: NoteForEditing) : this(note.body.storedHtml)

    private var baseline = stored
    var html = stored
        private set

    override var version = 0
        private set

    /** The keyboard has not finished the last word. */
    var isComposing = false
        private set
    var onEdit: () -> Unit = {}

    /** Whole words. */
    fun type(html: String) = change(html, composing = false)

    /** A word the keyboard still holds. */
    fun compose(html: String) = change(html, composing = true)

    /** The keyboard lets go of the word, as a space does. */
    fun endWord() {
        if (!isComposing) return
        isComposing = false
        onEdit()
    }

    private fun change(html: String, composing: Boolean) {
        this.html = html
        version++
        isComposing = composing
        onEdit()
    }

    override fun settle() = endWord()

    override fun takeSave(): EditorSave = when {
        isComposing -> EditorSave.Composing
        html == baseline -> EditorSave.Unchanged
        else -> EditorSave.Html(html).also { baseline = html }
    }
}

/** Keeps every write, or fails with [failure]. */
class RecordingNoteStore(override val userId: LowercaseUuid = ownUser) : NoteWriteStore {
    val writes = mutableListOf<NoteWrite>()
    var failure: Exception? = null

    override fun apply(write: NoteWrite) {
        failure?.let { throw it }
        writes += write
    }
}

/** A save of [words], which any device has sealed with this account's own key. */
fun writeOf(words: EncryptedNote, noteId: LowercaseUuid, userId: LowercaseUuid, isNew: Boolean, at: Long) = NoteWrite(noteId, userId, words, isNew, at)
