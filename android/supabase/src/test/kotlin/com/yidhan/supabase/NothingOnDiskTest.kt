package com.yidhan.supabase

import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.vault.webAccount
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** Signs in and unlocks with the storage the app uses, then reads every file the app has. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class NothingOnDiskTest {
    private val context get() = RuntimeEnvironment.getApplication()

    private fun files(): Map<File, String> =
        context.dataDir.walk().filter(File::isFile).associateWith { it.readText(Charsets.ISO_8859_1) }

    @Test
    fun `only the sign-in is written to disk, never the passphrase or the key`() = runBlocking {
        val account = webAccount("migrated")
        val session = appSession(RecordingServer(account).gateway(PreferencesSessionStorage(context)))
        session.start().join()
        session.signIn(account.name, PASSWORD).join()
        session.unlock(account.passphrase.toCharArray()).join()
        assertEquals(Screen.UNLOCKED, session.state.value.screen)

        val open = files()
        assertTrue(open.values.any { "access-1" in it }, "the scan does not see the stored sign-in")
        val secrets = secretSpellings(account) + PASSWORD
        for ((file, text) in open) for (secret in secrets) assertTrue(secret !in text, "${file.name} holds a secret")
        // The tokens, their end and the user's id. Not the email, the salt or the vault.
        val stored = Json.parseToJsonElement(checkNotNull(PreferencesSessionStorage(context).load())).jsonObject
        assertEquals(setOf("access_token", "refresh_token", "expires_at", "user_id"), stored.keys)

        session.signOut().join()
        for ((file, text) in files()) assertTrue("access-1" !in text && "refresh-1" !in text, "${file.name} keeps the sign-in")
    }
}
