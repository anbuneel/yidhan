package com.yidhan.store

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.masterKey
import com.yidhan.core.crypto.obj
import com.yidhan.core.crypto.text
import com.yidhan.core.crypto.uuid
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.opened
import java.io.File
import java.security.MessageDigest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put

/**
 * Saves the notes of `swift-stored-rows.json` with the same keys, IVs and times as the iPhone
 * (`SwiftStoredRowsTests.swift`), and must store exactly its rows and its queue. The web reads
 * the same file with its own code in `src/lib/__tests__/swiftStoredRows.test.ts`.
 */
class SwiftStoredRowsTest {
    private val file = Fixtures.read(File("../../tests/contract-fixtures/swift-stored-rows.json"))
    private val user = uuid(file.text("userId"))
    private val store = database(userId = user, setting = TestAccountSetting(user))
    private val keys get() = masterKey(file.text("masterKeyHex"))

    private fun iv(label: String) =
        MessageDigest.getInstance("SHA-256").digest("yidhan-fake-stored-rows:iv:$label".encodeToByteArray()).copyOf(12)

    private fun save(id: LowercaseUuid, text: NoteText, step: Int, iv: String, isNew: Boolean) =
        store.apply(fakeWrite(text.title, text.content, id, user, isNew, 1_800_000_000_000 + step * 1000, keys, iv(iv)))

    private fun JsonObject.expected() = obj("expect").let { NoteText(it.text("title"), it.text("content")) }

    @Test
    fun `the store holds the iPhone's rows and queue, byte for byte`() {
        val (created, edited) = file.list("notes")
        val createdId = uuid(created.text("id"))
        val editedId = uuid(edited.text("id"))
        save(createdId, created.expected(), 0, "created", isNew = true)
        save(editedId, NoteText("", "<p>first</p>"), 1, "edited-0", isNew = true)
        save(editedId, NoteText("Fake edited", "<p>second</p>"), 2, "edited-1", isNew = false)
        save(editedId, edited.expected().let { it.copy(title = "  ${it.title}  ") }, 3, "edited-2", isNew = false)

        for (expected in listOf(created, edited)) {
            val id = uuid(expected.text("id"))
            val row = assertNotNull(store.note(id))
            assertEquals(JsonObject(expected - "expect"), row.json())
            assertEquals(expected.expected(), row.fields.opened(id, user, keys))
        }
        val queue = file.list("syncQueue")
        assertEquals(queue.map { JsonObject(it - "expect") }, store.queueEntries().map { it.json() })
    }

    private fun StoredNoteRow.json() = buildJsonObject {
        put("id", id)
        put("userId", userId)
        put("pinned", pinned)
        put("deletedAt", deletedAt)
        put("createdAt", createdAt)
        put("updatedAt", updatedAt)
        put("syncStatus", syncStatus.stored)
        put("lastSyncedAt", lastSyncedAt)
        put("serverUpdatedAt", serverUpdatedAt)
        put("localUpdatedAt", localUpdatedAt)
        put("encryptedPayload", encryptedPayload)
        put("encryptionIv", encryptionIv)
        put("encryptionVersion", encryptionVersion)
        put("contentHash", contentHash)
        put("confirmedContentHash", confirmedContentHash)
    }

    private fun QueueEntry.json() = buildJsonObject {
        put("operation", operation.stored)
        put("entityType", entityType.stored)
        put("entityId", entityId)
        put("payload", Json.parseToJsonElement(payload))
        put("createdAt", createdAt)
        put("retryCount", retryCount)
        put("status", status.stored)
    }
}
