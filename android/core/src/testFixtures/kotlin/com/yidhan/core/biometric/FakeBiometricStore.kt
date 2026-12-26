package com.yidhan.core.biometric

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.MasterKey
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** A phone in memory. The wrap is the real one, under a software key in place of the hardware's. */
class FakeBiometricStore : BiometricStore {
    override var kind = BiometricKind.FINGERPRINT
    var available = BiometricAvailability.AVAILABLE

    /** How the next prompts end. Null is a match. */
    var stop: BiometricStop? = null

    /** Runs while a prompt is on screen. */
    var duringPrompt: suspend () -> Unit = {}
    var prompts = 0
        private set

    /** Every key a read returned. */
    val opened = mutableListOf<MasterKey>()

    /** The item as the app's file holds it. */
    var stored: String? = null
    private var hardwareKey: SecretKeySpec? = null
    private val declined = mutableSetOf<LowercaseUuid>()

    val item get() = stored?.let(BiometricItem::parse)

    /** Nothing in the app's file and nothing in the Keystore. */
    val isEmpty get() = stored == null && hardwareKey == null

    /** A fingerprint is added: Android destroys the hardware key, and the app's file stays. */
    fun enrolAnother() {
        hardwareKey = null
    }

    /** Stores any key under any info, with no prompt and no check. */
    fun plant(keys: MasterKey, info: BiometricItemInfo) {
        val key = SecretKeySpec(ByteArray(32).also(SecureRandom()::nextBytes), "AES")
        hardwareKey = key
        stored = BiometricItem.seal(keys, info, "fake", cipher().apply { init(Cipher.ENCRYPT_MODE, key) }).toJson()
    }

    private fun cipher() = Cipher.getInstance("AES/GCM/NoPadding")

    private suspend fun prompt(): BiometricStop? {
        prompts++
        duringPrompt()
        return stop
    }

    override fun availability() = available

    override fun hasItem(userId: LowercaseUuid) = item?.info?.userId == userId

    override suspend fun store(keys: MasterKey, info: BiometricItemInfo, mayStore: () -> Boolean): BiometricStop? {
        prompt()?.let { return it }
        if (!mayStore()) return BiometricStop.CANCELLED
        plant(keys, info)
        return null
    }

    override suspend fun read(userId: LowercaseUuid): BiometricRead {
        val found = item?.takeIf { it.info.userId == userId } ?: return BiometricRead.Gone
        // As on the phone: a destroyed key is noticed before any prompt.
        val key = hardwareKey ?: return BiometricRead.Gone
        prompt()?.let { return BiometricRead.Stopped(it) }
        val keys = found.open(cipher().apply { init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, found.iv)) })
        opened += keys
        return BiometricRead.Opened(keys, found.info)
    }

    override fun delete() {
        stored = null
        hardwareKey = null
    }

    override fun hasDeclined(userId: LowercaseUuid) = userId in declined

    override fun setDeclined(userId: LowercaseUuid, declined: Boolean) {
        if (declined) this.declined += userId else this.declined -= userId
    }
}
