package com.yidhan.supabase

import android.content.Context
import androidx.core.content.edit
import com.yidhan.core.session.OAuthProvider
import com.yidhan.core.session.OAuthRequest
import com.yidhan.core.session.OAuthRequestStore

/** Where the sign-in is kept between launches. The vault keys never come here. */
interface SessionStorage {
    fun load(): String?
    fun save(text: String)
    fun delete()
}

/**
 * The app's private preferences. Other apps cannot read them and Android does not back them up
 * (`BackupPolicyTest`). Each change is on disk before the call returns, so a refresh token the
 * server has just replaced is not lost with the process.
 */
class PreferencesSessionStorage(context: Context) : SessionStorage {
    private val preferences = context.applicationContext.getSharedPreferences("auth", Context.MODE_PRIVATE)

    override fun load(): String? = preferences.getString(KEY, null)

    override fun save(text: String) = preferences.edit(commit = true) { putString(KEY, text) }

    override fun delete() = preferences.edit(commit = true) { remove(KEY) }

    private companion object {
        const val KEY = "session"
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
