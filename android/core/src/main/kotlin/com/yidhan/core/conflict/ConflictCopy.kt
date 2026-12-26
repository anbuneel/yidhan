package com.yidhan.core.conflict

/** The conflict screen's words: the web's (`ConflictModal.tsx`), and the iPhone's for a version that does not open. */
object ConflictCopy {
    const val TITLE = "This note changed on two devices"
    const val BODY = "Choose which version to keep. You can also keep both."
    const val BODY_FADED = "You edited this note here, but it was faded on another device. Choose which version to keep."
    const val BODY_DELETED = "You edited this note here, but it was deleted on another device."

    const val THIS_DEVICE = "This device"
    const val OTHER_DEVICE = "Other device"
    const val DELETED_TITLE = "Deleted on another device"
    const val DELETED_BODY = "Choosing this accepts the deletion and removes the original note from this device."
    const val LOCKED_TITLE = "This version could not be opened"
    const val LOCKED_BODY = "It is still encrypted. Nothing will be saved over it. Choose on a device that can open both versions."

    const val CHANGES = "Paragraph changes"
    const val WORDS_MATCH = "The words match; formatting or order may differ."
    const val OTHER_KEPT = "The other version will remain as a separate copy."

    const val NOT_NOW = "Not now"

    /** The web's (`EncryptedConflictModal.tsx`). */
    const val NOT_OPENED = "Both versions could not be opened. Unlock your notes and try again."
    const val FAILED = "This conflict could not be resolved. Nothing was changed. Try again."

    fun words(count: Int) = if (count == 1) "1 word" else "$count words"

    fun body(preview: ConflictPreview) = when {
        preview.isDeletedElsewhere -> BODY_DELETED
        preview.isFadedElsewhere -> BODY_FADED
        else -> BODY
    }

    /** A choice's button: what it says, what it says while it works, and what TalkBack says. */
    class Button(val label: String, val busy: String, val spoken: String)

    fun button(choice: ConflictChoice, isDeletedElsewhere: Boolean) = when (choice) {
        ConflictChoice.LOCAL ->
            if (isDeletedElsewhere) Button("Restore this note", "Restoring...", "Restore local note")
            else Button("Keep this", "Keeping...", "Keep this device's version")
        ConflictChoice.SERVER ->
            if (isDeletedElsewhere) Button("Accept deletion", "Accepting...", "Accept note deletion")
            else Button("Keep this", "Keeping...", "Keep other device's version")
        ConflictChoice.BOTH ->
            if (isDeletedElsewhere) Button("Keep a copy instead", "Creating copy…", "Keep a copy instead of the deleted original")
            else Button("Keep both as separate notes", "Creating copy…", "Keep both versions as separate notes")
    }

    fun bothHint(isDeletedElsewhere: Boolean) =
        if (isDeletedElsewhere) "A copy will be kept here while the deleted original stays gone." else "One will be saved as a copy"
}
