package com.yidhan.app.export

import androidx.test.platform.app.InstrumentationRegistry
import com.yidhan.core.crypto.NoteText
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.text
import com.yidhan.core.export.MarkdownExporter
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.noteId
import java.io.ByteArrayOutputStream
import java.time.Instant
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject

/**
 * The web's Markdown on Android's own regular expressions. `core`'s tests check the same file on
 * the JVM, whose regular expressions are another implementation.
 */
class MarkdownDeviceTest {
    private fun markdown(html: String): String {
        val note = LibraryNote(noteId(1), LibraryNote.Opened(NoteText("t", html)))
        val file = MarkdownExporter.export(listOf(note), Instant.EPOCH).files.single()
        return ByteArrayOutputStream().also(file::writeTo).toByteArray().decodeToString().removePrefix("---\n# t\n---\n\n")
    }

    @Test
    fun everyStoredFormAndEdgeCaseBecomesTheWebsMarkdown() {
        val web = InstrumentationRegistry.getInstrumentation().context.assets
            .open("web-markdown-export.json").use { Json.parseToJsonElement(it.reader().readText()) }.jsonObject
        val cases = web.list("corpus") + web.list("edges")
        assertTrue(cases.size > 1_700)
        assertEquals(emptyList(), cases.filter { markdown(it.text("html")) != it.text("markdown") }.map { it.text("name") })
    }

    @Test
    fun aVeryLongListConverts() {
        val items = 20_000
        val html = (1..items).joinToString("", "<ul>", "</ul>") { "<li>item $it</li>" }
        assertEquals((1..items).joinToString("\n") { "- item $it" }, markdown(html))
    }
}
