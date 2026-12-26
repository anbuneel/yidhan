package com.yidhan.core.session

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.uuid
import com.yidhan.core.vault.AccountMetadata
import com.yidhan.core.vault.AccountMetadataReader
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.passphraseUnlock
import com.yidhan.core.vault.webAccount
import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.runBlocking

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

    /** The account each code signs in. */
    val codes = mutableMapOf<String, String>()
    var beforeExchange: suspend () -> Unit = {}

    override fun authorizeUrl(request: OAuthRequest) = "https://auth.example.test/${request.provider.id}?${request.challenge}"

    override suspend fun signIn(code: String, request: OAuthRequest): SignedInUser {
        calls += "exchange $code"
        beforeExchange()
        signInError?.let { throw it }
        val name = codes[code] ?: throw AuthGatewayException(AuthGatewayException.Reason.SERVER, "bad code")
        signedIn = name
        return SignedInUser(store(name).userId)
    }

    override suspend fun signOut() {
        calls += "signOut"
        beforeSignOut()
        signedIn = null
        calls += "signedOut"
    }
}

/** An [AppSession] over the real unlock, on one thread, with a clock the test moves. */
class SessionHarness(val scope: CoroutineScope, val gateway: FakeAuthGateway) {
    var time: Duration = 5.minutes

    /** Keys and tickets every unlock returned, whether or not the session kept them. */
    val returned = mutableListOf<PassphraseUnlock.Unlocked>()

    /** Runs once the keys exist and before the session gets them. */
    var beforeResult: suspend () -> Unit = {}

    val oauthRequest = MemoryOAuthRequestStore()
    val session = AppSession(gateway, scope, ::unlock, { time }, oauthRequest = oauthRequest)
    val state get() = session.state.value
    val screen get() = state.screen
    val heldKeys: MasterKey? get() = session.keyHolder.keys

    private suspend fun unlock(passphrase: CharArray, reader: AccountMetadataReader): PassphraseUnlock.Outcome {
        val outcome = passphraseUnlock.unlock(passphrase, reader)
        if (outcome is PassphraseUnlock.Unlocked) returned += outcome
        beforeResult()
        return outcome
    }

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

val someoneElse: LowercaseUuid = uuid("0a0b0c0d-1111-4222-8333-44445555ffff")
