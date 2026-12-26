package com.yidhan.core.session

import com.yidhan.core.session.DeletionState.Step
import com.yidhan.core.session.FakeDeletion.Companion.CODE
import com.yidhan.core.session.FakeDeletion.Companion.PASSWORD
import com.yidhan.core.session.FakeDeletion.Companion.waiting
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.vault.webAccount
import java.time.Instant
import java.time.ZoneOffset
import java.util.Locale
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.Job

private val offline get() = AuthGatewayException(AuthGatewayException.Reason.NETWORK)
private val farewell = DeletionCopy.farewell(DeletionCopy.date(waiting.releaseAt))

/** The deletion request, its proof and its cancel. Every password, code and token is fake. */
class DeletionFlowTest {
    private val SessionHarness.deletion get() = session.deletion
    private val SessionHarness.server get() = gateway.deletion
    private val SessionHarness.shown get() = deletion.state.value

    /** Unlocked, with the calls so far forgotten. */
    private fun deletionTest(codeProvider: String? = null, body: suspend SessionHarness.() -> Unit) = sessionTest {
        server.identity = DeletionIdentity(codeProvider, "a@example.test")
        unlocked(migrated)
        body()
    }

    private suspend fun SessionHarness.toConfirm() {
        deletion.begin().join()
        deletion.letGo()
        assertIs<Step.Confirm>(shown.step)
        server.calls.clear()
    }

    private suspend fun SessionHarness.toCode() {
        toConfirm()
        deletion.sendCode().join()
    }

    // What is not proof

    @Test
    fun `a wrong password, the typed email and an empty field request nothing`() = deletionTest {
        toConfirm()
        for ((secret, text) in listOf(
            "not the password" to DeletionCopy.WRONG_SECRET,
            "a@example.test" to DeletionCopy.WRONG_SECRET,
            // As typed: the server compares it.
            " $PASSWORD" to DeletionCopy.WRONG_SECRET,
            "" to DeletionCopy.EMPTY_PASSWORD,
            "  " to DeletionCopy.EMPTY_PASSWORD,
        )) {
            deletion.confirm(secret).join()
            assertEquals(text, shown.error, secret)
            assertIs<Step.Confirm>(shown.step)
        }
        assertTrue(server.calls.none { it.startsWith("request") })
        assertEquals(3, server.calls.size, "an empty field is not sent")
        assertEquals(Screen.UNLOCKED, screen)
        assertNull(server.stored)
    }

    @Test
    fun `an account with a provider needs the emailed code, and a password is never its proof`() = deletionTest("Google") {
        toConfirm()
        // No code was sent, so there is nothing to confirm.
        deletion.confirm(PASSWORD).join()
        deletion.confirm(CODE).join()
        assertEquals(emptyList(), server.calls)
        deletion.sendCode().join()
        deletion.confirm(PASSWORD).join()
        assertEquals(DeletionCopy.WRONG_SECRET, shown.error)
        assertEquals(true, assertIs<Step.Confirm>(shown.step).codeSent, "a wrong code can be typed again")
        deletion.confirm(" ").join()
        assertEquals(DeletionCopy.EMPTY_CODE, shown.error)
        assertEquals(listOf("sendCode", "code $PASSWORD"), server.calls)
        // A code pasted with a space around it is the same code.
        deletion.confirm(" $CODE ").join()
        assertEquals(listOf("sendCode", "code $PASSWORD", "code $CODE", "request token-1"), server.calls)
        assertEquals(Screen.SIGN_IN, screen)
    }

    @Test
    fun `an account with a password is sent no code`() = deletionTest {
        toConfirm()
        deletion.sendCode().join()
        assertEquals(emptyList(), server.calls)
    }

    // Where it should not fire

