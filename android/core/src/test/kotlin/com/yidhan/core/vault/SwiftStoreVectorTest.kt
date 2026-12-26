package com.yidhan.core.vault

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.hex
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.uuid
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** Opens the accounts the iPhone app wrote to the server, as `src/lib/__tests__/swiftStoreVectors.test.ts` does for the web. */
class SwiftStoreVectorTest {
    private val accounts = Fixtures.read(File("../../tests/contract-fixtures/swift-store-vectors.json")).list("accounts")

    @Test
    fun `each account opens with its passphrase and its recovery key, and nothing is left to migrate`() = vaultTest {
        assertEquals(4, accounts.size)
        for (account in accounts) {
            val name = account.text("name")
            val userId = uuid(account.text("userId"))
            val metadata = account.obj("metadata")
            val outcome = unlock(account.text("passphrase"), userId, metadata).unlocked
            assertEquals(account.text("masterKeyHex"), outcome.keys.hex(), name)
            assertEquals(listOf(null, null), listOf(outcome.followUp.migration, outcome.followUp.legacyKeyCheckUpgrade), name)
            if ("oldPassphrase" in account) assertWrongPassphrase(unlock(account.text("oldPassphrase"), userId, metadata), name)
            if ("recoveryKeyText" in account) {
                val store = FakeAccountStore(userId, metadata)
                store.recover(account.text("recoveryKeyText")).pending.discard()
                assertTrue(store.writes.isEmpty(), name)
            }
        }
    }
}
