package com.yidhan.core.notehtml

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/** `web-note-html.json`: stored HTML written by the web code (`scripts/note-html-corpus.mjs`). */
class NoteHtmlCorpusTest {
    private val cases = Json.parseToJsonElement(File("../../tests/contract-fixtures/web-note-html.json").readText())
        .jsonObject.getValue("cases").jsonArray.map { it.jsonObject }

    private fun JsonObject.string(name: String) = getValue(name).jsonPrimitive.content

    @Test
    fun `every case parses and keeps every word`() {
        assertTrue(cases.size > 200, "only ${cases.size} cases")
        for (case in cases) {
            val stored = case.string("stored")
            // The JSON decoder must not have changed a byte, or nothing below means anything.
            assertEquals(case.string("storedUtf8Hex"), stored.toByteArray().toHexString(), case.string("name"))
            assertEquals(wordsIn(stored), allText(NoteHtmlParser.parse(stored).blocks).filterNot { it.isSpacing() }, case.string("name"))
        }
    }

    @Test
    fun `a case of the editor's own schema has no container or loose text`() {
        for (case in cases.filter { it.string("expect") == "editable" }) {
            val odd = NoteHtmlParser.parse(case.string("stored")).blocks.flatMap(::withDescendants).filter { it is Container || it is LooseInline }
            assertEquals(emptyList(), odd, case.string("name"))
        }
    }

    private fun withDescendants(block: NoteBlock): List<NoteBlock> = listOf(block) + when (block) {
        is Blockquote -> block.blocks
        is Container -> block.blocks
        is BulletList -> block.items.flatMap { it.blocks }
        is OrderedList -> block.items.flatMap { it.blocks }
        is TaskList -> block.items.flatMap { it.blocks }
        else -> emptyList()
    }.flatMap(::withDescendants)

    /** The text a plain tag-stripper finds, spacing aside: a reading that shares no code with the parser. */
    private fun wordsIn(html: String): String = html
        .replace(Regex("<script.*?</script>", RegexOption.IGNORE_CASE), "")
        .replace(Regex("<!--.*?-->"), "")
        .replace(Regex("<hr[^>]*>", RegexOption.IGNORE_CASE), "—")
        .replace(Regex("</?[a-zA-Z](\"[^\"]*\"|[^>\"])*>"), "")
        .replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&nbsp;", "\u00a0")
        .replace("&copy;", "©").replace("&#38;", "&").replace("&amp;", "&")
        .filterNot { it.isSpacing() }

    private fun Char.isSpacing() = isHtmlWhitespace() || this == '|'
}
