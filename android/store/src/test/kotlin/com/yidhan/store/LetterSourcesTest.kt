package com.yidhan.store

import com.yidhan.core.crypto.KeyWipedException
import com.yidhan.core.letters.LetterRefusal
import com.yidhan.core.letters.LetterSource
import com.yidhan.core.letters.LetterSourceRead
import com.yidhan.core.letters.LetterTag
import com.yidhan.core.session.HeldKeys
import com.yidhan.core.store.fakeKey
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.noteTwo
import com.yidhan.core.store.stranger
import com.yidhan.store.sync.BASE
import com.yidhan.store.sync.THERE
import com.yidhan.store.sync.TwoDevices
import com.yidhan.store.sync.tagId
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlin.test.assertNotNull
import kotlinx.coroutines.test.runTest

/** What a letter is made of (`LetterSourceStore.swift`). The notes that may not be shared come first. */
class LetterSourcesTest {
    private val devices = TwoDevices()
    private val store get() = devices.store
    private fun read() = store.letterSource(noteOne, devices.held)
    private val refusal get() = (read() as? LetterSourceRead.Refused)?.refusal
    private val source: LetterSource get() = assertIs<LetterSourceRead.Ready>(read(), "$refusal").source

    /** A synced note with two tags from the server, as every test starts. */
    private suspend fun tagged() {
        devices.synced()
        for ((number, name) in listOf(1 to "quiet", 2 to "Letters")) {
            devices.otherDeviceSetsTag(tagId(number), name)
            devices.otherDeviceLinks(noteOne, tagId(number))
        }
        devices.pull()
        assertEquals(BASE, source.content)
    }

    @Test
    fun `a note that is gone, or another account's, is not read`() = runTest {
        assertEquals(LetterRefusal.MISSING, refusal)
        tagged()
        assertEquals(LetterRefusal.OTHER_USER, (store.letterSource(noteOne, HeldKeys(fakeKey(), stranger)) as LetterSourceRead.Refused).refusal)
        devices.driver.run("UPDATE notes SET userId = '$stranger'")
        assertEquals(LetterRefusal.OTHER_USER, refusal)
    }

    @Test
    fun `a new, edited, pinned or faded note waits until the server has that too`() = runTest {
        devices.create()
        assertEquals(LetterRefusal.NOT_SYNCED, refusal)
        devices.sync()
        assertEquals(BASE, source.content)
        for (change in listOf<() -> Unit>({ devices.edit() }, { store.setPinned(noteOne, true, devices.now()) }, { store.moveToTrash(noteOne, devices.now()); store.restoreFromTrash(noteOne, devices.now()) })) {
            change()
            assertEquals(LetterRefusal.NOT_SYNCED, refusal)
            devices.sync()
            source
        }
        store.moveToTrash(noteOne, devices.now())
        assertEquals(LetterRefusal.IN_TRASH, refusal)
        devices.sync()
        assertEquals(LetterRefusal.IN_TRASH, refusal)
    }

    @Test
    fun `a tag that the server does not have, or a tag that is not here, holds the letter back`() = runTest {
        for ((name, change) in listOf<Pair<String, TwoDevices.() -> Any?>>(
            "added" to { store.addTag(store.createTag("new", now()), noteOne, now()) },
            "taken off" to { store.removeTag(tagId(1), noteOne, now()) },
            "renamed" to { store.renameTag(tagId(1), "other", now()) },
            "not here" to { driver.run("DELETE FROM tags WHERE id = '${tagId(1)}'") },
            "unconfirmed words" to { driver.run("UPDATE notes SET confirmedContentHash = NULL") },
        )) LetterSourcesTest().run {
            tagged()
            assertNotNull(devices.change())
            assertEquals(LetterRefusal.NOT_SYNCED, refusal, name)
        }
        // Another note's changes are nothing to this one.
        tagged()
        devices.create(id = noteTwo)
        source
    }

    @Test
    fun `a note with two versions, and one that does not open, are not shared`() = runTest {
        tagged()
        devices.edit()
        devices.otherDeviceWrites()
        devices.sync()
        assertEquals(LetterRefusal.CONFLICT, refusal)

        LetterSourcesTest().run {
            tagged()
            assertEquals(LetterRefusal.LOCKED, (store.letterSource(noteOne, HeldKeys(fakeKey(9), devices.held.userId)) as LetterSourceRead.Refused).refusal)
            // A lock says nothing about the note.
            val wiped = devices.held.also { it.keys.wipe() }
            assertFailsWith<KeyWipedException> { store.letterSource(noteOne, wiped) }
        }
    }

    @Test
    fun `a confirmed note is shared as it is stored, with its tags in the library's order`() = runTest {
        tagged()
        devices.otherDeviceWrites(THERE)
        devices.pull()
        assertEquals("t" to THERE, source.title to source.content)
        assertEquals(listOf(LetterTag("Letters", "gold"), LetterTag("quiet", "gold")), source.tags)
        assertEquals(devices.local.contentHash, source.contentHash)
        assertEquals(emptyList(), store.queueEntries())
    }
}
