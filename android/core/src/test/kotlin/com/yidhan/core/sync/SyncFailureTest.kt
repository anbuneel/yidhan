package com.yidhan.core.sync

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** `isRetryableError` and `getErrorMessage` in `src/services/syncEngine.ts`. */
class SyncFailureTest {
    @Test
    fun `a message alone never makes a retry`() {
        for (message in listOf("network access is forbidden by policy", "timeout", "Failed to fetch", "connection reset")) {
            assertFalse(SyncFailure(message).isRetryable, message)
            assertFalse(SyncFailure(message, status = 400, code = "42501").isRetryable, message)
        }
    }

    @Test
    fun `a refusal is not retried`() {
        for (status in listOf(400, 401, 403, 404, 409, 422)) assertFalse(SyncFailure("x", status).isRetryable, "$status")
        for (code in listOf("42501", "23505", "23514", "PGRST116", "22P02")) assertFalse(SyncFailure("x", code = code).isRetryable, code)
    }

    @Test
    fun `a passing failure is retried`() {
        for (status in listOf(408, 425, 429, 500, 502, 503, 504)) assertTrue(SyncFailure("x", status).isRetryable, "$status")
        for (code in listOf("40001", "40P01", "55P03", "23503", "PGRST301")) assertTrue(SyncFailure("x", code = code).isRetryable, code)
        assertTrue(SyncFailure.noAnswer().isRetryable)
        assertTrue(SyncFailure("not confirmed yet", askedToRetry = true).isRetryable)
    }

    @Test
    fun `keeps the Postgres error code in lastError so a block can be diagnosed`() {
        assertEquals("[42501] new row violates it", SyncFailure(" new row violates it ", 403, "42501").lastError)
        assertEquals("Unknown sync failure", SyncFailure("  ", 500).lastError)
    }
}
