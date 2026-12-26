package com.yidhan.core.sync

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** `SyncStatusLineTests.swift`, `syncErrorMessages.test.ts` and `SyncIndicator.test.tsx`. Every title, word, token and key is made up. */
class SyncLineTest {
    private fun line(pending: Long = 0, blocked: Long = 0, error: String? = null, isOnline: Boolean = true, isStuck: Boolean = false, isRetrying: Boolean = false, isBehind: Boolean = false) =
        SyncLine.of(pending, blocked, error, isOnline, isStuck, isRetrying, isBehind)

    private val SyncLine.retry get() = (this as SyncLine.Blocked).retry

    // Where it must say nothing, or not that

    @Test
    fun `nothing queued, or waiting for less than 30 seconds, shows nothing`() {
        assertEquals(SyncLine.Hidden, line(isStuck = true))
        assertEquals(SyncLine.Hidden, line(pending = 4))
        assertNull(SyncLine.Hidden.text)
        assertNull(SyncLine.Hidden.spoken)
    }

    @Test
    fun `the reason never carries the server's words, a title, a token, a key or an id`() {
        val secrets = listOf("Fake secret title", "Fake secret words", "eyJhbGciOiJIUzI1NiJ9.fake-token", "00112233445566778899aabbccddeeff", "0a0b0c0d-1111-4222-8333-0000000167a6")
        for (start in listOf(
            "[42501] new row violates row-level security policy", "[23503] foreign key", "[P0001] plaintext", "Created note did not appear on the server",
            "Tag waits for the blocked change to tag", "[23514] chk_notes_e2ee_only", "No answer from the server", "IOException",
        )) {
            val line = line(blocked = 2, error = "$start ${secrets.joinToString(" ")}")
            for (shown in listOf(line.text, line.spoken)) for (secret in secrets) assertFalse(secret in shown!!, shown)
        }
    }

    @Test
    fun `it never says synced`() {
        val yesNo = listOf(true, false)
        for (pending in listOf(0L, 2L)) for (blocked in listOf(0L, 3L)) for (online in yesNo) for (stuck in yesNo) for (retrying in yesNo) for (behind in yesNo) {
            val line = line(pending, blocked, "[42501] x", online, stuck, retrying, behind)
            for (shown in listOfNotNull(line.text, line.spoken)) assertFalse(shown.contains("synced", ignoreCase = true), shown)
        }
    }

    @Test
    fun `a retry is offered only online, with none running and the database up to date`() {
        assertEquals(SyncLine.Retry.AVAILABLE, line(blocked = 1).retry)
        assertEquals(SyncLine.Retry.OFFLINE, line(blocked = 1, isOnline = false).retry)
        assertEquals(SyncLine.Retry.RUNNING, line(blocked = 1, isRetrying = true).retry)
        for (online in listOf(true, false)) assertEquals(SyncLine.Retry.DATABASE_BEHIND, line(blocked = 1, isOnline = online, isBehind = true).retry)
    }

    @Test
    fun `the clock starts again when the queue has been empty`() {
        val clock = StuckClock()
        assertFalse(clock.isStuck(1, now = 1_000))
        assertFalse(clock.isStuck(0, now = 21_000))
        assertNull(clock.stuckAt)
        assertFalse(clock.isStuck(2, now = 26_000))
        assertEquals(56_000, clock.stuckAt)
        assertFalse(clock.isStuck(3, now = 55_999))
        assertTrue(clock.isStuck(3, now = 56_000))
    }

    // What it says

    @Test
    fun `each recorded error gets the web's sentence`() {
        for ((error, reason) in listOf(
            null to null, " " to null,
            "[23503] insert or update on table \"note_tags\" violates foreign key constraint" to BlockedReason.WAITING_FOR_RELATED,
            "[42501] new row violates row-level security policy for table \"notes\"" to BlockedReason.SERVER_REFUSED,
            "[23502] null value in column \"user_id\" violates not-null constraint" to BlockedReason.SERVER_REFUSED,
            "[23514] new row violates check constraint \"chk_notes_e2ee_only\"" to BlockedReason.MISSING_ENCRYPTION,
            "Refusing update sync for unsafe plaintext note abc" to BlockedReason.PREDATES_ENCRYPTION,
            "Created note abc did not appear on the server" to BlockedReason.NOT_CONFIRMED,
            "Tag a waits for the blocked change to tag b, which can free its name" to BlockedReason.WAITING_FOR_TAG,
            "Change has been pending for over 24 hours and now needs manual retry." to BlockedReason.UNKNOWN,
            "[PGRST204] Could not find the column" to BlockedReason.UNKNOWN,
        )) assertEquals(reason, BlockedReason.of(error), error)
    }

    @Test
    fun `the words are the web's`() {
        val blocked = line(blocked = 2, error = "[42501] x")
        assertEquals("2 changes blocked: The server refused this change. It needs attention from the app owner.", blocked.text)
        assertEquals(blocked.text, blocked.spoken)
        assertEquals("1 change blocked and awaiting retry", line(blocked = 1).text)
        assertEquals("Offline" to "Offline - changes saved locally", line(isOnline = false).run { text to spoken })
        assertEquals("1 pending" to "1 change pending sync", line(pending = 1, isStuck = true).run { text to spoken })
        // Blocked first, then offline.
        assertTrue(line(pending = 2, blocked = 1, isOnline = false, isStuck = true) is SyncLine.Blocked)
        assertEquals(SyncLine.Offline, line(pending = 2, isOnline = false, isStuck = true))
    }
}