    @Test
    fun `nothing is asked for before each step is reached`() = sessionTest {
        suspend fun tryAll() {
            deletion.letGo()
            deletion.sendCode().join()
            deletion.confirm(PASSWORD).join()
            deletion.stay().join()
            deletion.continueLettingGo()
            assertNull(shown.step)
        }
        deletion.begin().join()
        deletion.checkAfterSignIn().join()
        tryAll()
        assertEquals(emptyList(), server.calls, "signed out")
        unlocked(migrated)
        tryAll()
        assertEquals(emptyList(), server.calls)
        assertEquals(Screen.UNLOCKED, screen)
    }

    @Test
    fun `leaving while the proof is checked sends no request and closes the step`() {
        for ((name, landing, leave) in waysOut) deletionTest {
            toConfirm()
            val gate = Gate()
            server.before = { gate.pass() }
            val confirm = deletion.confirm(PASSWORD)
            gate.untilArrived()
            leave()
            gate.open()
            confirm.join()
            assertEquals(listOf("password $PASSWORD"), server.calls, name)
            assertEquals(DeletionState(), shown, name)
            assertEquals(landing, screen, name)
        }
    }

    @Test
    fun `leaving closes every step of letting go, and a late answer opens none`() {
        for ((name, _, leave) in waysOut) {
            for (reach in listOf<suspend SessionHarness.() -> Unit>({ deletion.begin().join() }, { toConfirm() })) deletionTest {
                reach()
                assertNotNull(shown.step)
                leave()
                assertEquals(DeletionState(), shown, name)
            }
            for (call in listOf("status", "identity", "sendCode")) deletionTest("GitHub") {
                val gate = Gate()
                val waits: suspend (String) -> Unit = { if (it == call) gate.pass() }
                val running: Job
                if (call == "sendCode") {
                    toConfirm()
                    server.before = waits
                    running = deletion.sendCode()
                } else {
                    server.before = waits
                    running = deletion.begin()
                }
                gate.untilArrived()
                leave()
                gate.open()
                running.join()
                assertEquals(DeletionState(), shown, "$name during $call")
            }
        }
    }

    @Test
    fun `Cancel stops the first read, and not a check on its way`() = deletionTest {
        val gate = Gate()
        server.before = { gate.pass() }
        val begin = deletion.begin()
        gate.untilArrived()
        deletion.cancel()
        gate.open()
        begin.join()
        assertEquals(DeletionState(), shown)

        server.before = {}
        toConfirm()
        val check = Gate()
        server.before = { if (it == "password") check.pass() }
        val confirm = deletion.confirm(PASSWORD)
        check.untilArrived()
        deletion.cancel()
        assertTrue(shown.isWorking)
        // A second tap.
        deletion.confirm(PASSWORD).join()
        check.open()
        confirm.join()
        assertEquals(listOf("password $PASSWORD", "request token-1"), server.calls)
    }

    @Test
    fun `an answer for the last account changes nothing for the next one`() = sessionTest(migrated, otherUser) {
        server.stored = waiting
        signedIn(migrated)
        val gate = Gate()
        server.before = { gate.pass() }
        val check = deletion.checkAfterSignIn()
        gate.untilArrived()
        session.signOut().join()
        session.signIn(otherUser.name, "fake-password").join()
        gate.open()
        check.join()
        assertEquals(DeletionState(), shown)
    }

    @Test
    fun `a request already waiting is shown, and no other is asked for`() = deletionTest {
        server.stored = waiting
        deletion.begin().join()
        assertEquals(Step.WelcomeBack(waiting), shown.step)
        assertEquals(listOf("status"), server.calls)
        deletion.cancel()
        assertEquals(Step.WelcomeBack(waiting), shown.step)
    }

    @Test
    fun `an old request that was cancelled or carried out does not stand in the way`() {
        for (old in listOf(waiting.copy(status = "cancelled", isCancelled = true), waiting.copy(isCancelled = true), waiting.copy(status = "released"), waiting.copy(status = "new word"))) {
            deletionTest {
                server.stored = old
                deletion.checkAfterSignIn().join()
                assertNull(shown.step, old.toString())
                deletion.begin().join()
                assertIs<Step.Explain>(shown.step, old.toString())
            }
        }
    }

