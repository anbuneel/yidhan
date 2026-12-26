package com.yidhan.core.session

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.uuid
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.vault.AccountMetadata
import com.yidhan.core.vault.AccountMetadataReader
import com.yidhan.core.vault.AccountMetadataStore
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.core.vault.passphraseUnlock
import com.yidhan.core.vault.readAccountOf
import com.yidhan.core.vault.vaultDerivation
import com.yidhan.core.vault.webAccount
import java.time.Instant
import kotlin.time.Duration
import kotlin.time.Duration.Companion.hours
import kotlin.time.Duration.Companion.minutes
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.JsonObject

// Every email, password, passphrase and id here is fake.

/** Holds callers until the test opens it, and tells the test when the first has arrived. */
class Gate {
    private val arrived = CompletableDeferred<Unit>()
    private val opened = CompletableDeferred<Unit>()

    suspend fun pass() {
        arrived.complete(Unit)
        opened.await()
    }

    suspend fun untilArrived() = arrived.await()
    fun open() = opened.complete(Unit)
}

/** An auth backend in memory, over the web's test accounts. */
class FakeAuthGateway(vararg accounts: AccountVector) : AuthGateway {
    /** By email: the account's name. */
    private val stores = accounts.associate { it.name to it.store() }
    private var signedIn: String? = null

    var restore: suspend () -> SignedInUser? = { null }
    var signInError: Exception? = null
    var beforeSignOut: suspend () -> Unit = {}

    /** Runs before each account read is answered, with the read's number from 1. */
    var beforeRead: suspend (Int) -> Unit = {}

    /** Every call, in order. */
    val calls = mutableListOf<String>()
    private var reads = 0

    fun store(name: String) = stores.getValue(name)
    /** Runs before each write is sent, before the session is asked whether it may. */
    var beforeWrite: suspend () -> Unit = {}

    /** Every patch sent, landed or not. */
    val writes get() = stores.values.flatMap { it.writes }

    /** The stored session a relaunch finds. */
    fun remember(account: AccountVector) {
        signedIn = account.name
        restore = { SignedInUser(account.userId) }
    }

    override val metadataReader = object : AccountMetadataReader {
        override suspend fun readAccount(): AccountMetadata {
            calls += "read"
            beforeRead(++reads)
            return store(checkNotNull(signedIn)).readAccount()
        }
    }

    override fun accountSetupStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) = metadataStore(userId, mayWrite)

    override val deletion = FakeDeletion()

    override fun metadataStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) = object : AccountMetadataStore {
        override suspend fun readAccount() = metadataReader.readAccountOf(userId)

        override suspend fun writeMetadata(patch: JsonObject) {
            calls += "write"
            beforeWrite()
            if (!mayWrite()) throw VaultProcedureException(VaultProcedureException.Reason.DISCARDED)
            store(checkNotNull(signedIn)).writeMetadata(patch)
        }
    }

    override suspend fun restoreSession(): SignedInUser? {
        calls += "restore"
        return restore()
    }

    override suspend fun signIn(email: String, password: String): SignedInUser {
        calls += "signIn $email"
        signInError?.let { throw it }
        signedIn = email
        return SignedInUser(store(email).userId)
    }

    override suspend fun signOut() {
        calls += "signOut"
        beforeSignOut()
        signedIn = null
        calls += "signedOut"
    }
}

/** The deletion calls, over one row in memory. The password and the code are fixed. */
class FakeDeletion : AccountDeletionGateway {
    var identity = DeletionIdentity(codeProvider = null, email = "a@example.test")
    var stored: AccountDeletionStatus? = null

    /** Every call, in order, with what it was given. */
    val calls = mutableListOf<String>()

    /** Runs before each call is answered, with the call's name. */
    var before: suspend (String) -> Unit = {}
    private var tokens = 0

    private suspend fun call(name: String, detail: String = "") {
        calls += "$name $detail".trim()
        before(name)
    }

    override suspend fun identity(userId: LowercaseUuid): DeletionIdentity {
        call("identity")
        return identity
    }

