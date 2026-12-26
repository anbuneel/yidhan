package com.yidhan.app.settings

import android.content.Context
import androidx.core.content.edit
import com.yidhan.core.settings.SettingsStorage

/** The settings in a preferences file of their own, apart from the sign-in. */
class PreferencesSettings(context: Context) : SettingsStorage {
    private val preferences = context.applicationContext.getSharedPreferences("settings", Context.MODE_PRIVATE)

    override fun read(key: String): String? = try {
        preferences.getString(key, null)
    } catch (_: ClassCastException) {
        null
    }

    override fun write(key: String, value: String) = preferences.edit { putString(key, value) }
}