    // Failures

    @Test
    fun `a refused token asks for the proof again, and a code is used up by it`() {
        val refused = AccountDeletionException(AccountDeletionException.Reason.CONFIRMATION_REFUSED)
        deletionTest {
            toConfirm()
            server.before = { if (it == "request") throw refused }
            deletion.confirm(PASSWORD).join()
            assertEquals(DeletionCopy.CONFIRMATION_REFUSED, shown.error)
            assertEquals(Screen.UNLOCKED, screen)
            server.before = {}
            deletion.confirm(PASSWORD).join()
            assertEquals(listOf("password $PASSWORD", "request token-1", "password $PASSWORD", "request token-2"), server.calls)
        }
        deletionTest("Google") {
            toCode()
            server.before = { if (it == "request") throw refused }
            deletion.confirm(CODE).join()
            assertEquals(DeletionCopy.CONFIRMATION_REFUSED, shown.error)
            assertEquals(false, assertIs<Step.Confirm>(shown.step).codeSent)
        }
    }

    @Test
    fun `a request whose answer was lost is found, and one that did not arrive says so`() {
        deletionTest {
            toConfirm()
            server.before = {
                if (it == "request") {
                    server.stored = waiting
                    throw offline
                }
            }
            deletion.confirm(PASSWORD).join()
            assertEquals(Screen.SIGN_IN, screen)
            assertEquals(DeletionState(banner = farewell), shown)
        }
        deletionTest {
            toConfirm()
            server.before = { if (it == "request") throw offline }
            deletion.confirm(PASSWORD).join()
            assertEquals(DeletionCopy.OFFLINE, shown.error)
            assertEquals(Screen.UNLOCKED, screen)
        }
    }

    @Test
    fun `a failed start stays open to try again, and a refused session goes to sign-in`() = deletionTest {
        server.before = { throw offline }
        deletion.begin().join()
        assertEquals(DeletionState(Step.Opening, error = DeletionCopy.OFFLINE), shown)
        server.before = {}
        deletion.begin().join()
        assertIs<Step.Explain>(shown.step)
        assertNull(shown.error)
        deletion.cancel()
        server.before = { throw AuthGatewayException(AuthGatewayException.Reason.SESSION_REJECTED) }
        deletion.begin().join()
        assertEquals(SessionState(Screen.SIGN_IN), state)
        assertEquals(DeletionState(), shown)
    }

    @Test
    fun `the server's words are never shown`() {
        assertEquals(DeletionCopy.GENERIC, DeletionCopy.of(AuthGatewayException(AuthGatewayException.Reason.SERVER, "fake detail")))
        assertEquals(DeletionCopy.GENERIC, DeletionCopy.of(IllegalStateException("fake detail")))
        assertEquals("DeletionConfirmation", DeletionConfirmation(someoneElse, "fake-token").toString())
    }

    // The whole way

    @Test
    fun `the password asks for the deletion and signs out, and the next sign-in can cancel it`() = deletionTest {
        deletion.begin().join()
        assertEquals("a@example.test", assertIs<Step.Explain>(shown.step).identity.email)
        deletion.letGo()
        val key = assertNotNull(heldKeys)
        deletion.confirm(PASSWORD).join()
        settled()
        assertEquals(listOf("status", "identity", "password $PASSWORD", "request token-1"), server.calls)
        assertTrue(key.isWiped)
        assertEquals(SessionState(Screen.SIGN_IN), state)
        assertEquals("signedOut", gateway.calls.last())
        assertEquals(DeletionState(banner = farewell), shown)

        signedIn(migrated)
        assertEquals(DeletionState(), shown, "the farewell goes when someone signs in")
        deletion.checkAfterSignIn().join()
        assertEquals(Step.WelcomeBack(waiting), shown.step)
        // It stays over an unlock and a lock.
        session.unlock(migrated.passphrase.toCharArray()).join()
        session.lock()
        assertEquals(Step.WelcomeBack(waiting), shown.step)
        deletion.stay().join()
        assertNull(server.stored)
        assertEquals(DeletionState(banner = DeletionCopy.WELCOME_HOME), shown)
        assertEquals(Screen.LOCKED, screen)
    }

