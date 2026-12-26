package com.yidhan.core.notehtml

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.text
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** The web's sanitizer gives these texts; `HtmlSanitizer` must give the same. */
class HtmlSanitizerTest {
    private fun fixture(name: String) = Fixtures.read(File("../../tests/contract-fixtures/$name"))
    private val corpus = fixture("web-note-html.json").list("cases")

    @Test
    fun `hostile and odd HTML comes out as the web leaves it, and stays so`() {
        val cases = fixture("web-backup-restore.json").list("sanitizer")
        assertTrue(cases.size >= 40)
        for (case in cases) {
            val output = HtmlSanitizer.sanitize(case.text("input"))
            assertEquals(case.text("output"), output, case.text("name"))
            assertEquals(output, HtmlSanitizer.sanitize(output), "${case.text("name")} twice")
        }
    }

    @Test
    fun `the corpus's imported HTML becomes what the web stored`() {
        val imports = corpus.filter { it.text("source") == "import" }
        assertTrue(imports.isNotEmpty())
        for (case in imports) assertEquals(case.text("stored"), HtmlSanitizer.sanitize(case.text("input")), case.text("name"))
    }

    @Test
    fun `a stored note is not changed`() {
        for (case in corpus.filter { it.text("source") != "verbatim" }) {
            assertEquals(case.text("stored"), HtmlSanitizer.sanitize(case.text("stored")), case.text("name"))
        }
    }

    /** So a list or a paste written on the phone goes through an export and an import as it is. */
    @Test
    fun `a note Android's editor wrote is not changed`() {
        val written = fixture("kotlin-note-html.json").list("cases")
        assertTrue(written.any { "<li>" in it.text("html") })
        for (case in written) assertEquals(case.text("html"), HtmlSanitizer.sanitize(case.text("html")), case.text("name"))
    }

    /** Not in the shared fixture. Each output is what the web's `sanitizeHtml` gave. */
    @Test
    fun `the start of the page, a noscript and odd attribute values are read as the web reads them`() {
        for ((input, output) in listOf(
            "<style>p{}</style>\n\n<p>a</p>" to "<p>a</p>",
            "\r\n<p>a</p>" to "\r\n<p>a</p>",
            "<p>a</p><noscript>n</noscript>" to "<p>a</p>",
            "<p data-z=\"/>\" data-y=\"</style>\" style=\"\">a</p>" to "<p data-z=\"/>\" style=\"\">a</p>",
        )) assertEquals(output, HtmlSanitizer.sanitize(input))
    }
}
