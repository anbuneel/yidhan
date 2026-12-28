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
        val hashes = listOf(null, "words", "other words")
        for (state in listOf(AutosaveState.Idle, AutosaveState.SavedOnDevice, failed)) for (onScreen in hashes) for (confirmed in hashes) {
            val expected = when {
                state == failed -> "Not saved"
                // An edit waits for its save. Nothing that is unknown is ever the same as something else.
                onScreen == null -> null
                else -> if (confirmed == onScreen) "Synced" else "Saved here"
            }
            assertEquals(expected, NoteSaveCopy.status(state, onScreen, confirmed), "$state, $onScreen on screen, $confirmed confirmed")
        }
    }
}
