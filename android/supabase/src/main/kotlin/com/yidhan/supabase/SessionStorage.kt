package com.yidhan.supabase

import android.content.Context
import androidx.core.content.edit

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
