package com.yidhan.app.session

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.AuthGateway
import com.yidhan.core.session.SessionState
import com.yidhan.core.session.SignedInUser
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.FakeAccountStore
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.vaultDerivation
import kotlin.test.assertEquals
import kotlin.time.Duration
import kotlinx.coroutines.CoroutineScope

/** The app's session with the real unlock, over an account in memory. */
fun testSession(account: AccountVector, scope: CoroutineScope, now: () -> Duration): AppSession {
    val store = FakeAccountStore(account.userId, account.metadata)
    val gateway = object : AuthGateway {
        override val metadataReader = store
        override fun metadataStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) = store
        override suspend fun restoreSession(): SignedInUser? = null
        override suspend fun signIn(email: String, password: String) = SignedInUser(account.userId)
        override suspend fun signOut() = Unit
    }
    return AppSession(gateway, scope, PassphraseUnlock(vaultDerivation)::unlock, now, { vaultDerivation })
}

suspend fun AppSession.signInAndUnlock(account: AccountVector) {
    start().join()
    signIn("a@example.test", "fake-password").join()
    unlock(account.passphrase.toCharArray()).join()
    assertEquals(SessionState.Screen.UNLOCKED, state.value.screen)
}
