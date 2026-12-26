package com.yidhan.core.session

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.DeletionState.Step
import com.yidhan.core.session.SessionState.Screen
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred

/** The notes on this phone, as the session sees them. */
private class FakeAccountData(var work: UnsentWork = UnsentWork.Nothing) : AccountData {
    /** Every call, in order. */
    val calls = mutableListOf<String>()
    var beforeCount: suspend () -> Unit = {}
    var beforeDelete: suspend () -> Unit = {}

    override fun holds(userId: LowercaseUuid) = true

    override suspend fun unsentWork(userId: LowercaseUuid): UnsentWork {
        calls += "count"
        beforeCount()
        return work
    }

    override suspend fun delete(userId: LowercaseUuid, evenUnsent: Boolean) {
        calls += "delete ${if (evenUnsent) "all" else "sent"}"
        beforeDelete()
        calls += "deleted"
    }

    override fun accountSetUp() {
        calls += "setUp"
    }
}

/** "Sign out" with notes on the phone (`SignOutConfirmationTests.swift`). Where nothing may be deleted comes first. */
class SignOutQuestionTest {
    private val data = FakeAccountData()

    private fun test(body: suspend SessionHarness.() -> Unit) = sessionTest(migrated, otherUser) {
        accountData = data
        body()
    }

    @Test
    fun `a lock, an auto-lock and a session the server refused delete nothing`() = test {
        unlocked(migrated)
        session.lock()
        gateway.beforeRead = { throw AuthGatewayException(AuthGatewayException.Reason.SESSION_REJECTED) }
        session.unlock(migrated.passphrase.toCharArray()).join()
        assertEquals(Screen.SIGN_IN, screen)
        assertEquals(emptyList(), data.calls)
    }

    @Test
    fun `with unsent work nothing happens before the answer, and Cancel ends it`() = test {
        for (work in listOf(UnsentWork.Notes(2), UnsentWork.OtherChanges(), UnsentWork.Unknown)) {
            data.work = work
            if (screen != Screen.UNLOCKED) unlocked(migrated)
            session.requestSignOut().join()
            assertEquals(work, state.signOutQuestion)
            session.cancelSignOut()
            assertNull(state.signOutQuestion)
            session.confirmSignOut()
            settled()
            assertEquals(Screen.UNLOCKED, screen)
        }
        assertEquals(List(3) { "count" }, data.calls)
        assertFalse("signOut" in gateway.calls)
    }

    @Test
    fun `whatever ends the vault takes the question, and the count still running, with it`() {
        for ((way, _, leave) in waysOut) test {
            data.work = UnsentWork.Notes(1)
            unlocked(migrated)
            session.requestSignOut().join()
            leave()
            assertNull(state.signOutQuestion, way)
            session.confirmSignOut()
            settled()
            assertFalse("delete all" in data.calls, way)
        }
        test {
            val counting = CompletableDeferred<Unit>()
            data.beforeCount = { counting.await() }
            unlocked(migrated)
            val asked = session.requestSignOut()
            session.lock()
            counting.complete(Unit)
            asked.join()
            assertEquals(Screen.LOCKED to null, screen to state.signOutQuestion)
        }
    }

    // Letting go of the account signs out too

    private suspend fun SessionHarness.letGo() {
        session.deletion.begin().join()
        session.deletion.letGo().join()
    }

    private suspend fun SessionHarness.confirmDeletion() {
        session.deletion.confirm(FakeDeletion.PASSWORD).join()
        settled()
    }

    @Test
    fun `letting go with nothing unsent asks nothing, and still deletes only what is sent`() = test {
        unlocked(migrated)
        letGo()
        assertIs<Step.Confirm>(session.deletion.state.value.step)
        // Something came in between, which the reader was not asked about.
        data.work = UnsentWork.Notes(1)
        confirmDeletion()
        assertEquals(Screen.SIGN_IN, screen)
        assertEquals(listOf("count", "delete sent", "deleted"), data.calls)
    }

