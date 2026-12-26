package com.yidhan.core.notehtml

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.text
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.serialization.json.JsonObject

/**
 * The fidelity gate over `web-note-html.json`, the HTML the web stores. The file's `expect` is
 * the iPhone's verdict. Android edits less, so [webForm] says which of the iPhone's
 * editable notes Android opens.
 */
class EditableCorpusTest {
    private val cases = Fixtures.read(File("../../tests/contract-fixtures/web-note-html.json")).list("cases")

    private fun stored(case: JsonObject) = case.text("stored").also {
        // The JSON decoder must not have changed a byte, or nothing below means anything.
        assertEquals(case.text("storedUtf8Hex"), it.toByteArray().toHexString(), case.text("name"))
    }

    private fun assertRoundTrips(html: String, name: String): EditableDocument {
        val result = FidelityGate.check(html)
        val document = (result as? FidelityResult.Editable ?: error("$name: $result")).document
        assertEquals(html.toByteArray().toHexString(), NoteHtmlSerializer.serialize(document).toByteArray().toHexString(), name)
        return document
    }

    @Test
    fun `a note the iPhone refuses is refused here, but for a list in a quote in an item`() {
        val refused = cases.filter { it.text("expect") != "editable" }
        assertTrue(refused.size > 100, "only ${refused.size} cases")
        for (case in refused) {
            if (case.text("name") in openHere) {
                assertRoundTrips(stored(case), case.text("name"))
                continue
            }
            val result = FidelityGate.check(stored(case))
            val reason = (result as? FidelityResult.ReadOnly ?: error("${case.text("name")} opened")).reason
            // Any link the web would not write is LINK here, so that the reader hears about the link; the iPhone tells some apart.
            if (reason == ReadOnlyReason.LINK) assertTrue(case.text("expect") in setOf("link", "attribute"), case.text("name"))
            else assertEquals(case.text("expect"), camelCase(reason), case.text("name"))
        }
    }

    @Test
    fun `all the web's editor writes round-trips byte for byte`() {
        val counts = mutableMapOf<ReadOnlyReason?, Int>()
        for (case in cases.filter { it.text("expect") == "editable" }) {
            // An edit case holds a second stored form: what the web saves after the edit.
            for (html in listOfNotNull(stored(case), case["storedAfterEdit"]?.let { case.text("storedAfterEdit") })) {
                val reason = if (html != stored(case) && case.text("name") in refusedEdits) {
                    assertEquals(FidelityResult.ReadOnly(refusedEdits.getValue(case.text("name"))), FidelityGate.check(html))
                    continue
                } else if (webForm.matches(html)) {
                    assertRoundTrips(html, case.text("name"))
                    null
                } else {
                    val result = FidelityGate.check(html)
                    (result as? FidelityResult.ReadOnly ?: error("${case.text("name")} opened: $html")).reason
                        .also { assertEquals(ReadOnlyReason.WHITESPACE, it, case.text("name")) }
                }
                counts[reason] = (counts[reason] ?: 0) + 1
            }
        }
        println("Editable or refused, by reason: $counts")
        assertTrue(counts.getValue(null) > 2700, "$counts")
        // Two edits leave a raw tab or line feed in a paragraph, which the web itself collapses on the next load.
        assertEquals(setOf(null, ReadOnlyReason.WHITESPACE), counts.keys)
        assertEquals(2, counts[ReadOnlyReason.WHITESPACE])
    }

    /** What the web autosaves after its first transaction is what Android saves for the same unedited note. */
    @Test
    fun `a save matches the web's first transaction`() {
        val subset = cases.filter { it.text("source") == "editor" && it.text("expect") == "editable" && webForm.matches(stored(it)) }
        assertTrue(subset.size > 100, "only ${subset.size} cases")
        for (case in subset) {
            val document = assertRoundTrips(stored(case), case.text("name"))
            assertEquals(case.text("storedAfterFirstTransaction"), NoteHtmlSerializer.serializeForSave(document), case.text("name"))
        }
    }

    private fun camelCase(reason: ReadOnlyReason) =
        reason.name.lowercase().replace(Regex("_(.)")) { it.groupValues[1].uppercase() }

    companion object {
        /**
         * Web edits whose result neither the iPhone nor Android opens: two neighbouring links with one
         * address, which the web joins on its next load, an address with `<`, which browsers write in two ways,
         * and a pasted `target`, which they do not keep.
         */
        private val refusedEdits = mapOf(
            "linkEdit/linkOverPartOfALink" to ReadOnlyReason.NOT_STORED_FORM, "linkEdit/linkFromInsideALinkOut" to ReadOnlyReason.NOT_STORED_FORM,
            "linkPaste/htmlHrefAngleBrackets" to ReadOnlyReason.LINK, "linkPaste/htmlTargetSelf" to ReadOnlyReason.LINK,
        )

        /** What the iPhone's flat model cannot hold. */
        private val openHere = setOf("longForm/listInQuoteInItem", "longForm/taskListInQuoteInItem")

        /** The start of a checklist's item, up to its first paragraph. */
        private const val TASK = "<li data-checked=\"(?:true\" data-type=\"taskItem\"><label><input type=\"checkbox\" checked=\"\"|" +
            "false\" data-type=\"taskItem\"><label><input type=\"checkbox\") disabled=\"\"><span></span></label><div>"

        /**
         * All that the web's editor writes, read straight off the HTML: a reading that shares no code with
         * the gate. True only of HTML already in the stored form. Stored HTML always closes the tag it opened.
         */
        val webForm: Regex = run {
            val inline = "(?:[^<\\t\\n\\r\\f\\u2028\\u2029]|</?(?:strong|em|s|u|mark|code)>|<br>|</a>|<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"[^\"<>]+\">)*+"
            val align = "(?: style=\"text-align: (?:left|right|center|justify);\")?+>$inline"
            val paragraph = "<p$align</p>"
            val leaf = "$paragraph|<h1$align</h1>|<h2$align</h2>|<h3$align</h3>|<hr>|<pre><code>[^<\\r\\f\\u2028\\u2029]*+</code></pre>"
            // Quotes and lists nested up to 7 levels, which is more than any case here.
            val block = (1..7).fold("(?!)") { nested, _ ->
                "(?:$leaf|<blockquote>(?:$nested)++</blockquote>|(?:<[uo]l>|<ul data-type=\"taskList\">)(?:(?:<li>|$TASK)$paragraph(?:$nested)*+(?:</div>)?+</li>)++</[uo]l>)"
            }
            Regex("(?:$block)*+")
        }
    }
}
