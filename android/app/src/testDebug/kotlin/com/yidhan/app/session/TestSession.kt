package com.yidhan.app.session

import androidx.test.core.app.ApplicationProvider
import com.yidhan.app.library.LibraryTools
import com.yidhan.app.library.SyncedNotes
import com.yidhan.core.biometric.BiometricStore
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.testEngine
import com.yidhan.core.export.AccountExportDetails
import com.yidhan.core.export.AccountLetter
import com.yidhan.core.library.Library
import com.yidhan.core.session.AccountData
import com.yidhan.core.session.AccountDeletionGateway
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.AuthGateway
import com.yidhan.core.session.FakeDeletion
import com.yidhan.core.session.OAuthRequest
import com.yidhan.core.session.SessionState
import com.yidhan.core.session.SignedInUser
import com.yidhan.core.settings.AppSettings
import com.yidhan.core.settings.SettingsStorage
import com.yidhan.core.vault.AccountMetadataStore
import com.yidhan.core.vault.AccountVector
import com.yidhan.core.vault.FakeAccountStore
import com.yidhan.core.vault.KeyRecordStorage
import com.yidhan.core.vault.PassphraseUnlock
import com.yidhan.core.vault.vaultDerivation
import kotlin.test.assertEquals
import kotlin.time.Duration
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers

/** One account in memory in place of a Supabase project. Every sign-in, by any way, is to that account. */
class AccountGateway(
    private val account: AccountVector,
    /** A sign-in from before is found at launch. */
    private val isRemembered: Boolean = false,
    override val deletion: AccountDeletionGateway = FakeDeletion(),
    /** The account on the server. Another gateway with the same one is the same account. */
    private val store: FakeAccountStore = account.store(),
) : AuthGateway {
    private val user = SignedInUser(account.userId)

    override var beforeRequests: suspend () -> Unit = {}

    /** The codes a browser sign-in came back with. */
    val codes = mutableListOf<String>()

    override val metadataReader = store
    override fun metadataStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean): AccountMetadataStore = store
    override fun accountSetupStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean): AccountMetadataStore = store
    override suspend fun markMetadataMoved(userId: LowercaseUuid) = Unit
    override suspend fun restoreSession() = user.takeIf { isRemembered }
    override suspend fun signIn(email: String, password: String) = user
    override fun authorizeUrl(request: OAuthRequest) = "https://auth.example.test/${request.provider.id}"
    override suspend fun signIn(code: String, request: OAuthRequest) = user.also { codes += code }
    override suspend fun signOut() = Unit
}

/** The app's session with the real unlock, over an account in memory. */
fun testSession(
    account: AccountVector,
    scope: CoroutineScope,
    gateway: AuthGateway = AccountGateway(account),
    biometrics: BiometricStore? = null,
    accountData: () -> AccountData? = { null },
    keyRecords: KeyRecordStorage? = null,
    now: () -> Duration,
) = AppSession(gateway, scope, PassphraseUnlock(vaultDerivation)::unlock, now, { vaultDerivation }, biometrics = biometrics, keyRecords = keyRecords, accountData = accountData)

/** What the library's screens need beside it, with the settings in [stored]. */
fun testTools(library: Library, stored: MutableMap<String, String> = mutableMapOf(), notes: SyncedNotes? = null): LibraryTools {
    val settings = AppSettings(object : SettingsStorage {
        override fun read(key: String) = stored[key]
        override fun write(key: String, value: String) {
            stored[key] = value
        }
    })
    return LibraryTools(ApplicationProvider.getApplicationContext(), library, settings, CoroutineScope(Dispatchers.Main.immediate), { fakeAccountDetails }, { testEngine }, notes)
}

val fakeAccountDetails = AccountExportDetails("Fake Name", "a@example.test", emptyList(), listOf(AccountLetter("n", "fake-letter-token", null, "2026-12-01T00:00:00+00:00")))

suspend fun AppSession.signInAndUnlock(account: AccountVector) {
    start().join()
    signIn("a@example.test", "fake-password").join()
    unlock(account.passphrase.toCharArray()).join()
    assertEquals(SessionState.Screen.UNLOCKED, state.value.screen)
}
