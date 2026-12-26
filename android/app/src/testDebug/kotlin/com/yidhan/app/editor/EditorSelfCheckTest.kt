package com.yidhan.app.editor

import android.widget.FrameLayout
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** Runs the emulator's self-check here, so CI fails when a check would. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h1300dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class EditorSelfCheckTest {
    @Test
    fun `every check passes`() {
        val activity = activity()
        val window = FrameLayout(activity).also(activity::setContentView)
        settleLooper()
        val lines = mutableListOf<String>()
        val failed = runBlocking { EditorSelfCheck(window, settle = { it.drawFrames() }, log = lines::add).run() }
        assertEquals(0, failed, lines.joinToString("\n"))
        assertTrue(lines.last().startsWith("EDITOR-SELF-CHECK DONE passed="), lines.last())
    }

    /** `kotlinNoteHtml.test.tsx` opens that case in the web's editor and fails on any change. */
    @Test
    fun `the notes the self-check types are ones the web opens unchanged`() {
        val file = File("../../tests/contract-fixtures/kotlin-note-html.json")
        val cases = Json.parseToJsonElement(file.readText()).jsonObject.getValue("cases").jsonArray.map { it.jsonObject }
        for ((name, html) in listOf("typed/note" to EditorSelfCheck.TYPED_NOTE, "typed/lists" to EditorSelfCheck.TYPED_LIST, "typed/blocks" to EditorSelfCheck.TYPED_BLOCKS)) {
            val case = cases.single { it.getValue("name").jsonPrimitive.content == name }
            assertEquals(html, case.getValue("html").jsonPrimitive.content)
        }
    }
}
