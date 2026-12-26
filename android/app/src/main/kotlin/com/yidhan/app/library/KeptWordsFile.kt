package com.yidhan.app.library

import android.content.Context
import android.util.AtomicFile
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.KeptWords
import java.io.File
import java.io.IOException

/**
 * The words of one user's open note that no save could store, encrypted, in a file beside the
 * database: the database may be what failed (`KeptDrafts.swift`). One note is open at a time, so
 * there is one file.
 */
internal class KeptWordsFile(context: Context, userId: LowercaseUuid) {
    private val file = AtomicFile(File(context.filesDir, "kept-words-$userId"))

    val exists get() = file.baseFile.exists()

    /** False when the disk is full. There is nowhere else to put them. */
    fun write(words: KeptWords, held: HeldKeys): Boolean {
        val stream = try {
            file.startWrite()
        } catch (_: IOException) {
            return false
        }
        return try {
            stream.write(words.seal(held))
            file.finishWrite(stream)
            true
        } catch (_: IOException) {
            file.failWrite(stream)
            false
        }
    }

    /** Null when there are none, or none that this key opens. A file that does not open stays. */
    fun read(held: HeldKeys): KeptWords? = try {
        KeptWords.open(file.readFully(), held)
    } catch (_: IOException) {
        null
    }

    fun delete() = file.delete()
}
