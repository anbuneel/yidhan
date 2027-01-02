package com.yidhan.core.store

import com.yidhan.core.session.HeldKeys

/** A starter note, encrypted and ready for the store. */
class StarterNote internal constructor(val write: NoteWrite, val pinned: Boolean)

/**
 * The notes a new account starts with (`STARTER_NOTES` in `src/components/PassphraseSetup.tsx`,
 * `StarterNotes.swift`): the web's words, order and pin. `StarterNotesTest` fails when they differ.
 *
 * The HTML is as the web's editor writes it on its first save: no line breaks between blocks, and
 * a `<p>` in each `<li>`. The web's literal is not, and the phones would open it read-only.
 */
object StarterNotes {
    internal class Text(val title: String, val html: String, val pinned: Boolean)

    internal val texts = listOf(
        Text(
            title = "Welcome to Yidhan",
            html = "<p>Your note titles and content are encrypted on this device before they sync. We can’t read them.</p>" +
                "<p>Keep your passphrase somewhere safe. If you lose it and have no recovery key, we can’t get your notes back. You can make a recovery key in Settings, under Security, on the web.</p>" +
                "<p>Edit or delete this note whenever you like.</p>",
            pinned = true,
        ),
        Text(
            title = "Things you can type",
            html = "<p>Type / in a note to format it:</p>" +
                "<ul><li><p>/h2 for a heading</p></li><li><p>/quote for a block quote</p></li><li><p>/todo for a checklist</p></li></ul>" +
                "<p>In search, try is:pinned, or put a phrase in quotes to match it exactly.</p>",
            pinned = false,
        ),
    )

    /**
     * Each is a new note with its own id, a millisecond after the one before, so the last is the
     * newest, as on the web. Throws when the vault has locked.
     */
    fun prepare(held: HeldKeys, now: Long): List<StarterNote> = texts.mapIndexed { index, note ->
        StarterNote(NoteSavePipeline.prepare(note.title, note.html, NoteForEditing.new(held.userId), isNew = true, held, now + index), note.pinned)
    }
}
