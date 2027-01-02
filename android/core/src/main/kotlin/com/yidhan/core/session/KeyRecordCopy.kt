package com.yidhan.core.session

import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.vault.AccountMetadata
import com.yidhan.core.vault.AccountMetadataReader
import com.yidhan.core.vault.AccountMetadataStore
import com.yidhan.core.vault.KeyRecordStorage
import com.yidhan.core.vault.KeyRecords
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject

/**
 * The copy of the signed-in account's [KeyRecords], kept up to date by every read of the account that
 * the server answers. On the session's thread, like [AppSession], which owns it.
 */
internal class KeyRecordCopy(
    /** Null: no copy is kept, and no unlock works without a connection. */
    private val storage: KeyRecordStorage?,
    private val scope: CoroutineScope,
    /** Told of every answer that counts, kept or not. */
    private val onRead: (AccountMetadata) -> Unit = {},
    private val user: () -> LowercaseUuid?,
) {
    /** Changes are made in the order they were asked for. */
    private var lastChange: Job? = null
    private var reads = 0

    /** The newest read that counts. An answer to an older one comes too late. */
    private var newest = 0

    private fun change(body: suspend (KeyRecordStorage) -> Unit) {
        val storage = storage ?: return
        val previous = lastChange
        lastChange = scope.launch {
            previous?.join()
            body(storage)
        }
    }

    /** Waits until what was asked for so far is done. */
    suspend fun settled() {
        lastChange?.join()
    }

    /** Deletes the copy. The answer to a read that began before this is not kept. */
    fun forget() {
        newest = ++reads
        change { it.delete() }
    }

    suspend fun load(userId: LowercaseUuid): KeyRecords? {
        settled()
        return storage?.load()?.let { KeyRecords.parse(it, userId) }
    }

    /** Deletes the copy unless it is [userId]'s. */
    suspend fun keepOnly(userId: LowercaseUuid) {
        if (load(userId) == null) forget()
    }

    private suspend fun reading(read: suspend () -> AccountMetadata): AccountMetadata {
        val number = ++reads
        val account = read()
        // Signed out meanwhile, or someone else is in.
        if (number < newest || account.userId != user()) return account
        newest = number
        onRead(account)
        val records = KeyRecords.of(account)
        change { if (records == null) it.delete() else it.save(records.toJson()) }
        return account
    }

    /** [gateway], with every read of the account kept, and every write putting the copy away until the next read. */
    fun over(gateway: AuthGateway): AuthGateway = object : AuthGateway by gateway {
        override val metadataReader = object : AccountMetadataReader {
            override suspend fun readAccount() = reading { gateway.metadataReader.readAccount() }
        }

        override fun metadataStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) =
            keeping(mayWrite) { gateway.metadataStore(userId, it) }

        override fun accountSetupStore(userId: LowercaseUuid, mayWrite: suspend () -> Boolean) =
            keeping(mayWrite) { gateway.accountSetupStore(userId, it) }
    }

    /**
     * A write is about to go out, and can land without the app hearing of it. Waits until the copy is off
     * the disk: the app can be ended next. So whether the write may go is asked after this.
     */
    private suspend fun putAway() {
        forget()
        settled()
    }

    private fun keeping(mayWrite: suspend () -> Boolean, make: (suspend () -> Boolean) -> AccountMetadataStore) = object : AccountMetadataStore {
        private var isPutAway = false
        private val store = make {
            isPutAway = true
            putAway()
            mayWrite()
        }

        override suspend fun readAccount() = reading { store.readAccount() }

        override suspend fun writeMetadata(patch: JsonObject) = try {
            store.writeMetadata(patch)
        } finally {
            // A read that began while the write was on its way may hold what was there before it.
            if (isPutAway) forget()
        }
    }
}
