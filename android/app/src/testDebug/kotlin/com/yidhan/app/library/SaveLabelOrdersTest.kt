package com.yidhan.app.library

import android.os.Looper
import android.view.KeyEvent
import android.view.inputmethod.BaseInputConnection
import android.widget.LinearLayout
import com.yidhan.app.editor.EditorSelfCheck
import com.yidhan.app.editor.Keyboard
import com.yidhan.app.editor.OpenNote
import com.yidhan.app.editor.activity
import com.yidhan.core.conflict.ConflictChoice
import com.yidhan.core.crypto.NoteCipher
import com.yidhan.core.crypto.ReadNote
import com.yidhan.core.crypto.StoredNoteFields
import com.yidhan.core.crypto.uuid
import com.yidhan.core.editor.NoteSaveCopy
import com.yidhan.core.library.noteId
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.store.fields
import java.time.Duration
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config

/**
 * Many random orders of what can happen to an open note. After every step "Synced" may be there only over
 * the words the server holds, and a while after the last letter the words on screen must be stored.
 *
 * All of it runs on one thread, so a seed always gives the same order. A failure names its seed and its
 * last steps: put that seed alone in [SEEDS] to run it again, or more of them to look further.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35])
class SaveLabelOrdersTest {
    private val note = noteId(1)
    private val tag = uuid("f0e1d2c3-cccc-4bbb-8ccc-000000000001")

    private inner class Orders(seed: Int) {
        private val random = Random(seed)
        private val app = EditingApp(work = Dispatchers.Main).also { it.database.delete() }
        private val server = app.server
        private val notes = app.notes
        private val done = mutableListOf<String>()
        private var writes = 0

        /** The words another device has written over on the server. This phone may not have heard of that yet. */
        private val writtenOver = mutableSetOf<Pair<String, String>>()

        private var view: NoteView.Editor? = null
        private var open: OpenNote? = null
        private var keyboard: Keyboard? = null
        private var readings = 0

        /** How often "Synced" was there, and how often words were looked for in the store. */
        var synced = 0
        var stored = 0

        private fun idle(milliseconds: Long = 0) = shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(milliseconds))

        /** Runs [body], or gives it up when the server does not answer. */
        private fun run(body: suspend () -> Unit) {
            val job = app.scope.launch { body() }
            repeat(20) { if (!job.isCompleted) idle() }
            job.cancel()
        }

        private fun words(fields: StoredNoteFields?) =
            fields?.let { NoteCipher.read(it, note, app.account.userId, app.account.master()) }.let { (it as? ReadNote.Opened)?.text }?.run { title to content }

        private val OpenNote.onScreen get() = title.title to editor.html()

        // The note's screen (`SyncedNoteScreen.kt`)

        private fun show(view: NoteView.Editor): OpenNote {
            val activity = activity()
            val open = OpenNote(activity, view.note, EditorSelfCheck.COLORS, view.file, notes::held, app.scope)
            activity.setContentView(LinearLayout(activity).apply { orientation = LinearLayout.VERTICAL; addView(open.title); addView(open.editor) })
            open.editor.requestFocus()
            open.editor.setSelection(open.editor.length())
            notes.showing(open, view)
            return open
        }

        private fun read() = run {
            when (val read = notes.read(note)) {
                is NoteView.Editor -> {
                    view = read
                    open = show(read).also { keyboard = Keyboard(it.editor) }
                    readings = notes.readings
                }
                is NoteView.InConflict -> {
                    read.conflicts.preview(note)?.let { read.conflicts.resolve(it, ConflictChoice.entries.random(random)) }
                    notes.conflictSettled()
                }
                else -> Unit
            }
        }

        private fun gone() {
            view = null
            open = null
            keyboard = null
        }

        private fun removed(open: OpenNote, isRemade: Boolean) {
            notes.screenStopped(open, isRemade)
            notes.removed(open, isRemade)
            gone()
        }

        /** The screen reads its note again when it is told to. */
        private fun follow(open: OpenNote) {
            if (readings == notes.readings) return
            readings = notes.readings
            run { if (notes.read(note, isOpening = false) !is NoteView.Editor) notes.removed(open).also { gone() } }
        }

        /** Another activity of the app shows the note, over this one, and goes again. */
        private fun anotherOnTop(first: OpenNote) {
            run {
                val second = show(notes.read(note) as? NoteView.Editor ?: return@run)
                notes.screenStopped(first)
                if (random.nextBoolean()) Keyboard(second.editor).commit("w")
                idle(random.nextLong(900))
                notes.screenStopped(second)
                notes.removed(second)
            }
            if (open === first && !notes.isShowing(view)) {
                removed(first, isRemade = false)
                read()
            }
        }

        // What can happen

        private fun key(code: Int) = listOf(KeyEvent.ACTION_DOWN, KeyEvent.ACTION_UP).forEach { open?.editor?.dispatchKeyEvent(KeyEvent(it, code)) }

        private fun answerAll() {
            server.holding?.complete(Unit)
            server.holding = null
            server.writing?.complete(Unit)
            server.writing = null
            server.isDown = false
            server.fails = null
            server.losesAnswer = false
        }

        private fun settle() {
            answerAll()
            app.goOnline(true)
            notes.enterFront()
            keyboard?.finish()
            idle(900)
            app.library.load()
            idle(600)
        }

        private fun theirs() {
            words(server.notes[note]?.fields)?.let(writtenOver::add)
            server.putLive(app.rows.note(1, "One", "<p>theirs ${random.nextInt(3)}</p>"))
        }

        private val steps: List<Pair<String, () -> Unit>> = listOf(
            "type" to { keyboard?.commit("xy") },
            "compose" to { keyboard?.compose("en") },
            "space" to { keyboard?.space() },
            "finish" to { keyboard?.finish() },
            "backspace" to { keyboard?.backspace() },
            "enter" to { keyboard?.enter() },
            "take over a word" to { open?.editor?.length()?.let { if (it > 1) keyboard?.adopt(it - 1, it) } },
            "send a word again" to { open?.editor?.text?.toString()?.let { if (it.length > 1) keyboard?.run { adopt(0, 1); connection.setComposingText(it.take(1), 1) } } },
            "keys" to { for (code in listOf(KeyEvent.KEYCODE_SPACE, KeyEvent.KEYCODE_E, KeyEvent.KEYCODE_N)) key(code) },
            "delete key" to { key(KeyEvent.KEYCODE_DEL) },
            "caret" to { open?.editor?.run { setSelection(random.nextInt(length() + 1)) } },
            "select all" to { open?.editor?.run { setSelection(0, length()) } },
            "bold" to { open?.editor?.toggleMark(EditableMark.BOLD) },
            "undo" to { open?.editor?.undo() },
            "redo" to { open?.editor?.redo() },
            "title" to { open?.title?.append("t") },
            "title word" to { open?.title?.let { Keyboard(it).compose("t") } },
            "title shorter" to { open?.title?.run { if (length() > 1) text.delete(length() - 1, length()) } },
            "copy" to { open?.copy() },
            "100 ms" to { idle(100) },
            "800 ms" to { idle(800) },
            LATER to { idle(900) },
            LATER to { idle(3000) },
            "a minute" to { idle(61_000) },
            "server down" to { server.isDown = true },
            "server fails" to { server.fails = 500 },
            "answers get lost" to { server.losesAnswer = true },
            "requests hang" to { if (server.holding == null) server.holding = CompletableDeferred() },
            "writes hang" to { if (server.writing == null) server.writing = CompletableDeferred() },
            "server answers" to ::answerAll,
            "server answers" to ::answerAll,
            SETTLE to ::settle,
            SETTLE to ::settle,
            SETTLE to ::settle,
            "offline" to { app.goOnline(false) },
            "online" to { app.goOnline(true) },
            "front" to { notes.enterFront() },
            "background" to { open?.let { notes.screenStopped(it) }; notes.leaveFront() },
            "send in the background" to { app.scope.launch { notes.sendInBackground(app.account.userId) } },
            "refresh" to { app.library.load() },
            "flush" to { notes.flush() },
            "retry" to { open?.retry() },
            "pin" to { notes.actions.setPinned(note, random.nextBoolean()) },
            "tag" to { notes.actions.setTag(tag, note, random.nextBoolean()) },
            "theirs" to ::theirs,
            "back" to { open?.let { if (it.saver.flush()) { notes.left(it); gone() } } },
            "remade" to { open?.let { removed(it, isRemade = true) } },
            "another screen on top" to { open?.let(::anotherOnTop) },
        )

        private val reading: Pair<String, () -> Unit> = "open" to ::read

        private fun check() {
            if (server.writes.size != writes) writtenOver.clear()
            writes = server.writes.size
            open?.let(::follow)
            val open = open ?: return
            val words = open.onScreen
            val isComposing = open.title.isComposing || BaseInputConnection.getComposingSpanStart(open.editor.text) >= 0
            if (done.last() in listOf(LATER, SETTLE) && !isComposing) {
                val here = words(notes.openStore!!.note(note)?.fields)
                check(here == words) { "On screen for a while: $words. Stored: $here." }
                checkNotNull(notes.status(open)) { "Nothing is said over words that are stored: $words." }
                stored++
            }
            if (notes.status(open) != NoteSaveCopy.SYNCED) return
            val there = words(server.notes[note]?.fields)
            check(words == there || words in writtenOver) { "\"Synced\" over $words. The server holds $there." }
            synced++
        }

        fun run(): Unit = try {
            server.putTag(tag, "tag")
            server.put(app.rows.note(1, "One", "<p>One</p>"))
            app.unlock()
            notes.enterFront()
            repeat(250) {
                val (name, step) = if (open == null && random.nextInt(3) == 0) reading else steps.random(random)
                done += name
                step()
                check()
                if (random.nextInt(4) == 0) {
                    idle()
                    check()
                }
            }
        } catch (failure: IllegalStateException) {
            throw AssertionError("${failure.message} After: ${done.takeLast(60).joinToString()}", failure)
        } finally {
            answerAll()
            app.scope.cancel()
        }
    }

    @Test
    fun `in any order, synced is said only over the words the server holds, and words on screen get stored`() {
        var synced = 0
        var stored = 0
        for (seed in SEEDS) {
            val orders = Orders(seed)
            try {
                orders.run()
            } catch (failure: AssertionError) {
                throw AssertionError("Seed $seed. ${failure.message}", failure)
            }
            synced += orders.synced
            stored += orders.stored
        }
        // Or it proves nothing.
        assertTrue(synced > 20 * SEEDS.count() && stored > 5 * SEEDS.count(), "$synced, $stored")
    }

    private companion object {
        val SEEDS = (System.getenv("SEEDS") ?: "1..12").split("..").let { it[0].toInt()..it[1].toInt() }
        const val LATER = "later"
        const val SETTLE = "all settles"
    }
}