    override suspend fun status(userId: LowercaseUuid): AccountDeletionStatus? {
        // As the server saw it when it read, however long the answer takes.
        val read = stored
        call("status")
        return read
    }

    override suspend fun confirmPassword(userId: LowercaseUuid, password: String) = confirmed(userId, "password", password, PASSWORD)

    override suspend fun sendCode(userId: LowercaseUuid) = call("sendCode")

    override suspend fun confirmCode(userId: LowercaseUuid, code: String) = confirmed(userId, "code", code, CODE)

    private suspend fun confirmed(userId: LowercaseUuid, name: String, given: String, right: String): DeletionConfirmation {
        call(name, given)
        if (given != right) throw AccountDeletionException(AccountDeletionException.Reason.VERIFICATION_FAILED)
        return DeletionConfirmation(userId, "token-${++tokens}")
    }

    override suspend fun request(confirmation: DeletionConfirmation): AccountDeletionStatus {
        call("request", confirmation.token)
        return waiting.also { stored = it }
    }

    override suspend fun cancel(userId: LowercaseUuid) {
        call("cancel")
        stored = null
    }

    companion object {
        const val PASSWORD = "fake password 1"
        const val CODE = "123456"
        val waiting = AccountDeletionStatus("pending", Instant.parse("2027-01-09T10:00:00Z"), isCancelled = false)
    }
}

/** An [AppSession] over the real unlock, on one thread, with a clock the test moves. */
class SessionHarness(private val scope: CoroutineScope, val gateway: FakeAuthGateway) {
    var time: Duration = 5.minutes

    /** Keys and tickets every unlock returned, whether or not the session kept them. */
    val returned = mutableListOf<PassphraseUnlock.Unlocked>()

    /** Runs once the keys exist and before the session gets them. */
    var beforeResult: suspend () -> Unit = {}

    /** The follow-ups and the recovery wait here before Argon2id. */
    var beforeDerivation: suspend () -> Unit = {}

    val session = AppSession(gateway, scope, ::unlock, { time }, {
        beforeDerivation()
        vaultDerivation
    })
    val state get() = session.state.value
    val screen get() = state.screen
    val heldKeys: MasterKey? get() = session.keyHolder.keys

    private suspend fun unlock(passphrase: CharArray, reader: AccountMetadataReader): PassphraseUnlock.Outcome {
        val outcome = passphraseUnlock.unlock(passphrase, reader)
        if (outcome is PassphraseUnlock.Unlocked) returned += outcome
        beforeResult()
        return outcome
    }

    /** Waits for everything the session started, the follow-ups included. */
    suspend fun settled() = scope.coroutineContext.job.children.toList().joinAll()

    suspend fun signedIn(account: AccountVector) = apply {
        session.start().join()
        session.signIn(account.name, "fake-password").join()
    }

    suspend fun unlocked(account: AccountVector) = apply {
        signedIn(account)
        session.unlock(account.passphrase.toCharArray()).join()
    }

    suspend fun wrongPassphrase() = session.unlock("not the passphrase 1".toCharArray()).join()
}

val migrated get() = webAccount("migrated")

/** The other accounts all share one user id. */
val otherUser get() = webAccount("migrated-other-user")

/** Runs on real dispatchers: the unlock moves its work to another thread. */
fun sessionTest(vararg accounts: AccountVector = arrayOf(migrated), body: suspend SessionHarness.() -> Unit) = runBlocking {
    SessionHarness(this, FakeAuthGateway(*accounts)).body()
}

/** Every way the keys go away, by the screen it ends on. */
val waysOut: List<Triple<String, Screen, SessionHarness.() -> Unit>> = listOf(
    Triple("lock", Screen.LOCKED) { session.lock() },
    Triple("sign-out", Screen.SIGN_IN) { session.signOut() },
    Triple("auto-lock", Screen.LOCKED) {
        session.didEnterBackground()
        time += 1.hours
        session.didBecomeActive()
    },
)

val someoneElse: LowercaseUuid = uuid("0a0b0c0d-1111-4222-8333-44445555ffff")
