package com.yidhan.core.letters

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.noteId
import com.yidhan.core.letters.LetterServerException.Failure
import java.time.Duration
import java.time.Instant
import java.util.concurrent.CopyOnWriteArrayList

/** `note_shares` in memory, with its one row a note, its filters and its cap of 30 days. Every request is recorded. */
class FakeLetterServer(
    /** The server's clock. */
    var now: () -> Instant = Instant::now,
) : LetterServer {
    data class Stored(val id: LowercaseUuid, val token: String, val encrypted: EncryptedLetter, val expiresAt: Instant, val stoppedAt: Instant? = null)

    val rows = mutableMapOf<LowercaseUuid, Stored>()

    /** Every request by its name, in order. */
    val requests = CopyOnWriteArrayList<String>()
    val writes get() = requests.filter { it != "read" }

    /** What each request that writes a letter sent. */
    val sent = CopyOnWriteArrayList<LetterWrite>()

    /** Every token a row has ever had. */
    val tokens = mutableSetOf<String>()

    /** Runs before a request is done. It can wait, throw, or change a row as another device would. */
    var before: suspend (request: String) -> Unit = {}

    /** Runs after a request is done, before its answer is out. */
    var after: suspend (request: String) -> Unit = {}

    private suspend fun <R> answer(name: String, body: () -> R): R {
        requests += name
        before(name)
        return body().also { after(name) }
    }

    fun put(noteId: LowercaseUuid, row: Stored) {
        rows[noteId] = row
        tokens += row.token
    }

    /** Another device shares the note, or shares it again. */
    fun otherDeviceShares(noteId: LowercaseUuid) =
        put(noteId, Stored(rows[noteId]?.id ?: newId(), "OtherDeviceToken000000", EncryptedLetter("b3RoZXI=", "ZmFrZWZha2VmYWtl", 1), now() + Duration.ofDays(3)))

    fun otherDeviceStops(noteId: LowercaseUuid) = put(noteId, rows.getValue(noteId).copy(stoppedAt = now()))

    fun expire(noteId: LowercaseUuid) = put(noteId, rows.getValue(noteId).copy(expiresAt = now() - Duration.ofDays(1)))

    private fun newId() = noteId(900 + rows.size)

    private fun row(noteId: LowercaseUuid) = rows[noteId]?.run { LetterRow(id, noteId, token, encrypted, expiresAt.toString(), isStopped = stoppedAt != null) }

    private fun checkEnd(end: Instant) {
        if (end > now() + Duration.ofDays(30)) throw LetterServerException(Failure.TOO_LONG)
    }

    private fun put(noteId: LowercaseUuid, id: LowercaseUuid, write: LetterWrite) {
        checkEnd(write.expiresAt)
        put(noteId, Stored(id, write.token.value, write.encrypted, write.expiresAt))
    }

    /** The row [letter] was read from, if it still holds that letter and it is not stopped. */
    private fun current(letter: LetterRow) = rows[letter.noteId]?.takeIf { it.token == letter.token && it.stoppedAt == null }

    override suspend fun letter(noteId: LowercaseUuid) = answer("read") { row(noteId) }

    override suspend fun insert(noteId: LowercaseUuid, write: LetterWrite) {
        sent += write
        answer("insert") {
            if (noteId in rows) throw LetterServerException(Failure.ALREADY_THERE)
            put(noteId, newId(), write)
        }
    }

    override suspend fun replace(old: LetterRow, write: LetterWrite) {
        sent += write
        answer("replace") {
            if (rows[old.noteId]?.token != old.token) throw LetterServerException(Failure.ROW_CHANGED)
            put(old.noteId, old.id, write)
        }
    }

    override suspend fun stop(letter: LetterRow, now: Instant) = answer("stop") {
        current(letter)?.let { rows[letter.noteId] = it.copy(stoppedAt = now) }
        Unit
    }

    override suspend fun changeExpiry(letter: LetterRow, expiry: LetterExpiry, now: Instant) = answer("expiry") {
        val row = current(letter)?.takeIf { it.expiresAt > now } ?: throw LetterServerException(Failure.ROW_CHANGED)
        val end = expiry.from(now)
        checkEnd(end)
        rows[letter.noteId] = row.copy(expiresAt = end)
        checkNotNull(row(letter.noteId))
    }
}
