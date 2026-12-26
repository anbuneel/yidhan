package com.yidhan.core.biometric

/** The words for unlocking with a fingerprint or face (`BiometricCopy.swift`). */
object BiometricCopy {
    fun unlockButton(kind: BiometricKind) = "Unlock with ${kind.words}"

    // The system prompt
    const val PROMPT_TITLE = "Unlock your notes"
    const val PROMPT_USE_PASSPHRASE = "Use passphrase"
    const val PROMPT_TURN_ON_TITLE = "Confirm it’s you"
    const val PROMPT_CANCEL = "Cancel"

    // Asked after a passphrase unlock
    fun askTitle(kind: BiometricKind) = "Use ${kind.words} next time?"
    fun askBody(kind: BiometricKind) =
        "Open your notes with ${kind.words} instead of typing your passphrase. Only on a phone no one else uses. " +
            "After you sign out, you’ll need your passphrase once."
    const val TURN_ON = "Turn on"
    const val NOT_NOW = "Not now"
    const val NOT_TURNED_ON = "Not turned on"
    const val OK = "OK"

    // The setting
    fun turnOn(kind: BiometricKind) = unlockButton(kind)
    fun turnOff(kind: BiometricKind) = "Stop unlocking with ${kind.words}"

    // On the unlock screen

    /** The passphrase changed since the key was stored, or the key failed the key check. */
    fun outOfDate(kind: BiometricKind) = "Enter your passphrase this time. After that, you can use ${kind.words} again."
    fun changed(kind: BiometricKind) =
        "The fingerprints or faces on this phone changed, so unlocking with ${kind.words} was turned off. Enter your passphrase."
    const val LOCKED_OUT = "Too many tries that didn’t match. Enter your passphrase."
    fun unavailable(kind: BiometricKind) = "Unlocking with ${kind.words} didn’t work just now. Enter your passphrase."

    // When turning it on fails
    const val NOT_CONFIRMED = "It wasn’t confirmed, so it stays off."
    const val STILL_LOCKED_OUT = "Too many tries that didn’t match, so it stays off. Try again later."
    const val OFFLINE = "You’re offline. Turning this on needs a connection."
    const val FAILED = "Something went wrong, so it stays off. Try again."
}
