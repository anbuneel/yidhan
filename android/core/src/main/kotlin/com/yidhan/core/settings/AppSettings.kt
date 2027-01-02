package com.yidhan.core.settings

import com.yidhan.core.biometric.BiometricKind
import com.yidhan.core.crypto.LowercaseUuid
import kotlin.time.Duration
import kotlin.time.Duration.Companion.minutes
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow

/** One choice of a small set: the value stored, and the word shown. */
interface SettingChoice {
    val stored: String
    val label: String
}

/** The web's two themes (`useAppTheme.ts`). Until one is chosen the app follows the phone. */
enum class ThemeChoice(override val stored: String, override val label: String) : SettingChoice {
    LIGHT("light", "Light"),
    DARK("dark", "Dark"),
}

/** Text size of notes, read and edited, on top of the phone's (`src/editor/textSize.ts`; `--reading-scale` in `src/index.css`). */
enum class TextSizeChoice(override val stored: String, override val label: String, val scale: Float) : SettingChoice {
    SMALL("small", "Small", 0.9f),
    DEFAULT("default", "Default", 1f),
    LARGE("large", "Large", 1.15f),
}

/**
 * How long the app may be in the background before the notes lock. The web's choices, stored in
 * minutes (`VALID_AUTO_LOCK` in `useVaultSettings.ts`).
 */
enum class AutoLockChoice(override val stored: String, override val label: String, /** Null: never. */ val after: Duration?) : SettingChoice {
    OFF("0", "Off", null),
    FIFTEEN_MINUTES("15", "15 minutes", 15.minutes),
    ONE_HOUR("60", "1 hour", 60.minutes),
}

/** How the library shows its notes (`src/utils/libraryView.ts`). Chapters and order do not change. */
enum class LibraryViewChoice(override val stored: String, override val label: String) : SettingChoice {
    CARDS("cards", "Cards"),
    LIST("list", "List"),
}

/** Where the settings are kept between launches. */
interface SettingsStorage {
    fun read(key: String): String?
    fun write(key: String, value: String)
}

/**
 * The settings of this device (`AppSettings.swift`). They hold no secret and no note content.
 *
 * The keys and values are the web's `localStorage` ones, and like the web's they outlast a lock
 * and a sign-out. A stored value that is not a choice, from a newer version or damaged, reads as
 * the default. For auto-lock that is 1 hour, never Off: the phone does not loosen on bad data.
 */
class AppSettings(private val storage: SettingsStorage) {
    private val mutableTheme = MutableStateFlow(read<ThemeChoice>(THEME))

    /** Null until one is chosen: the phone's own applies. */
    val theme: StateFlow<ThemeChoice?> = mutableTheme.asStateFlow()

    private val mutableTextSize = MutableStateFlow(read<TextSizeChoice>(TEXT_SIZE) ?: TextSizeChoice.DEFAULT)
    val textSize: StateFlow<TextSizeChoice> = mutableTextSize.asStateFlow()

    fun setTheme(choice: ThemeChoice) {
        mutableTheme.value = choice
        storage.write(THEME, choice.stored)
    }

    fun setTextSize(choice: TextSizeChoice) {
        mutableTextSize.value = choice
        storage.write(TEXT_SIZE, choice.stored)
    }

    fun autoLock(user: LowercaseUuid): AutoLockChoice = read<AutoLockChoice>(autoLockKey(user)) ?: AutoLockChoice.ONE_HOUR
    fun setAutoLock(choice: AutoLockChoice, user: LowercaseUuid) = storage.write(autoLockKey(user), choice.stored)

    fun libraryView(user: LowercaseUuid): LibraryViewChoice = read<LibraryViewChoice>(libraryViewKey(user)) ?: LibraryViewChoice.CARDS
    fun setLibraryView(choice: LibraryViewChoice, user: LowercaseUuid) = storage.write(libraryViewKey(user), choice.stored)

    /** "Not now" in the library's line about a recovery key. For good, for this account on this phone. */
    fun isRecoveryReminderDismissed(user: LowercaseUuid): Boolean = storage.read(recoveryReminderKey(user)) == DISMISSED
    fun dismissRecoveryReminder(user: LowercaseUuid) = storage.write(recoveryReminderKey(user), DISMISSED)

    private inline fun <reified T> read(key: String): T? where T : Enum<T>, T : SettingChoice =
        storage.read(key)?.let { stored -> enumValues<T>().find { it.stored == stored } }

    private companion object {
        const val THEME = "yidhan-theme"
        const val TEXT_SIZE = "yidhan:editor:text-size"
        fun autoLockKey(user: LowercaseUuid) = "yidhan-${user.value}-vault-auto-lock-minutes"
        const val DISMISSED = "dismissed"
        fun recoveryReminderKey(user: LowercaseUuid) = "yidhan-${user.value}-recovery-reminder"
        fun libraryViewKey(user: LowercaseUuid) = "yidhan-${user.value}-library-view"
    }
}

/** The settings screen's words (`SettingsCopy` in `AppSettings.swift`), from the web's `SettingsModal.tsx`. */
object SettingsCopy {
    const val TITLE = "Settings"
    const val APPEARANCE = "Appearance"
    const val THEME = "Theme"
    const val TEXT_SIZE = "Text size"
    const val TEXT_SIZE_HINT = "For the text of your notes. It adds to the text size set for your phone."
    const val DEVICE_HINT = "These settings apply on this device."
    const val ON_THIS_DEVICE = "On this device"
    const val AUTO_LOCK = "Lock after idle"

    /** [unlocksWith] is what opens the notes besides the passphrase, when that is on. */
    fun autoLockHint(unlocksWith: BiometricKind?) = "Locks your notes when Yidhan has been in the background this long. You’ll need " +
        (unlocksWith?.let { "${it.words}, or your passphrase," } ?: "your passphrase") + " to open them again."
    const val YOUR_NOTES = "Your notes"
    const val ABOUT = "About"
    const val PRIVACY_POLICY = "Privacy policy"

    /** Opens in the browser. The app itself never requests it. */
    const val PRIVACY_POLICY_URL = "https://yidhan.vercel.app/privacy"
    const val VERSION = "Version"

    /** The library's View menu. */
    const val VIEW = "View"
    fun viewLabel(choice: LibraryViewChoice) = "$VIEW: ${choice.label}"
}
