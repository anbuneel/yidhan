package com.yidhan.supabase

import android.content.Context
import androidx.annotation.WorkerThread
import androidx.core.content.edit
import com.yidhan.core.session.OAuthProvider
import com.yidhan.core.session.OAuthRequest
import com.yidhan.core.session.OAuthRequestStore

/** What opening something stored gives. */
sealed interface Unsealed {
    data class Text(val value: String) : Unsealed {
        /** Never prints what is stored. */
        override fun toString() = "Text"
    }

    /** Nothing is stored, or it is damaged or its key is gone. It will never open. */
    data object Nothing : Unsealed

    /** It is there, and the Keystore fails. A later try may open it, so nothing that goes with it may be deleted. */
    data object NotNow : Unsealed
}

/** Where the sign-in is kept between launches. The vault keys never come here, wrapped or not. */
interface SessionStorage {
    fun load(): Unsealed
    fun save(text: String)
    fun delete()
}

/**
 * Encrypts what is stored. No call throws. Each may take long on some phones, so none belongs on the
 * main thread.
 */
interface SessionSeal {
    /** Null when it cannot. */
    @WorkerThread
    fun seal(text: String): String?

    /** [Unsealed.Nothing] when the key is gone, or [sealed] is damaged or another key's. */
    @WorkerThread
    fun open(sealed: String): Unsealed

    /** Destroys the key, and with it all that it sealed. */
    @WorkerThread
    fun forget()
}

/**
 * The app's private preferences, sealed by a key that never leaves the Android Keystore. Other apps
 * cannot read them and Android does not back them up (`BackupPolicyTest`). Each change is on disk
 * before the call returns, so a refresh token the server has just replaced is not lost with the
 * process. One change is one write: a process that ends in the middle leaves the last one whole.
 *
 * What cannot be sealed is not stored. The reader then stays signed in until the process ends.
 *
 * The app has one process (`OneProcessTest`), so a lock in memory is enough.
 */
class PreferencesSessionStorage(context: Context, private val seal: SessionSeal = KeystoreSeal()) : SessionStorage {
    private val preferences = context.applicationContext.getSharedPreferences("auth", Context.MODE_PRIVATE)

    @WorkerThread
    override fun load(): Unsealed = synchronized(lock) {
        val plain = preferences.getString(PLAIN, null)
        if (plain == null) return preferences.getString(SEALED, null)?.let(seal::open) ?: Unsealed.Nothing
        // From a version that did not seal it.
        save(plain)
        Unsealed.Text(plain)
    }

    @WorkerThread
    override fun save(text: String) = synchronized(lock) { write(seal.seal(text)) }

    @WorkerThread
    override fun delete() = synchronized(lock) {
        write(null)
        // Also when the disk was full, and the write did not happen.
        seal.forget()
    }

    private fun write(sealed: String?) = preferences.edit(commit = true) {
        remove(PLAIN)
        // Never the last one: its refresh token is used up, and it may be another user's.
        if (sealed == null) remove(SEALED) else putString(SEALED, sealed)
    }

    private companion object {
        const val PLAIN = "session"
        const val SEALED = "sealed_session"

        /** Of the process: two storages share the file and the key. */
        val lock = Any()
    }
}

/**
 * The browser sign-in the app is waiting for, in the same private preferences. The verifier is
 * no use without the code the callback brings, and it is removed when either arrives or the
 * reader gives up. `apply` is enough: a change is visible at once, and Android waits for it to
 * be on disk before it can end a process whose screen it has stopped.
 */
class PreferencesOAuthRequestStore(context: Context) : OAuthRequestStore {
    private val preferences = context.applicationContext.getSharedPreferences("auth", Context.MODE_PRIVATE)

    override fun load(): OAuthRequest? {
        val provider = preferences.getString(PROVIDER, null)?.let { id -> OAuthProvider.entries.find { it.id == id } }
        val verifier = preferences.getString(VERIFIER, null)
        return if (provider != null && verifier != null) OAuthRequest(provider, verifier) else null
    }

    override fun save(request: OAuthRequest) = preferences.edit {
        putString(PROVIDER, request.provider.id)
        putString(VERIFIER, request.verifier)
    }

    override fun clear() {
        if (VERIFIER in preferences) preferences.edit { remove(PROVIDER).remove(VERIFIER) }
    }

    private companion object {
        const val PROVIDER = "oauth_provider"
        const val VERIFIER = "oauth_verifier"
    }
}
