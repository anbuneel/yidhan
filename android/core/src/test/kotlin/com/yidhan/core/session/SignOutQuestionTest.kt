package com.yidhan.core.session

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.SessionState.Screen
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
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

    @Test
    fun `letting go of the account asks nothing, and so deletes only what is sent`() = test {
        data.work = UnsentWork.Notes(1)
        unlocked(migrated)
        session.deletion.begin().join()
        session.deletion.letGo()
        session.deletion.confirm(FakeDeletion.PASSWORD).join()
        settled()
        assertEquals(Screen.SIGN_IN, screen)
        assertEquals(listOf("delete sent", "deleted"), data.calls)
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
