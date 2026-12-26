package com.yidhan.core.editor

import com.yidhan.core.store.AutosaveState
import com.yidhan.core.store.SaveFailure
import kotlin.test.Test
import kotlin.test.assertEquals

/** `saveStatus.test.ts`: what the line over the open note may claim. */
class NoteSaveStatusTest {
    @Test
    fun `synced is said only for saved words the server has confirmed`() {
        val failed = AutosaveState.Failed(SaveFailure.WRITE_FAILED)
        val claims = listOf(AutosaveState.Idle, AutosaveState.SavedOnDevice, failed).flatMap { state ->
            listOf(true, false).flatMap { isSaved -> listOf(true, false).map { Triple(state, isSaved, it) } }
        }.associateWith { (state, isSaved, isSynced) -> NoteSaveCopy.status(state, isSaved, isSynced) }
        for ((case, claim) in claims) {
            val (state, isSaved, isSynced) = case
            val expected = when {
                state == failed -> "Not saved"
                !isSaved -> null
                else -> if (isSynced) "Synced" else "Saved here"
            }
            assertEquals(expected, claim, "$case")
        }
    }
}