    @Test
    fun `letting go with unsent work asks before the proof, and Cancel changes nothing`() = test {
        for (work in listOf(UnsentWork.Notes(2), UnsentWork.OtherChanges(), UnsentWork.Unknown)) {
            data.work = work
            if (screen != Screen.UNLOCKED) unlocked(migrated)
            letGo()
            assertEquals(work, assertIs<Step.AskUnsent>(session.deletion.state.value.step).work)
            // No proof is taken while the question waits.
            confirmDeletion()
            session.deletion.cancel()
            assertEquals(DeletionState(), session.deletion.state.value)
            session.deletion.letGoAnyway()
            confirmDeletion()
            assertEquals(DeletionState(), session.deletion.state.value)
            assertEquals(Screen.UNLOCKED, screen)
        }
        assertEquals(List(3) { "count" }, data.calls)
        assertNull(gateway.deletion.stored)
        assertTrue(gateway.deletion.calls.none { it.startsWith("password") || it.startsWith("request") })
        assertFalse("signOut" in gateway.calls || "signedOut" in gateway.calls)
    }

    @Test
    fun `an answer counts for one try only`() = test {
        data.work = UnsentWork.Notes(1)
        unlocked(migrated)
        letGo()
        session.deletion.letGoAnyway()
        session.deletion.cancel()
        letGo()
        assertIs<Step.AskUnsent>(session.deletion.state.value.step)
        // A sign-out of the reader's own has its own question.
        session.deletion.cancel()
        session.requestSignOut().join()
        assertEquals(UnsentWork.Notes(1), state.signOutQuestion)
        assertFalse("delete all" in data.calls)
    }

    @Test
    fun `a deletion the server did not take deletes nothing here`() = test {
        data.work = UnsentWork.Notes(1)
        unlocked(migrated)
        letGo()
        session.deletion.letGoAnyway()
        session.deletion.confirm("not the password").join()
        gateway.deletion.before = { if (it == "request") throw AuthGatewayException(AuthGatewayException.Reason.NETWORK) }
        confirmDeletion()
        assertEquals(Screen.UNLOCKED, screen)
        // And a session that has ended signs out without a word, so the notes stay.
        gateway.deletion.before = { throw AuthGatewayException(AuthGatewayException.Reason.SESSION_REJECTED) }
        confirmDeletion()
        assertEquals(Screen.SIGN_IN, screen)
        assertEquals(listOf("count"), data.calls)
    }

    @Test
    fun `whatever ends the vault takes the deletion's question, and the count still running, with it`() {
        for ((way, _, leave) in waysOut) for (isCounting in listOf(false, true)) test {
            data.work = UnsentWork.Notes(1)
            unlocked(migrated)
            session.deletion.begin().join()
            val counting = CompletableDeferred<Unit>()
            if (isCounting) data.beforeCount = { counting.await() }
            val asked = session.deletion.letGo()
            leave()
            counting.complete(Unit)
            asked.join()
            session.deletion.letGoAnyway()
            confirmDeletion()
            assertEquals(DeletionState(), session.deletion.state.value, way)
            assertFalse("delete all" in data.calls, way)
            assertNull(gateway.deletion.stored, way)
        }
    }

    @Test
    fun `Cancel works while the notes are counted, and a second tap does not count again`() = test {
        val counting = CompletableDeferred<Unit>()
        data.beforeCount = { counting.await() }
        unlocked(migrated)
        session.deletion.begin().join()
        val asked = session.deletion.letGo()
        session.deletion.letGo().join()
        assertEquals(listOf("count"), data.calls)
        session.deletion.cancel()
        counting.complete(Unit)
        asked.join()
        assertEquals(DeletionState(), session.deletion.state.value)
    }

