package com.yidhan.supabase

import com.yidhan.core.session.AccountDeletionException
import com.yidhan.core.session.AccountDeletionException.Reason
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.AuthGatewayException
import com.yidhan.core.session.DeletionConfirmation
import com.yidhan.core.session.DeletionCopy
import com.yidhan.core.session.DeletionIdentity
import com.yidhan.core.session.DeletionState.Step
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.CANCEL_DELETION
import com.yidhan.supabase.RecordingServer.Companion.CONFIRM
import com.yidhan.supabase.RecordingServer.Companion.DELETION_STATUS
import com.yidhan.supabase.RecordingServer.Companion.EMAIL
import com.yidhan.supabase.RecordingServer.Companion.EMAILED_CODE
import com.yidhan.supabase.RecordingServer.Companion.GET_USER
import com.yidhan.supabase.RecordingServer.Companion.LOGOUT
import com.yidhan.supabase.RecordingServer.Companion.REFRESH
import com.yidhan.supabase.RecordingServer.Companion.REQUEST_DELETION
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.Job
import kotlinx.coroutines.job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** What the recorder calls the status read when a test scripts its answer. */
private const val STATUS_TABLE = "account_deletion_requests"

/** The deletion calls at the wire. Every password, code and token is fake. */
class AccountDeletionTest {
    private val account: AccountVector = webAccount("migrated")
    private val statusLine = DELETION_STATUS + account.userId

    private class Setup(val server: RecordingServer, val gateway: SupabaseAuthGateway, val session: AppSession, private val job: Job) {
        /** Waits for the jobs the app started by itself, such as the sign-out after a request. */
        suspend fun settled() = job.children.toList().joinAll()

        val step get() = session.deletion.state.value.step
        val error get() = session.deletion.state.value.error

        suspend fun toConfirm() {
            session.deletion.begin().join()
            session.deletion.letGo()
            assertIs<Step.Confirm>(step)
        }

        /** What went out to the deletion's endpoints, without the reads. */
        val sent get() = server.requests.filter { it.line in setOf(CONFIRM, REQUEST_DELETION, CANCEL_DELETION) }
        fun body(line: String) = Json.parseToJsonElement(sent.last { it.line == line }.body)
    }

    private fun deletionTest(provider: String = "email", body: suspend Setup.() -> Unit) = runBlocking {
        val server = RecordingServer(account).apply { deletionAllowed = true }
        server.account(account.name).provider = provider
        val gateway = server.gateway()
        val session = appSession(gateway)
        session.start().join()
        session.signIn(account.name, PASSWORD).join()
        session.unlock(account.passphrase.toCharArray()).join()
        Setup(server, gateway, session, coroutineContext.job).apply {
            // The question about the marker goes out beside the unlock. The tests count what follows it.
            settled()
            body()
        }
        coroutineContext.job.children.toList().joinAll()
        assertEquals(emptyList(), server.violations)
        assertEquals(account.metadata, server.account(account.name).vault)
    }

    private fun json(vararg fields: Pair<String, String>) = JsonObject(fields.associate { (name, value) -> name to JsonPrimitive(value) })

    // What is not proof

    @Test
    fun `a wrong password or the typed email requests nothing and does not end the session`() = deletionTest {
        toConfirm()
        for (secret in listOf("not the password", EMAIL)) {
            session.deletion.confirm(secret).join()
            assertEquals(DeletionCopy.WRONG_SECRET, error)
        }
        assertEquals(listOf(CONFIRM, CONFIRM), sent.map { it.line })
        assertNull(server.account(account.name).deletion)
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertNotNull(gateway.restoreSession())
    }

    @Test
    fun `a Google account sends the emailed code for the server to check, and never a password`() = deletionTest("google") {
        session.deletion.begin().join()
        assertEquals(DeletionIdentity("Google", EMAIL), assertIs<Step.Explain>(step).identity)
        session.deletion.letGo()
        session.deletion.confirm(EMAILED_CODE).join()
        assertEquals(emptyList(), sent, "no code was sent yet")
        session.deletion.sendCode().join()
        assertEquals(json("action" to "account_deletion", "method" to "email_otp_start"), body(CONFIRM))
        session.deletion.confirm("999999").join()
        assertEquals(DeletionCopy.WRONG_SECRET, error)
        assertNull(server.account(account.name).deletion)
        session.deletion.confirm(EMAILED_CODE).join()
        assertEquals(json("action" to "account_deletion", "method" to "email_otp_verify", "otp" to EMAILED_CODE), body(CONFIRM))
        assertEquals(listOf(CONFIRM, CONFIRM, CONFIRM, REQUEST_DELETION), sent.map { it.line })
        assertNotNull(server.account(account.name).deletion)
        assertEquals(Screen.SIGN_IN, session.state.value.screen)
    }

