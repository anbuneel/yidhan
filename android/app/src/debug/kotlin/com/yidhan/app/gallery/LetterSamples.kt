package com.yidhan.app.gallery

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.yidhan.app.letters.LetterActions
import com.yidhan.app.letters.LetterCard
import com.yidhan.core.letters.LetterExpiry
import com.yidhan.core.letters.LetterNotice
import com.yidhan.core.letters.LetterProblem
import com.yidhan.core.letters.LetterRefusal
import com.yidhan.core.letters.LetterSheet.Phase
import com.yidhan.core.letters.LetterSheet.State
import com.yidhan.core.letters.LetterState
import java.time.Instant

// "Share as letter" in each state (`LetterGallery.swift`). The link is made up and opens nothing.

private val live = LetterState.Live(Instant.parse("2027-01-02T09:30:00Z"))
private const val LINK = "https://yidhan.vercel.app/s/MadeUpTokenOpensNothin/garden-in-winter#k=MadeUpKeyThatOpensNothingAtAllInThisGallery"

val letterSamples: List<Pair<String, @Composable () -> Unit>> = listOf(
    "new" to State(Phase.READY),
    "making the link" to State(Phase.CREATING, expiry = LetterExpiry.THIRTY_DAYS, includesTitle = true),
    "link" to State(Phase.READY, live, LINK, notice = LetterNotice.CREATED),
    "shared before" to State(Phase.READY, live),
    "shared before, now in the trash" to State(Phase.READY, live, refusal = LetterRefusal.IN_TRASH),
    "stopped" to State(Phase.READY, LetterState.Stopped, notice = LetterNotice.STOPPED),
    "not synced" to State(Phase.READY, refusal = LetterRefusal.NOT_SYNCED),
    "clock ahead" to State(Phase.READY, expiry = LetterExpiry.THIRTY_DAYS, problem = LetterProblem.CLOCK_AHEAD),
    "not loaded" to State(Phase.NOT_LOADED, problem = LetterProblem.OFFLINE),
    "empty note" to State(Phase.REFUSED, refusal = LetterRefusal.EMPTY),
).map { (name, state) -> name to @Composable { Box(Modifier.padding(16.dp)) { LetterCard(state, LetterActions(), onClose = {}) } } }
