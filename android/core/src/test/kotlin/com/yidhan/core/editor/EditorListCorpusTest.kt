package com.yidhan.core.editor

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.text
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.NoteHtmlSerializer
import com.yidhan.core.notehtml.NoteTextAlign
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * The `edit` and `checklistEdit` cases of `web-note-html.json`: the same note and the same keys,
 * commands, pastes and box taps must store what the web stored, with the caret in the same place. It runs every case
 * whose note and result Android's editor can hold and whose steps it has.
 */
class EditorListCorpusTest {
    /** The web's result is one the editor can hold, but Android gives another. */
    private val different = mapOf<String, String>()

    @Test
    fun `Android stores what the web stores`() {
        var run = 0
        val failures = mutableListOf<String>()
        for (case in Fixtures.read(File("../../tests/contract-fixtures/web-note-html.json")).list("cases")) {
            if (case.text("source") !in setOf("edit", "checklistEdit") || openNote(case.text("stored")) !is NoteOpening.Editable) continue
            // Where the iPhone differs on purpose, its reasons hold here too: the last paragraph, and tabs. But this
            // editor can hold all that the web's writes, so what the iPhone's cannot hold is no reason here.
            val iPhone = case["ios"]?.jsonObject?.takeIf { it.text("reason") != "outsideSubset" }
            val expected = iPhone?.text("stored") ?: case.text("storedAfterEdit")
            val name = case.text("name")
            if (openNote(expected) !is NoteOpening.Editable || name in different) continue
            val steps = case.list("steps")
            if (!steps.all(::isHere)) continue
            run++
            val typist = Typist(case.text("stored"))
            steps.forEach { typist.step(it) }
            val saved = NoteHtmlSerializer.serializeForSave(typist.engine.document)
            val caret = typist.point(typist.selection.end)
            val wanted = numbers(iPhone?.get("caret") ?: case.getValue("caretAfterEdit"))
            if (saved != expected || caret != wanted) failures += "$name\n  want $wanted $expected\n  got  $caret $saved"
            // One undo at a time, all the way back.
            while (typist.engine.canUndo) typist.undo()
            assertEquals(case.text("stored"), typist.html, "$name undone")
        }
        assertEquals("", failures.joinToString("\n"))
        println("Web edits replayed: $run")
        assertTrue(run > 880, "only $run cases ran")
    }

    /** The arrows up and down are the text view's. */
    private fun isHere(step: JsonObject): Boolean {
        val (what, value) = step.entries.single()
        return when (what) {
            "at", "select", "type", "typeKeys", "check", "pasteHTML", "pasteText", "mark", "link", "unlink" -> true
            "key" -> value.string in KEYS
            "command" -> value.string in COMMANDS
            else -> false
        }
    }

    private fun Typist.step(step: JsonObject) {
        val (what, value) = step.entries.single()
        when (what) {
            "at" -> at(offset(numbers(value)))
            "select" -> value.jsonArray.map { offset(numbers(it)) }.let { (from, to) -> select(from, to) }
            // The first puts the text in as a program would, and the second is typed.
            "type" -> {
                engine.smartTypography = false
                type(value.string)
                engine.smartTypography = true
            }
            "typeKeys" -> type(value.string)
            "check" -> run { toggleTask(offset(listOf(value.jsonPrimitive.int, 0)), selection) }
            "pasteHTML" -> paste(html = value.string)
            "pasteText" -> paste(text = value.string)
            "mark" -> run { toggleMark(EditableMark.valueOf(value.string.uppercase()), selection) }
            "link" -> link(LinkAddress.parse(value.string)!!)
            "unlink" -> link(null)
            "key" -> KEYS.getValue(value.string)()
            "command" -> COMMANDS.getValue(value.string)()
        }
    }

    internal fun runAll(t: Typist, steps: List<JsonObject>) = steps.forEach { t.step(it) } // PROBE
    internal fun pointOf(t: Typist) = t.point(t.selection.end) // PROBE

    private fun numbers(value: JsonElement) = value.jsonArray.map { it.jsonPrimitive.int }

    private val JsonElement.string get() = jsonPrimitive.content

    /** The web's points count text blocks only, and a rule is none. */
    private fun Typist.textBlocks() = buffer.paragraphStarts(0, buffer.text.length).filter { buffer.block(it) !is EditorBlock.Rule }

    private fun Typist.offset(point: List<Int>) = textBlocks()[point[0]] + point[1]

    private fun Typist.point(at: Int): List<Int> {
        val starts = textBlocks().filter { it <= at }
        return listOf(starts.lastIndex, at - starts.last())
    }

    private companion object {
        val KEYS = mapOf<String, Typist.() -> Unit>(
            "Enter" to { type("\n") },
            "Backspace" to { backspace() },
            "Delete" to { deleteForward() },
            "Shift-Enter" to { hardBreak() },
            "Tab" to { run { sinkItems(selection) } },
            "ArrowRight" to { engine.exitMark(selection)?.let(::at) ?: at(minOf(selection.start + 1, buffer.text.length)) },
            "Mod-b" to mark(EditableMark.BOLD),
            "Mod-e" to mark(EditableMark.CODE),
            "Mod-i" to mark(EditableMark.ITALIC),
            "Mod-u" to mark(EditableMark.UNDERLINE),
            "Mod-Shift-s" to mark(EditableMark.STRIKE),
            "Mod-Shift-h" to mark(EditableMark.HIGHLIGHT),
            "Mod-Shift-b" to { run { toggleQuote(selection) } },
            "Mod-Alt-c" to { run { toggleCode(selection) } },
            "Mod-Shift-l" to align(NoteTextAlign.LEFT),
            "Mod-Shift-e" to align(NoteTextAlign.CENTER),
            "Mod-Shift-r" to align(NoteTextAlign.RIGHT),
            "Mod-Shift-j" to align(NoteTextAlign.JUSTIFY),
            "Shift-Tab" to { run { liftItems(selection) } },
        )

        fun mark(mark: EditableMark): Typist.() -> Unit = { run { toggleMark(mark, selection) } }
        fun align(align: NoteTextAlign): Typist.() -> Unit = { run { setAlign(align, selection) } }
        fun block(block: EditorBlock): Typist.() -> Unit = { run { setBlock(block, selection) } }
        val COMMANDS = mapOf<String, Typist.() -> Unit>(
            "bulletList" to { run { toggleList(ListKind.BULLET, selection) } },
            "orderedList" to { run { toggleList(ListKind.ORDERED, selection) } },
            "taskList" to { run { toggleList(ListKind.TASK, selection) } },
            "blockquote" to { run { toggleQuote(selection) } },
            "codeBlock" to { run { toggleCode(selection) } },
            "alignCenter" to { run { toggleCenter(selection) } },
            "horizontalRule" to { engine.insertRule(selection)?.let(::at); buffer.checkBlocks() },
            "paragraph" to block(EditorBlock.Paragraph()),
            "heading1" to { run { toggleHeading(HeadingLevel.ONE, selection) } },
            "heading2" to { run { toggleHeading(HeadingLevel.TWO, selection) } },
            "heading3" to { run { toggleHeading(HeadingLevel.THREE, selection) } },
        )
    }
}