    @Test
    fun `a code that was not sent says so`() = deletionTest("github") {
        toConfirm()
        for (reply in listOf(Scripted.PretendOnly, Scripted.Reply(500), Scripted.Reply(401))) {
            server.script(CONFIRM, reply)
            session.deletion.sendCode().join()
            assertEquals(DeletionCopy.CODE_NOT_SENT, error)
            assertEquals(false, assertIs<Step.Confirm>(step).codeSent)
        }
    }

    // Where it should not fire

    @Test
    fun `nothing is sent for a user who is not the one signed in`() = deletionTest {
        val other = webAccount("migrated-other-user").userId
        val confirmation = gateway.deletion.confirmPassword(account.userId, PASSWORD)
        val before = server.requests.size
        for (call in listOf<suspend () -> Any?>(
            { gateway.deletion.identity(other) },
            { gateway.deletion.status(other) },
            { gateway.deletion.confirmPassword(other, PASSWORD) },
            { gateway.deletion.sendCode(other) },
            { gateway.deletion.confirmCode(other, EMAILED_CODE) },
            { gateway.deletion.request(DeletionConfirmation(other, confirmation.token)) },
            { gateway.deletion.cancel(other) },
        )) {
            assertEquals(VaultProcedureException.Reason.ACCOUNT_CHANGED, assertFailsWith<VaultProcedureException> { call() }.reason)
        }
        assertEquals(before, server.requests.size)
    }

    @Test
    fun `a token works once, and a made-up one never does`() = deletionTest {
        val confirmation = gateway.deletion.confirmPassword(account.userId, PASSWORD)
        assertEquals(Instant.parse("2027-01-09T10:00:00.123456Z"), gateway.deletion.request(confirmation).releaseAt)
        for (token in listOf(confirmation.token, "", "made-up-token-made-up-token-made-up")) {
            val refused = assertFailsWith<AccountDeletionException> {
                gateway.deletion.request(DeletionConfirmation(account.userId, token))
            }
            assertEquals(Reason.CONFIRMATION_REFUSED, refused.reason)
        }
        // A refused token is a 403. That is not the end of the session.
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        assertNotNull(gateway.deletion.status(account.userId))
    }

    @Test
    fun `signing in and unlocking send nothing but the read of the status`() = deletionTest {
        session.deletion.checkAfterSignIn().join()
        assertEquals(emptyList(), sent)
        assertEquals(1, server.lines.count { it == statusLine })
    }

    // Answers

    @Test
    fun `each refusal has its own reason, and none holds the server's words`() = deletionTest {
        val confirmation = gateway.deletion.confirmPassword(account.userId, PASSWORD)
        server.script(REQUEST_DELETION, Scripted.Reply(400, "55000", "fake detail"))
        assertEquals(Reason.ALREADY_PROCESSING, assertFailsWith<AccountDeletionException> { gateway.deletion.request(confirmation) }.reason)
        server.script(CANCEL_DELETION, Scripted.Reply(400, "55000", "fake detail"))
        assertEquals(Reason.ALREADY_PROCESSING, assertFailsWith<AccountDeletionException> { gateway.deletion.cancel(account.userId) }.reason)
        for ((line, call) in listOf<Pair<String, suspend () -> Any?>>(
            REQUEST_DELETION to { gateway.deletion.request(confirmation) },
            CONFIRM to { gateway.deletion.confirmPassword(account.userId, PASSWORD) },
            CANCEL_DELETION to { gateway.deletion.cancel(account.userId) },
            STATUS_TABLE to { gateway.deletion.status(account.userId) },
            GET_USER to { gateway.deletion.identity(account.userId) },
        )) for (reply in listOf(Scripted.Reply(500, "", "fake detail"), Scripted.NoConnection)) {
            server.script(line, reply)
            val error = assertFailsWith<AuthGatewayException>(line) { call() }
            assertEquals(if (reply is Scripted.Reply) AuthGatewayException.Reason.SERVER else AuthGatewayException.Reason.NETWORK, error.reason)
            assertEquals("", error.serverMessage)
        }
        for (line in listOf(REQUEST_DELETION, CONFIRM, STATUS_TABLE)) {
            server.script(line, Scripted.PretendOnly)
            assertFailsWith<AuthGatewayException>(line) {
                when (line) {
                    REQUEST_DELETION -> gateway.deletion.request(confirmation)
                    CONFIRM -> gateway.deletion.confirmPassword(account.userId, PASSWORD)
                    else -> gateway.deletion.status(account.userId)
                }
            }
        }
    }

