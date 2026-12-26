package com.yidhan.supabase

/**
 * The Supabase project the app talks to. The values come from the build
 * (`docs/setup/android-build.md`, "The Supabase project"). With either one empty there is no
 * configuration, the app shows "Not configured", and no network call is made.
 */
class SupabaseConfiguration private constructor(val host: String, val anonKey: String) {
    companion object {
        private val HOST = Regex("[A-Za-z0-9-]+(\\.[A-Za-z0-9-]+)+")

        /** Null when a value is missing, or [host] is not a bare host name such as `abcd.supabase.co`. */
        fun of(host: String, anonKey: String): SupabaseConfiguration? {
            val name = host.trim()
            val key = anonKey.trim()
            return if (HOST.matches(name) && key.isNotEmpty()) SupabaseConfiguration(name, key) else null
        }
    }
}
