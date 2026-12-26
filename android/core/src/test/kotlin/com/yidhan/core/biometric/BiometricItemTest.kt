package com.yidhan.core.biometric

import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.masterKey
import com.yidhan.core.vault.AccountMetadata
import com.yidhan.core.vault.webAccount
import com.yidhan.core.vault.withVaultField
import java.security.GeneralSecurityException
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonPrimitive

/** The stored item: what it holds, and what it refuses. */
class BiometricItemTest {
    private val account = webAccount("migrated")
    private val info = assertNotNull(BiometricItemInfo.of(account.master(), account.account))
    private val hardware = SecretKeySpec(ByteArray(32) { 7 }, "AES")

    private fun sealed(): BiometricItem {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, hardware) }
        return BiometricItem.seal(account.master(), info, "a-key", cipher)
    }

    private fun BiometricItem.opened(key: SecretKeySpec = hardware) =
        open(Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, this@opened.iv)) })

    @Test
    fun `it opens to the same key after being written and read`() {
        val item = assertNotNull(BiometricItem.parse(sealed().toJson()))
        assertEquals(info, item.info)
        assertEquals("a-key", item.keyName)
        assertTrue(item.opened().sameKeyAs(account.master()))
    }

    @Test
    fun `another hardware key, user or version opens nothing`() {
        val text = sealed().toJson()
        assertFailsWith<GeneralSecurityException> { sealed().opened(SecretKeySpec(ByteArray(32) { 8 }, "AES")) }
        val otherUser = text.replace(account.userId.value, webAccount("migrated-other-user").userId.value)
        val otherVersion = text.replace("\"keyCheckVersion\":${info.keyCheckVersion}", "\"keyCheckVersion\":${info.keyCheckVersion + 1}")
        for (changed in listOf(otherUser, otherVersion)) {
            assertFalse(changed == text)
            assertFailsWith<GeneralSecurityException> { assertNotNull(BiometricItem.parse(changed)).opened() }
        }
    }

    @Test
    fun `text it cannot read is no item`() {
        val text = sealed().toJson()
        for (broken in listOf("", "[]", "{", "{}", text.dropLast(1), text.replace("\"version\":1", "\"version\":2"), text.replace(account.userId.value, "someone"))) {
            assertNull(BiometricItem.parse(broken), broken)
        }
    }

    @Test
    fun `the stored text does not hold the key`() {
        val text = sealed().toJson()
        val hex = account.masterKeyHex
        val base64 = Base64.encode(hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray())
        assertFalse(text.contains(hex, ignoreCase = true) || text.contains(base64.take(20)))
        assertFalse("wrappedKey" in sealed().toString())
    }

    @Test
    fun `only the account's own key and version may unlock`() {
        fun fresh(version: Int) = AccountMetadata(account.userId, account.metadata.withVaultField("keyCheckVersion", JsonPrimitive(version)))
        val keys = account.master()
        assertTrue(info.mayUnlock(keys, account.account))
        for (version in listOf(info.keyCheckVersion + 1, info.keyCheckVersion + 2)) assertFalse(info.mayUnlock(keys, fresh(version)))
        // A server that shows less than what was stored is not trusted either.
        assertFalse(info.copy(keyCheckVersion = info.keyCheckVersion + 1).mayUnlock(keys, account.account))
        assertFalse(info.mayUnlock(masterKey("ab".repeat(64)), account.account))
        assertFalse(info.mayUnlock(account.master().also { it.wipe() }, account.account))
        assertFalse(info.mayUnlock(keys, AccountMetadata(webAccount("migrated-other-user").userId, account.metadata)))
        assertFalse(info.copy(userId = assertNotNull(LowercaseUuid.parse("0a0b0c0d-1111-4222-8333-44445555ffff"))).mayUnlock(keys, account.account))
    }

    @Test
    fun `an account with no vault stores nothing, even with the right key`() {
        val unmigrated = webAccount("unmigrated")
        assertNull(BiometricItemInfo.of(unmigrated.master(), unmigrated.account))
        val broken = AccountMetadata(account.userId, account.metadata.withVaultField("keyCheckVersion", JsonNull))
        assertNull(BiometricItemInfo.of(account.master(), broken))
        assertFalse(info.mayUnlock(account.master(), broken))
    }
}