    @Test
    fun `a slow read of the status does not undo Stay, and each sign-in is asked once`() = deletionTest {
        server.stored = waiting
        val gate = Gate()
        server.before = { if (server.calls == listOf("status")) gate.pass() }
        val slow = deletion.checkAfterSignIn()
        gate.untilArrived()
        deletion.begin().join()
        deletion.stay().join()
        gate.open()
        slow.join()
        assertNull(shown.step)
        val calls = server.calls.size
        deletion.checkAfterSignIn().join()
        assertEquals(calls, server.calls.size)
    }

    @Test
    fun `Stay that fails keeps the request on screen, and continuing signs out and keeps it`() = deletionTest {
        server.stored = waiting
        server.before = { throw offline }
        deletion.checkAfterSignIn().join()
        assertEquals(DeletionState(), shown, "a read that fails says nothing")
        server.before = {}
        deletion.checkAfterSignIn().join()
        server.before = { throw offline }
        deletion.stay().join()
        assertEquals(DeletionState(Step.WelcomeBack(waiting), error = DeletionCopy.OFFLINE), shown)
        deletion.continueLettingGo()
        settled()
        assertEquals(Screen.SIGN_IN, screen)
        assertEquals(waiting, server.stored)
        assertEquals(DeletionState(), shown)
    }

    @Test
    fun `a new account is offered Welcome back too`() = sessionTest(webAccount("no-salt")) {
        server.stored = waiting
        signedIn(webAccount("no-salt"))
        deletion.checkAfterSignIn().join()
        assertEquals(Screen.SET_UP, screen)
        assertEquals(Step.WelcomeBack(waiting), shown.step)
        deletion.stay().join()
        assertEquals(Screen.SET_UP, screen)
    }

    // The web's rules

    @Test
    fun `the proof follows how the account signs in`() {
        fun label(provider: String?, vararg identities: String) = DeletionIdentity.of(provider, identities.toList(), null).codeProvider
        assertNull(label("email", "email"))
        assertNull(label(null))
        assertEquals("Google", label("google", "google"))
        assertEquals("GitHub", label("github"))
        assertEquals("your sign-in provider", label("email", "email", "google"))
        assertEquals("your sign-in provider", label("apple", "apple"))
    }

    @Test
    fun `days and dates read as on the web`() {
        val now = Instant.parse("2026-12-26T10:00:00Z")
        fun days(seconds: Long) = waiting.copy(releaseAt = now.plusSeconds(seconds)).daysRemaining(now)
        assertEquals(listOf(0, 0, 1, 1, 2, 14), listOf(-90_000L, 0, 1, 86_400, 86_401, 14 * 86_400).map(::days))
        assertEquals("Deleted today, unless you choose Stay.", DeletionCopy.deletedIn(0))
        assertEquals("Deleted in 1 day, unless you choose Stay.", DeletionCopy.deletedIn(1))
        assertEquals("Deleted in 14 days, unless you choose Stay.", DeletionCopy.deletedIn(14))
        assertEquals("9 January 2027", DeletionCopy.date(waiting.releaseAt, ZoneOffset.UTC, Locale.UK))
        assertEquals("January 9, 2027", DeletionCopy.date(waiting.releaseAt, ZoneOffset.UTC, Locale.US))
        assertTrue(waiting.isActive && waiting.copy(status = "processing").isActive && waiting.copy(status = "failed").isActive)
    }
}
