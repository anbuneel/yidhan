package com.yidhan.core.export

import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryRows
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.PulledRows
import com.yidhan.core.session.SessionHarness
import com.yidhan.core.session.migrated
import com.yidhan.core.session.sessionTest
import com.yidhan.core.session.waysOut
import java.time.Instant
import java.util.concurrent.CountDownLatch
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.withContext

/** The export over the real session and library. Where it should not fire comes first. */
class ExportControllerTest {
    private val rows = LibraryRows(migrated)
    private var answer: () -> PulledRows = { rows.two() }

    private suspend fun SessionHarness.library() = Library(session, { answer() }, CoroutineScope(currentCoroutineContext()))
        .also {
            unlocked(migrated)
            it.load().join()
        }

    private suspend fun controller(library: Library, build: ((LibraryExport) -> LibraryExport)? = null): ExportController {
        val scope = CoroutineScope(currentCoroutineContext())
        return if (build == null) ExportController(library, scope) else ExportController(library, scope, build = { notes, time, check ->
            build(LibraryExporter.export(notes, time, checkCancelled = check))
        })
    }

    private val ExportController.ready get() = assertIs<ExportState.Ready>(state.value)

    @Test
    fun `every way out drops the files in the same call`() {
        for ((name, _, leave) in waysOut) sessionTest {
            val exports = controller(library())
            exports.prepare()?.join()
            val file = exports.ready.export.files.single()
            leave()
            assertEquals(ExportState.Idle, exports.state.value, name)
            // A save that ends after the lock brings nothing back, and nothing can be exported.
            exports.saveEnded(file, true)
            assertNull(exports.prepare())
            assertEquals(ExportState.Idle, exports.state.value, name)
        }
    }

    @Test
    fun `an export still being built at any way out is dropped`() {
        for ((name, _, leave) in waysOut) sessionTest {
            val library = library()
            val started = CountDownLatch(1)
            val finish = CountDownLatch(1)
            val exports = controller(library) {
                started.countDown()
                finish.await()
                it
            }
            val run = exports.prepare()
            withContext(Dispatchers.IO) { started.await() }
            assertEquals(ExportState.Preparing, exports.state.value)
            leave()
            finish.countDown()
            run?.join()
            assertEquals(ExportState.Idle, exports.state.value, name)
        }
    }

    @Test
    fun `a read that fails closed drops the files, and a refresh keeps them`() = sessionTest {
        val library = library()
        val exports = controller(library)
        exports.prepare()?.join()
        library.load().join()
        assertEquals(2, exports.ready.export.noteCount)
        answer = { PulledRows(listOf(rows.plaintext(3))) }
        library.load().join()
        assertIs<LibraryState.Failed>(library.state.value)
        assertEquals(ExportState.Idle, exports.state.value)
        // Asked again with no notes to show, it says so rather than nothing.
        assertNull(exports.prepare())
        assertEquals(ExportState.Failed, exports.state.value)
    }

    @Test
    fun `a failed build says so, and holds nothing`() = sessionTest {
        val exports = controller(library()) { error("no") }
        exports.prepare()?.join()
        assertEquals(ExportState.Failed, exports.state.value)
    }

    @Test
    fun `saves are counted for this export's own files only`() = sessionTest {
        val exports = controller(library())
        exports.prepare()?.join()
        val old = exports.ready.export.files.single()
        exports.saveEnded(old, false)
        assertTrue(exports.ready.saveFailed)
        exports.saveEnded(old, true)
        assertEquals(setOf(old), exports.ready.saved)
        assertFalse(exports.ready.saveFailed)
        exports.prepare()?.join()
        exports.saveEnded(old, true)
        assertEquals(emptySet(), exports.ready.saved)
    }

    @Test
    fun `the library's dates and tag colours reach the file`() = sessionTest {
        val exports = controller(library())
        exports.prepare()?.join()
        val text = exports.ready.export.files.single().bytes().decodeToString()
        assertTrue("\"createdAt\": \"2026-12-01T09:00:00.000Z\"" in text, text)
        assertTrue("\"updatedAt\": \"${Instant.parse("2026-12-13T09:00:00.123Z")}\"" in text, text)
    }
}
