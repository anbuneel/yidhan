package com.yidhan.core.settings

import com.yidhan.core.crypto.uuid
import com.yidhan.core.session.migrated
import com.yidhan.core.session.someoneElse
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class AppSettingsTest {
    private val stored = mutableMapOf<String, String>()
    private val storage = object : SettingsStorage {
        override fun read(key: String) = stored[key]
        override fun write(key: String, value: String) { stored[key] = value }
    }
    private val settings get() = AppSettings(storage)
    private val user = uuid("c0000000-0000-4000-8000-00000000000a")

    @Test
    fun `nothing stored, or a value that is no choice, reads as the default and never turns auto-lock off`() {
        for (bad in listOf(null, "", "OFF", "-1", "0.0", " 0", "999", "purple")) {
            stored.clear()
            if (bad != null) {
                for (key in listOf("yidhan-theme", "yidhan:editor:text-size", "yidhan-$user-vault-auto-lock-minutes", "yidhan-$user-library-view")) stored[key] = bad
            }
            assertNull(settings.theme.value, bad)
            assertEquals(TextSizeChoice.DEFAULT, settings.textSize.value, bad)
            assertEquals(AutoLockChoice.ONE_HOUR, settings.autoLock(user), bad)
            assertEquals(LibraryViewChoice.CARDS, settings.libraryView(user), bad)
        }
    }

    @Test
    fun `an account's choices do not reach another account`() {
        settings.setAutoLock(AutoLockChoice.OFF, user)
        settings.setLibraryView(LibraryViewChoice.LIST, user)
        assertEquals(AutoLockChoice.ONE_HOUR, settings.autoLock(someoneElse))
        assertEquals(LibraryViewChoice.CARDS, settings.libraryView(migrated.userId))
        assertEquals(LibraryViewChoice.LIST, settings.libraryView(user))
    }

    @Test
    fun `choices are stored under the web's keys and values, and last`() {
        with(settings) {
            setTheme(ThemeChoice.DARK)
            setTextSize(TextSizeChoice.LARGE)
            setAutoLock(AutoLockChoice.FIFTEEN_MINUTES, user)
            setLibraryView(LibraryViewChoice.LIST, user)
        }
        assertEquals(
            mapOf(
                "yidhan-theme" to "dark",
                "yidhan:editor:text-size" to "large",
                "yidhan-c0000000-0000-4000-8000-00000000000a-vault-auto-lock-minutes" to "15",
                "yidhan-c0000000-0000-4000-8000-00000000000a-library-view" to "list",
            ),
            stored,
        )
        assertEquals(ThemeChoice.DARK, settings.theme.value)
        assertEquals(TextSizeChoice.LARGE, settings.textSize.value)
        assertEquals(AutoLockChoice.FIFTEEN_MINUTES, settings.autoLock(user))
    }
}
