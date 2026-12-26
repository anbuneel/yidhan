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
 * the iPhone's verdict. Android edits less, so [firstSubset] says which of the iPhone's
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
    fun `a note the iPhone refuses is refused here`() {
        val refused = cases.filter { it.text("expect") != "editable" }
        assertTrue(refused.size > 100, "only ${refused.size} cases")
        for (case in refused) {
            val result = FidelityGate.check(stored(case))
            val reason = (result as? FidelityResult.ReadOnly ?: error("${case.text("name")} opened")).reason
            // The same reason, unless something Android does not edit yet comes first. Any link the web would
            // not write is LINK here, so that the reader hears about the link; the iPhone tells some apart.
            if (reason == ReadOnlyReason.LINK) assertTrue(case.text("expect") in setOf("link", "attribute"), case.text("name"))
            else if (reason !in notYet) assertEquals(case.text("expect"), camelCase(reason), case.text("name"))
        }
    }

    @Test
    fun `the first subset round-trips byte for byte and the rest is refused`() {
        val counts = mutableMapOf<ReadOnlyReason?, Int>()
        for (case in cases.filter { it.text("expect") == "editable" }) {
            // An edit case holds a second stored form: what the web saves after the edit.
            for (html in listOfNotNull(stored(case), case["storedAfterEdit"]?.let { case.text("storedAfterEdit") })) {
                val reason = if (html != stored(case) && case.text("name") in refusedEdits) {
                    assertEquals(FidelityResult.ReadOnly(refusedEdits.getValue(case.text("name"))), FidelityGate.check(html))
                    continue
                } else if (firstSubset.matches(html)) {
                    assertRoundTrips(html, case.text("name"))
                    null
                } else {
                    val result = FidelityGate.check(html)
                    (result as? FidelityResult.ReadOnly ?: error("${case.text("name")} opened: $html")).reason
                        .also { assertTrue(it in notYet || it == ReadOnlyReason.WHITESPACE, "${case.text("name")}: $it") }
                }
                counts[reason] = (counts[reason] ?: 0) + 1
            }
        }
        println("Editable or refused, by reason: $counts")
        assertTrue(counts.getValue(null) > 2300, "$counts")
        // Two edits leave a raw tab or line feed in a paragraph, which the web itself collapses on the next load.
        assertEquals(notYet + ReadOnlyReason.WHITESPACE, counts.keys.filterNotNull().toSet(), "a reason no case reaches")
        assertEquals(2, counts[ReadOnlyReason.WHITESPACE])
    }

    /** What the web autosaves after its first transaction is what Android saves for the same unedited note. */
    @Test
    fun `a save matches the web's first transaction`() {
        val subset = cases.filter { it.text("source") == "editor" && it.text("expect") == "editable" && firstSubset.matches(stored(it)) }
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

        /** A checklist up to its first item's text. The box is ticked where the item is. */
        private const val TASK_LIST = "<ul data-type=\"taskList\">(?:<li data-checked=\"(?:true\" data-type=\"taskItem\"><label><input type=\"checkbox\" checked=\"\"|" +
            "false\" data-type=\"taskItem\"><label><input type=\"checkbox\") disabled=\"\"><span></span></label><div>"

        /** Reasons for what the web writes and Android does not edit yet (K8). */
        private val notYet = setOf(
            ReadOnlyReason.TEXT_ALIGN, ReadOnlyReason.LIST_ITEM_CONTENT,
        )

        /**
         * The first subset, read straight off the HTML: a reading that shares no code with the
         * gate. True only of HTML already in the stored form.
         */
        val firstSubset: Regex = run {
            val inline = "(?:[^<\\t\\n\\r\\f\\u2028\\u2029]|</?(?:strong|em|s|u|mark|code)>|<br>|</a>|<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"[^\"<>]+\">)*+"
            // Lists nested up to 12 levels, which is more than any case here. Stored HTML always closes the tag it opened.
            val list = (1..12).fold("(?!)") { nested, _ -> "(?:<[uo]l>(?:<li><p>$inline</p>(?:$nested)*+</li>)++</[uo]l>|$TASK_LIST<p>$inline</p>(?:$nested)*+</div></li>)++</ul>)" }
            val leaf = "<p>$inline</p>|<h1>$inline</h1>|<h2>$inline</h2>|<h3>$inline</h3>|<hr>|<pre><code>[^<\\r\\f\\u2028\\u2029]*+</code></pre>|$list"
            // Quotes nested up to 3 levels.
            val quote = (1..3).fold("(?!)") { nested, _ -> "(?:<blockquote>(?:$leaf|$nested)++</blockquote>)" }
            Regex("(?:$leaf|$quote)*+")
        }
    }
}
