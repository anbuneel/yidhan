package com.yidhan.supabase

import android.content.Context
import com.yidhan.core.vault.KeyRecordStorage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.withContext

/**
 * The copy of the key records, in the app's private preferences and sealed like the sign-in
 * ([PreferencesSessionStorage]), with a key of its own. Android does not back it up.
 *
 * With both the file and the use of the key, someone can try passphrases without the server. Argon2id
 * is what slows that (`DECISIONS.md`, 2026-12-26). The file alone, on another phone, opens nothing.
 */
class PreferencesKeyRecordStorage(context: Context, private val seal: SessionSeal = KeystoreSeal(KEY_NAME)) : KeyRecordStorage {
    private val preferences = context.applicationContext.getSharedPreferences("key-records", Context.MODE_PRIVATE)

    /** The Keystore can take long. A change that has begun is finished. */
    private suspend fun <R> alone(body: () -> R): R = withContext(NonCancellable + Dispatchers.IO) { synchronized(lock, body) }

    override suspend fun load(): String? = alone { (preferences.getString(SEALED, null)?.let(seal::open) as? Unsealed.Text)?.value }

    override suspend fun save(text: String) = alone { write(seal.seal(text)) }

    override suspend fun delete() = alone {
        write(null)
        seal.forget()
    }

    private fun write(sealed: String?) {
        val change = preferences.edit()
        if (sealed == null) change.remove(SEALED) else change.putString(SEALED, sealed)
        // On a full disk the last copy is still in the file. Without its key it opens nothing.
        if (!change.commit()) seal.forget()
    }

    private companion object {
        const val KEY_NAME = "yidhan-key-records"
        const val SEALED = "sealed_records"

        /** Of the process: two of these share the file and the key. */
        val lock = Any()
    }
}