    @Test
    fun `letting go anyway deletes what is unsent once the server has the request, as a sign-out does`() {
        for (codeProvider in listOf(null, "Google")) test {
            data.calls.clear()
            gateway.deletion.identity = DeletionIdentity(codeProvider, "a@example.test")
            data.work = UnsentWork.Notes(1)
            unlocked(migrated)
            letGo()
            session.deletion.letGoAnyway()
            // The answer stays over a new code.
            if (codeProvider != null) session.deletion.sendCode().join()
            assertEquals(listOf("count"), data.calls)
            session.deletion.confirm(if (codeProvider == null) FakeDeletion.PASSWORD else FakeDeletion.CODE).join()
            settled()
            assertEquals(FakeDeletion.waiting, gateway.deletion.stored)
            assertEquals(Screen.SIGN_IN, screen)
            assertEquals(listOf("count", "delete all", "deleted"), data.calls)
        }
    }

    @Test
    fun `the deletion's question says what goes, also when the account is kept`() {
        for (work in listOf(UnsentWork.Notes(3), UnsentWork.Notes(1, hasBlocked = true), UnsentWork.OtherChanges(), UnsentWork.Unknown)) {
            val body = DeletionCopy.unsentBody(work, "9 January 2027")
            assertTrue(body.startsWith(SignOutCopy.unsent(work)), body)
            assertTrue("deletes them from this phone, and they cannot be recovered" in body, body)
            assertTrue("before 9 January 2027 and choose “Stay”" in body, body)
            assertTrue("does not bring them back" in body, body)
        }
    }

    @Test
    fun `Continue letting go is the reader's own sign-out, and asks`() = test {
        gateway.deletion.stored = FakeDeletion.waiting
        data.work = UnsentWork.Notes(1)
        signedIn(migrated)
        session.deletion.checkAfterSignIn().join()
        session.deletion.continueLettingGo()
        settled()
        assertEquals(Screen.LOCKED to UnsentWork.Notes(1), screen to state.signOutQuestion)
    }

    @Test
    fun `with nothing unsent it signs out at once, and with an answer it deletes everything`() = test {
        unlocked(migrated)
        session.requestSignOut().join()
        settled()
        assertEquals(Screen.SIGN_IN, screen)
        // The store looks once more: words can have been typed since the count.
        assertEquals(listOf("count", "delete sent", "deleted"), data.calls)

        data.calls.clear()
        data.work = UnsentWork.Notes(1)
        unlocked(migrated)
        session.requestSignOut().join()
        session.confirmSignOut()
        assertEquals(Screen.SIGN_IN, screen)
        settled()
        assertEquals(listOf("count", "delete all", "deleted"), data.calls)
        assertEquals(2, gateway.calls.count { it == "signedOut" })
    }

    @Test
    fun `the next sign-in waits for the notes to go, and the server does not`() = test {
        val deleting = CompletableDeferred<Unit>()
        data.beforeDelete = { deleting.await() }
        unlocked(migrated)
        session.signOut()
        assertTrue("signedOut" in gateway.calls)
        val next = session.signIn(otherUser.name, "fake-password")
        assertEquals(1, gateway.calls.count { it.startsWith("signIn") })
        deleting.complete(Unit)
        next.join()
        assertEquals(otherUser.userId, state.user?.id)
    }

    @Test
    fun `the question says what would be lost`() {
        assertTrue(SignOutCopy.body(UnsentWork.Notes(1)).startsWith("1 note has changes that have not"))
        assertTrue(SignOutCopy.body(UnsentWork.Notes(3)).startsWith("3 notes have changes that have not"))
        assertTrue(SignOutCopy.body(UnsentWork.OtherChanges()).startsWith("This phone has tag changes"))
        assertTrue(SignOutCopy.body(UnsentWork.Unknown).startsWith("This phone may hold changes"))
    }

    @Test
    fun `the question promises a sync only for what a connection sends`() {
        val promise = "They sync when this phone is online."
        for (work in listOf(UnsentWork.Notes(1), UnsentWork.OtherChanges())) assertTrue(promise in SignOutCopy.body(work))
        for (work in listOf(UnsentWork.Notes(1, hasBlocked = true), UnsentWork.OtherChanges(hasBlocked = true))) {
            assertFalse(promise in SignOutCopy.body(work))
            assertTrue("Retry blocked changes" in SignOutCopy.body(work))
        }
        assertFalse(promise in SignOutCopy.body(UnsentWork.Unknown))
    }
}