    @Test
    fun `a token that ran out is refreshed once, and a wrong password never refreshes`() = deletionTest {
        fun refreshes() = server.lines.count { it == REFRESH }
        session.deletion.checkAfterSignIn().join()
        val confirmation = gateway.deletion.confirmPassword(account.userId, PASSWORD)
        for (call in listOf<suspend () -> Unit>(
            { gateway.deletion.status(account.userId) },
            { gateway.deletion.identity(account.userId) },
            { gateway.deletion.cancel(account.userId) },
        )) {
            val before = refreshes()
            server.revoke(account.name, accessOnly = true)
            call()
            assertEquals(before + 1, refreshes())
        }
        val before = refreshes()
        server.script(REQUEST_DELETION, Scripted.Reply(401, "PGRST301"))
        assertTrue(gateway.deletion.request(confirmation).isActive)
        assertEquals(before + 1, refreshes())
        assertFailsWith<AccountDeletionException> { gateway.deletion.confirmPassword(account.userId, "not the password") }
        assertEquals(before + 1, refreshes())
    }

    // The whole way

    @Test
    fun `the password is checked, the request is sent once, and the app signs out`() = deletionTest {
        toConfirm()
        session.deletion.confirm(PASSWORD).join()
        val (check, request) = sent
        assertEquals(json("action" to "account_deletion", "method" to "password", "password" to PASSWORD), Json.parseToJsonElement(check.body))
        assertEquals(REQUEST_DELETION, request.line)
        assertEquals(setOf("confirmation_token"), (Json.parseToJsonElement(request.body) as JsonObject).keys)
        assertEquals(2, sent.size)
        for (sent in sent) assertEquals("Bearer access-1", sent.authorization)
        assertEquals(Screen.SIGN_IN, session.state.value.screen)
        settled()
        assertNull(gateway.restoreSession())
        assertTrue(server.account(account.name).confirmations.isEmpty())
    }

    @Test
    fun `Stay after the next sign-in cancels, and cancelling nothing is not a failure`() = deletionTest {
        gateway.deletion.cancel(account.userId)
        toConfirm()
        server.script(REQUEST_DELETION, Scripted.LoseTheAnswer)
        session.deletion.confirm(PASSWORD).join()
        assertEquals(Screen.SIGN_IN, session.state.value.screen, "the lost answer was found by a read")
        session.signOut().join()

        session.signIn(account.name, PASSWORD).join()
        session.deletion.checkAfterSignIn().join()
        assertIs<Step.WelcomeBack>(step)
        session.deletion.stay().join()
        assertEquals(DeletionCopy.WELCOME_HOME, session.deletion.state.value.banner)
        assertEquals(JsonObject(emptyMap()), body(CANCEL_DELETION))
        assertEquals(false, assertNotNull(gateway.deletion.status(account.userId)).isActive)
        assertEquals(1, server.lines.count { it == LOGOUT })
    }

    @Test
    fun `Stay shows already processing when cancel is refused with 55000`() = deletionTest {
        toConfirm()
        session.deletion.confirm(PASSWORD).join()
        session.signOut().join()

        session.signIn(account.name, PASSWORD).join()
        session.deletion.checkAfterSignIn().join()
        assertIs<Step.WelcomeBack>(step)
        server.script(CANCEL_DELETION, Scripted.Reply(400, "55000", "fake detail"))
        session.deletion.stay().join()

        assertEquals(DeletionCopy.ALREADY_PROCESSING, error)
        assertIs<Step.WelcomeBack>(step)
        assertNull(session.deletion.state.value.banner)
    }
}
