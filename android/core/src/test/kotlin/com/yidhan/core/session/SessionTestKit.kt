package com.yidhan.core.session

import com.yidhan.core.biometric.FakeBiometricStore
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import com.yidhan.core.crypto.uuid
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.sync.ClientVersionGate
import com.yidhan.core.sync.ClientVersionRead
import com.yidhan.core.sync.ClientVersionReader
import com.yidhan.core.vault.AccountMetadata
import com.yidhan.core.vault.AccountMetadataReader
import com.yidhan.core.vault.AccountMetadataStore
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.FakeKeyRecordStorage
import com.yidhan.core.vault.MovedMarker
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.VaultProcedureException
import com.yidhan.core.vault.passphraseUnlock
import com.yidhan.core.vault.readAccountOf
import com.yidhan.core.vault.vaultDerivation
import com.yidhan.core.vault.webAccount
import kotlin.time.Duration
import kotlin.time.Duration.Companion.hours
import kotlin.time.Duration.Companion.minutes
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.job
import kotlinx.coroutines.joinAll
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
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

    /** Fails, and does not hang, when nobody comes. */
    suspend fun untilArrived() = withTimeout(30.seconds) { arrived.await() }
    fun open() = opened.complete(Unit)
}

/** An auth backend in memory, over the web's test accounts. */
class FakeAuthGateway(vararg accounts: AccountVector) : AuthGateway {
    /** By email: the account's name. */
    private val stores = accounts.associate { it.name to it.store() }
    private var signedIn: String? = null

    override var beforeRequests: suspend () -> Unit = {}

    /** Any request that is not a read of the account: a pull, a send, a letter. */
    suspend fun request(name: String = "request") {
        beforeRequests()
        calls += name
    }

    var restore: suspend () -> SignedInUser? = { null }
    var signInError: Exception? = null
    var beforeSignOut: suspend () -> Unit = {}

    /** Runs before each account read is answered, with the read's number from 1. */
    var beforeRead: suspend (Int) -> Unit = {}

    /** Runs once the server has read the account, while its answer is on the way. */
    var afterRead: suspend (Int) -> Unit = {}

    /** Every call, in order. */
    val calls = mutableListOf<String>()
    private var reads = 0
    var minAndroidVersion: ClientVersionRead = ClientVersionRead.MinVersion(1)
    override val clientVersionReader = ClientVersionReader { minAndroidVersion }

    fun store(name: String) = stores.getValue(name)
    /** Runs before each write is sent, before the session is asked whether it may. */
    var beforeWrite: suspend () -> Unit = {}

    /** Runs once a write may go, before the server has it. */
    var afterMayWrite: suspend () -> Unit = {}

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
            val read = ++reads
            beforeRead(read)
            val account = store(checkNotNull(signedIn)).readAccount().also { afterRead(read) }
            // A key with no salt is in no row of the table: the real reader finds it in `user_metadata`.
            if ("encryption_salt" !in account.metadata && MovedMarker.saysSetUp(account.metadata)) {
                throw AuthGatewayException(AuthGatewayException.Reason.KEY_NOT_IN_TABLE)
            }
            return account
        }
    }

    override fun accountSetupStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) = metadataStore(userId, mayWrite)

    /** The accounts whose `user_metadata` was asked to hold the marker, in order. */
    val marked = mutableListOf<LowercaseUuid>()

    override suspend fun markMetadataMoved(userId: LowercaseUuid) {
        beforeRequests()
        marked += userId
    }

    override val deletion = FakeDeletion()

    override fun metadataStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) = object : AccountMetadataStore {
        override suspend fun readAccount() = metadataReader.readAccountOf(userId)

        override suspend fun writeMetadata(patch: JsonObject) {
            calls += "write"
            beforeWrite()
            if (!mayWrite()) throw VaultProcedureException(VaultProcedureException.Reason.DISCARDED)
            afterMayWrite()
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
class SessionHarness(
    val scope: CoroutineScope,
    val gateway: FakeAuthGateway,
    val biometrics: FakeBiometricStore = FakeBiometricStore(),
    val copy: FakeKeyRecordStorage = FakeKeyRecordStorage(),
    val clientVersionGate: ClientVersionGate = ClientVersionGate(),
) {
    var time: Duration = 5.minutes

    /** Keys and tickets every unlock returned, whether or not the session kept them. */
    val returned = mutableListOf<PassphraseUnlock.Unlocked>()

    /** Runs once the keys exist and before the session gets them. */
    var beforeResult: suspend () -> Unit = {}

    val oauthRequest = MemoryOAuthRequestStore()

    /** The follow-ups and the recovery wait here before Argon2id. */
    var beforeDerivation: suspend () -> Unit = {}

    /** The reader's auto-lock choice. Null: never. */
    var autoLockAfter: (LowercaseUuid) -> Duration? = { AppSession.DEFAULT_AUTO_LOCK }

    /** The notes on this phone. Null: none are kept. */
    var accountData: AccountData? = null

    val session = AppSession(gateway, scope, ::unlock, { time }, {
        beforeDerivation()
        vaultDerivation
    }, { autoLockAfter(it) }, oauthRequest, biometrics, copy, { accountData }, clientVersionGate)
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
    Triple("auto-lock in the background", Screen.LOCKED) {
        session.didEnterBackground()
        time += 1.hours
        session.lockWhenDue()
    },
)

val someoneElse: LowercaseUuid = uuid("0a0b0c0d-1111-4222-8333-44445555ffff")
