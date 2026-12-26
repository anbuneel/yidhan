package com.yidhan.supabase

import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.noteId
import com.yidhan.core.library.toJson
import com.yidhan.core.session.SessionState.Screen
import com.yidhan.core.vault.webAccount
import com.yidhan.supabase.RecordingServer.Companion.EMAIL
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNotNull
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
    fun `only the sealed sign-in is written to disk, never a token, the passphrase, the key or a note`() = runBlocking {
        FakeKeystore.reset()
        val account = webAccount("migrated")
        val server = RecordingServer(account)
        server.account(account.name).tables["notes"] = LibraryRows(account).two().notes.map { it.toJson() }
        val gateway = server.gateway(PreferencesSessionStorage(context))
        val session = appSession(gateway)
        val library = Library(session, gateway.notePuller, this)
        session.start().join()
        session.signIn(account.name, PASSWORD).join()
        session.unlock(account.passphrase.toCharArray()).join()
        assertEquals(Screen.UNLOCKED, session.state.value.screen)
        library.load().join()
        library.open(noteId(1))
        assertNotNull(assertIs<LibraryState.Loaded>(library.state.value).open)

        // A full backup's email and letters stay in memory too.
        assertEquals(EMAIL, gateway.accountExportReader.read(account.userId).email)

        val open = files()
        assertTrue(open.values.any { "sealed_session" in it }, "the scan does not see the stored sign-in")
        val secrets = secretSpellings(account) + PASSWORD + EMAIL + "fake note" + "access-1" + "refresh-1"
        for ((file, text) in open) for (secret in secrets) assertTrue(secret !in text, "${file.name} holds a secret")
        // The tokens, their end and the user's id. Not the email, the salt or the vault.
        val stored = Json.parseToJsonElement((PreferencesSessionStorage(context).load() as Unsealed.Text).value).jsonObject
        assertEquals(setOf("access_token", "refresh_token", "expires_at", "user_id"), stored.keys)

        session.signOut().join()
        for ((file, text) in files()) assertTrue("sealed_session" !in text, "${file.name} keeps the sign-in")
    }
}
