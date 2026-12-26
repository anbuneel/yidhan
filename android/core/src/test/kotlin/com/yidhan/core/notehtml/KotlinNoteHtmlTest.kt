package com.yidhan.core.notehtml

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.text
import com.yidhan.core.editor.EditorSave
import com.yidhan.core.editor.Typist
import com.yidhan.core.notehtml.EditableBlock.Heading
import com.yidhan.core.notehtml.EditableBlock.ItemList
import com.yidhan.core.notehtml.EditableBlock.Paragraph
import com.yidhan.core.notehtml.EditableInline.HardBreak
import com.yidhan.core.notehtml.EditableInline.Text
import com.yidhan.core.notehtml.EditableMark.BOLD
import com.yidhan.core.notehtml.EditableMark.CODE
import com.yidhan.core.notehtml.EditableMark.HIGHLIGHT
import com.yidhan.core.notehtml.EditableMark.ITALIC
import com.yidhan.core.notehtml.EditableMark.STRIKE
import com.yidhan.core.notehtml.EditableMark.UNDERLINE
import java.io.File
import kotlin.random.Random
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * Writes `tests/contract-fixtures/kotlin-note-html.json`: notes saved with
 * [NoteHtmlSerializer.serializeForSave], for the web to load.
 * `src/components/kotlinNoteHtml.test.tsx` opens each one in the real editor and fails if
 * Tiptap changes a byte or reports an update.
 *
 * The file is committed, and the first test fails when it is stale. To rewrite it, in
 * `android/`:
 *
 *     YIDHAN_WRITE_KOTLIN_VECTORS=1 ./gradlew :core:test --tests '*KotlinNoteHtmlTest'
 *
 * Every document is synthetic.
 */
class KotlinNoteHtmlTest {
    private val file = File("../../tests/contract-fixtures/kotlin-note-html.json")

    @Test
    fun `the committed file is what this code writes`() {
        val fresh = json(cases)
        if (System.getenv("YIDHAN_WRITE_KOTLIN_VECTORS") == "1") {
            file.writeText(fresh)
            println("Wrote $file")
            return
        }
        assertTrue(file.exists() && file.readText() == fresh, STALE)
    }

    @Test
    fun `what Android saves opens again, unchanged`() {
        for ((name, html) in cases) assertReopens(html, name)
    }

    /** Untidy documents no one would think to write by hand. The seed is fixed, so a failure repeats. */
    @Test
    fun `any document, once saved, opens again unchanged`() {
        val random = Random(42)
        val pieces = listOf(
            " ", "  ", "\u00A0", "\t", "\n", "\r", "\u000C", "\u2028", "\u2029", "\u0000", "\u0001", "\u007F", "\u0085", "\u200B",
            "\uFEFF", "\uFFFE", "a", "&", "&amp;", "&nbsp", "<", ">", "<p>", "</p>", "<!--", "\"", "'", "e\u0301", "\uD83D\uDC4D",
        )
        val links = listOf(null, null, "https://a.example/?a=1&b=\"2\"\u00A0c", "https://b.example", "/notes")
        fun content() = List(random.nextInt(5)) {
            val marks = EditableMark.entries.filter { random.nextBoolean() }.toSet()
            val link = links.random(random)
            if (random.nextInt(4) == 0) HardBreak(marks, link) else Text(List(random.nextInt(4)) { pieces.random(random) }.joinToString(""), marks, link)
        }
        fun align() = if (random.nextInt(4) == 0) NoteTextAlign.entries.random(random) else null
        fun block(depth: Int): EditableBlock = when (random.nextInt(if (depth < 4) 8 else 4)) {
            0 -> Paragraph(content(), align())
            1 -> Heading(HeadingLevel.entries.random(random), content(), align())
            2 -> EditableBlock.Code(List(random.nextInt(4)) { pieces.random(random) }.joinToString(""))
            3 -> EditableBlock.Rule
            4 -> EditableBlock.Quote(List(random.nextInt(4)) { block(depth + 1) })
            else -> ListKind.entries.random(random).let { kind ->
                ItemList(kind, List(random.nextInt(3)) {
                    EditableListItem(content(), List(random.nextInt(3)) { block(depth + 1) }, checked = kind == ListKind.TASK && random.nextBoolean(), align())
                })
            }
        }
        repeat(20_000) {
            val document = EditableDocument(
                List(random.nextInt(4)) {
                    block(depth = 0)
                },
            )
            val settled = document.applyingSaveRules()
            assertEquals(settled, assertReopens(NoteHtmlSerializer.serializeForSave(document), "$document"))
        }
    }

    private fun assertReopens(html: String, name: String): EditableDocument {
        val document = (FidelityGate.check(html) as? FidelityResult.Editable ?: error("$name does not open: $html")).document
        assertEquals(html, NoteHtmlSerializer.serializeForSave(document), name)
        return document
    }

    private val cases: List<Pair<String, String>> by lazy {
        val written = built.map { (name, blocks) -> name to NoteHtmlSerializer.serializeForSave(EditableDocument(blocks)) }
        val web = Fixtures.read(File("../../tests/contract-fixtures/web-note-html.json")).list("cases")
            .map { it.text("name") to FidelityGate.check(it.text("stored")) }
            .mapNotNull { (name, result) -> (result as? FidelityResult.Editable)?.let { "corpus/$name" to NoteHtmlSerializer.serializeForSave(it.document) } }
        // The web corpus starts many edits from the same note. The web loads each HTML once.
        val all = (written + typed + web).distinctBy { it.second }
        check(all.map { it.first }.toSet().size == all.size) { "two cases share a name" }
        all
    }

    private companion object {
        const val STALE = "kotlin-note-html.json is stale. In android/, run: " +
            "YIDHAN_WRITE_KOTLIN_VECTORS=1 ./gradlew :core:test --tests '*KotlinNoteHtmlTest'"

        private val b = setOf(BOLD)
        private val i = setOf(ITALIC)
        private val br = HardBreak()

        private const val A = "https://a.example"
        private fun a(text: String, marks: Set<EditableMark> = emptySet()) = Text(text, marks, A)
        private fun t(text: String, marks: Set<EditableMark> = emptySet()) = Text(text, marks)
        private fun p(vararg content: EditableInline) = Paragraph(content.toList())
        private fun p(text: String) = p(t(text))
        private fun h(level: Int, vararg content: EditableInline) = Heading(HeadingLevel.of(level)!!, content.toList())
        private fun item(vararg content: EditableInline) = EditableListItem(content.toList())
        private fun EditableListItem.with(vararg blocks: EditableBlock) = copy(blocks = blocks.toList())
        private fun EditableBlock.aligned(align: NoteTextAlign) = if (this is Heading) copy(align = align) else (this as Paragraph).copy(align = align)
        private fun ul(vararg items: EditableListItem) = ItemList(ListKind.BULLET, items.toList())
        private fun ol(vararg items: EditableListItem) = ItemList(ListKind.ORDERED, items.toList())
        private fun tasks(vararg items: EditableListItem) = ItemList(ListKind.TASK, items.toList())
        private fun quote(vararg blocks: EditableBlock) = EditableBlock.Quote(blocks.toList())
        private fun code(text: String) = EditableBlock.Code(text)
        private val EditableListItem.done get() = copy(checked = true)

        /** Documents as the editor could build them, untidy ones included. */
        val built: List<Pair<String, List<EditableBlock>>> = listOf(
            "blocks/paragraph" to listOf(p("A paragraph.")),
            "blocks/emptyDocument" to emptyList(),
            "blocks/emptyParagraphs" to listOf(p("a"), p(), p(), p("b")),
            "blocks/headings" to listOf(h(1, t("One")), h(2, t("Two")), h(3, t("Three")), p("body")),
            "trailing/endsInHeading" to listOf(p("a"), h(2, t("end"))),
            "trailing/endsInEmptyHeading" to listOf(p("a"), h(1)),
            "trailing/endsInBulletList" to listOf(ul(item(t("one")), item(t("two")))),
            "trailing/endsInEmptyItem" to listOf(ol(item(t("a")), item())),
            "trailing/endsInListWithNoItems" to listOf(h(3, t("a")), ul()),
            "lists/adjacentSameKind" to listOf(ul(item(t("a"))), ul(item(t("b"))), ol(item(t("c"))), ol(item(t("d")))),
            "lists/emptyItems" to listOf(ol(item(), item(t("b")), item()), p()),
            "lists/marksAndBreaks" to listOf(ul(item(t("a", b), br, t("b", i)), item(t("both", b + i)), item(HardBreak(b), t("c", b)), item(br)), p()),
            "lists/nested" to listOf(ol(item(t("a")).with(ul(item(t("b", b)).with(ol(item(t("c")), item(br)))), ol(item(t(" d")))), item(t("e"))), p()),
            "lists/nestedEmptyItems" to listOf(ul(item().with(ul(item().with(ul(item())), item())), item())),
            "lists/nestedListWithNoItems" to listOf(ul(item(t("a")).with(ol()))),
            "lists/twelveLevels" to listOf((1..12).fold(item(t("end"))) { nested, level -> item(t("$level")).with(ul(nested)) }.let { ul(it) }),
            "lists/hundredItems" to listOf(ol(*Array(100) { item(t("Item ${it + 1}")) }), p()),
            "checklists/tickedAndNot" to listOf(p("a"), tasks(item(t("one")).done, item(t("two", b), br, t(" c  ")), item().done, item())),
            "checklists/adjacent" to listOf(tasks(item(t("a")).done), tasks(item(t("b"))), ul(item(t("c")))),
            "checklists/nested" to listOf(
                tasks(item(t("a")).done.with(tasks(item(t("b")).done.with(ul(item(t("c")).with(tasks(item(t("d"))))))), ol(item(t("e")))), item(t("f"))),
                ol(item(t("g")).with(tasks(item(t("h")).done))),
            ),
            "checklists/withNoItems" to listOf(ul(item(t("a")).with(tasks())), tasks()),
            "items/everyBlock" to listOf(
                ul(item(t("a")).with(p("b"), h(2, t("c")), quote(p("d"), code("e\n f")), EditableBlock.Rule, ol(item(t("g"))), p()), item().with(p(" h  "))),
                tasks(item(t("i")).done.with(p("j"), tasks(item(t("k")).with(code("")))), item(t("l")).with(EditableBlock.Rule)),
            ),
            "items/listInQuote" to listOf(ol(item(t("a")).with(quote(ul(item(t("b")).with(p("c"))), tasks(item(t("d")).done))))),
            "items/withNothing" to listOf(ul(item(t("a")).with(quote(), ul(), p("b")))),
            "align/everyOne" to NoteTextAlign.entries.flatMap { listOf(p("a").aligned(it), h(3, t(" b")).aligned(it)) },
            "align/inItemsAndQuotes" to listOf(ul(item(t("a")).copy(align = NoteTextAlign.RIGHT).with(p("b").aligned(NoteTextAlign.CENTER))), quote(p().aligned(NoteTextAlign.JUSTIFY))),
            "align/lastEmptyParagraph" to listOf(p("a"), p().aligned(NoteTextAlign.CENTER)),
            "quotes/everyBlock" to listOf(quote(p("a"), h(2, t("b")), ul(item(t("c")).with(ol(item(t("d"))))), tasks(item(t("e")).done), code("f\n\tg"), EditableBlock.Rule, quote(p("h")), p()), p("i")),
            "quotes/adjacent" to listOf(quote(p("a")), quote(p("b"))),
            "quotes/withNothing" to listOf(p("a"), quote(), quote(quote(ul()))),
            "quotes/spaces" to listOf(quote(p(" a  b "), h(1, br, t(" c")))),
            "code/text" to listOf(code("<p>a & b</p>\n\n  \"c\"\u00A0 \n"), code(""), code("\n\n"), code("\na")),
            "code/lineEnds" to listOf(code("a\r\nb\rc\u2028d\u2029e\u000Cf\u0000g\th")),
            "rules/firstLastAndTwo" to listOf(EditableBlock.Rule, EditableBlock.Rule, p("a"), EditableBlock.Rule),
            "breaks/leading" to listOf(p(br, t("a"))),
            "breaks/trailing" to listOf(p(t("a"), br)),
            "breaks/double" to listOf(p(t("a"), br, br, t("b"))),
            "breaks/inHeading" to listOf(h(1, t("a"), br, t("b"))),
            "marks/overlapping" to listOf(p(t("a", b), t("b", b + i), t("c", i), t("d"))),
            "marks/italicAroundBold" to listOf(p(t("a", i), t("b", b + i), t("c", i))),
            "marks/breakWithDifferentMarks" to listOf(p(t("a", b), HardBreak(i), t("b"))),
            "marks/markedBreakOnly" to listOf(p(HardBreak(b + i))),
            "marks/splitRunsJoined" to listOf(p(t("a", b), t("b", b), t("", i), t("c"))),
            "marks/inHeadingAndItem" to listOf(h(2, t("a", b), t(" "), t("b", i)), ul(item(t("c", b + i)))),
            "marks/allInOne" to listOf(p(t("a", EditableMark.entries.toSet() - CODE), t("b", setOf(UNDERLINE, HIGHLIGHT)), t("c", setOf(STRIKE))), h(3, t("d", setOf(HIGHLIGHT)))),
            "marks/codeTakesNoOther" to listOf(p(t("a", b), t("x < y  z", setOf(CODE, BOLD)), HardBreak(setOf(CODE)), t("*b*", setOf(CODE)), t("c", i))),
            "links/marksInside" to listOf(p(t("see "), a("one "), a("two", b + UNDERLINE), HardBreak(link = A), a("three"), t("."))),
            "links/neighbours" to listOf(p(a("one"), Text("two", link = "$A/2"), a("three"), Text("x", setOf(CODE), A))),
            "links/addresses" to listOf(ul(*listOf("$A/?a=1&b=2", "$A/\"q\"\u00A0'", "mailto:a@b.example", "tel:+15551234", "/notes", "ftp://x").map { item(Text(it, link = it)) }.toTypedArray())),
            "text/entities" to listOf(p("Fish & chips <3 > 2 \"quotes\" 'single'")),
            "text/markupAsText" to listOf(p("<script>alert(1)</script> &amp; &nbsp; <!-- c -->")),
            "text/controlCharacters" to listOf(p("a\u0001b\u001Fc\u007Fd\u0085e")),
            "text/nul" to listOf(p("a\u0000b")),
            "unicode/composedAndDecomposed" to listOf(p("caf\u00E9 cafe\u0301")),
            "unicode/emoji" to listOf(p("\uD83D\uDC4D\uD83C\uDFFD \uD83D\uDC68\u200D\uD83D\uDC69\u200D\uD83D\uDC67 \uD83C\uDDEE\uD83C\uDDF3")),
            "unicode/rightToLeft" to listOf(p(t("\u05E9\u05DC\u05D5\u05DD \u0645\u0631\u062D\u0628\u0627", b))),
            "unicode/tamilAndCjk" to listOf(p("\u0BAE\u0BBF\u0BA4\u0BCD\u0BA4\u0BBF\u0BB1\u0BA9\u0BCD \u65E5\u672C\u8A9E")),
            "unicode/zeroWidth" to listOf(p("a\u200Bb\u200Dc\uFEFFd")),
            "spaces/double" to listOf(p("a  b")),
            "spaces/triple" to listOf(p("a   b")),
            "spaces/edges" to listOf(p(" a  ")),
            "spaces/only" to listOf(p("   ")),
            "spaces/aroundBreak" to listOf(p(t("a  "), br, t("  b"))),
            "spaces/afterMarkedBreak" to listOf(p(t("a", b), HardBreak(b), t(" b"))),
            "spaces/beforeTrailingBreak" to listOf(p(t("a "), br)),
            "spaces/acrossMarks" to listOf(p(t("a ", b), t(" b"), t(" ", i))),
            "spaces/tabsAndNewlines" to listOf(p("a\tb\nc\r\nd\u000Ce")),
            "spaces/lineSeparators" to listOf(p("a\u2028b\u2029c")),
            "spaces/noBreakThenSpace" to listOf(p("a\u00A0 b \u00A0c")),
            "spaces/inHeadingAndItem" to listOf(h(1, t(" h  ")), ul(item(t("  x  ")))),
        )

        /** Notes made by typing and commands in the editor's engine. The app's self-check types the first one on a real `EditText`. */
        val typed: List<Pair<String, String>> by lazy {
            fun save(name: String, typist: Typist) = "typed/$name" to (typist.session.takeSave() as EditorSave.Html).html
            fun mark(typist: Typist, mark: EditableMark) = typist.run { toggleMark(mark, typist.selection) }
            listOf(
                save("note", Typist("<p></p>").also {
                    it.run { toggleHeading(HeadingLevel.ONE, it.selection) }.type("Groceries\nMilk and ")
                    mark(it, BOLD).type("oat")
                    mark(it, BOLD).type(" milk").hardBreak()
                    mark(it, ITALIC).type("today\n")
                    mark(it, ITALIC).type("caf\u00E9 \uD83D\uDC4D & tea <3  two")
                }),
                save("splitAndJoined", Typist("<h2>one <strong>two</strong> three</h2><p>four</p>").also { it.at(6).type("\n").at(0).type("\n").at(12).backspace() }),
                save("overEverything", Typist("<h3>a</h3><p>b<br>c</p>").also { it.select(0, 5).type("x \n y") }),
                save("lastHeading", Typist("<p>a</p>").also { it.at(1).type("\n").run { toggleHeading(HeadingLevel.THREE, it.selection) } }),
                save("lists", Typist("<p></p>").also {
                    it.type("To do\n").run { toggleList(ListKind.BULLET, it.selection) }.type("milk\n")
                    mark(it, BOLD).type("bread").hardBreak().type("brown")
                    mark(it, BOLD).type("\n\nThen\n").run { toggleList(ListKind.ORDERED, it.selection) }.type("bake\neat  it")
                }),
                save("splitList", Typist("<ol><li><p>a</p></li><li><p></p></li><li><p>c</p></li></ol><p></p>").also { it.at(2).type("\n").backspace() }),
                save("nestedLists", Typist("<p></p>").also {
                    fun tab() = it.run { sinkItems(it.selection) }
                    it.run { toggleList(ListKind.BULLET, it.selection) }.type("fruit\n")
                    tab().type("apples\npears\n")
                    tab().run { toggleList(ListKind.ORDERED, it.selection) }.type("ripe\nhard\n\n\nbread")
                }),
                save("checklist", Typist("<p></p>").also {
                    fun tab() = it.run { sinkItems(it.selection) }
                    it.run { toggleList(ListKind.TASK, it.selection) }.type("pack\n")
                    tab().type("socks\nshoes\n\nleave")
                    it.run { toggleTask(0, it.selection) }.run { toggleTask(8, it.selection) }.at(16).type("\n")
                }),
                save("copiedChecklist", Typist("<ul data-type=\"taskList\">${NoteHtmlSerializer.taskItemOpen(true)}<p>a b</p><ul><li><p>c</p></li></ul></div></li></ul><p></p>").also {
                    it.select(1, 5).copyTo(it, it.buffer.text.length)
                }),
                save("pastedTasks", Typist("<p></p>").also { it.paste(text = "- [x] a\n- [ ] **b**\n- c\n1. d") }),
                save("copiedAndPasted", Typist("<ul><li><p>a</p><ol><li><p><strong>b</strong>  c</p></li></ol></li><li><p>d</p></li></ul><p>e</p>".replace("  ", " &nbsp;")).also {
                    it.select(0, 8).copyTo(it, it.buffer.text.length)
                }),
                save("pastedHtml", Typist("<p>ab</p>").also {
                    it.at(1).paste(html = "<h2>One</h2><ul><li><b>x</b><ol><li>y</li></ol></li></ul><blockquote>quote</blockquote><pre>a\n  b</pre><table><td>1<td>2</table>")
                }),
                save("pastedMarkdown", Typist("<p></p>").also { it.paste(text = "# T\r\n\r\n1. a\r\n2. **b**\r\n\r\n[x](y) & <z>") }),
                save("marksAndLinks", Typist("<p></p>").also {
                    for (mark in listOf(UNDERLINE, STRIKE, HIGHLIGHT, CODE)) {
                        mark(it, mark).type(mark.name.lowercase())
                        mark(it, mark).type(" ")
                    }
                    it.type("example.com (www.example.org/a?b=1&c) a@example.com\n").link("https://a.example/").type(" end\n").type("words here").select(it.selection.end - 4, it.selection.end).link("tel:123")
                }),
                save("pastedMarks", Typist("<p></p>").also { it.paste(html = "<p><a href=\"https://a.example/?a&amp;b\">a <b>b</b></a> ==c== ~~d~~ `e` <code>__f__</code> https://b.example/x_y_z</p>") }),
                save("pastedMarkdownMarks", Typist("<p></p>").also { it.paste(text = "- [a](https://a.example?x=1&y) ~~b~~ `c *d*`\n- [e](javascript:x)") }),
                save("blocks", Typist("<p></p>").also {
                    it.type("> quoted\n").run { toggleList(ListKind.BULLET, it.selection) }.type("in it\n\n\n---```kt a <b>\nb\n\n\nafter")
                }),
                save("quotedAndCode", Typist("<h2>a</h2><p>b <strong>c</strong><br>d</p><ul><li><p>e</p></li></ul><p>f</p>").also {
                    it.select(0, 7).run { toggleQuote(it.selection) }.at(5).run { toggleCode(it.selection) }.at(4).run { insertRule(it.selection) }
                }),
                save("copiedBlocks", Typist("<blockquote><p>a</p><pre><code>b\n\tc</code></pre></blockquote><hr><p>d</p>").also {
                    it.select(0, 6).copyTo(it, it.buffer.text.length)
                }),
                save("pastedBlocks", Typist("<p>ab</p>").also { it.at(1).paste(html = "<p>c</p><hr><blockquote><p>d</p><pre>e\n\tf</pre></blockquote><p>g</p>") }),
                save("pastedMarkdownBlocks", Typist("<p></p>").also { it.paste(text = "> a\n> b\n\n---\n\n```\n# c\n\n- d\n```") }),
                save("pastedText", Typist("<ul><li><p>ab</p></li></ul><p></p>").also { it.at(1).paste(text = "one\n\ttwo  _three_\n") }),
            )
        }

        /** Plain JSON with every character outside printable ASCII escaped, so no tool re-encodes or recomposes the file. */
        fun json(cases: List<Pair<String, String>>): String = buildString {
            append("{\n  \"about\": [\n")
            append("    \"Note HTML saved by the Kotlin code, for the web editor to load. Do not edit.\",\n")
            append("    \"Rewrite in android/ with: YIDHAN_WRITE_KOTLIN_VECTORS=1 ./gradlew :core:test --tests '*KotlinNoteHtmlTest'\",\n")
            append("    \"Every document is synthetic. No real note content.\"\n  ],\n  \"cases\": [\n")
            cases.joinTo(this, ",\n") { (name, html) ->
                "    {\n      \"name\": ${quoted(name)},\n      \"html\": ${quoted(html)},\n      \"htmlUtf8Hex\": \"${html.toByteArray().toHexString()}\"\n    }"
            }
            append("\n  ]\n}\n")
        }

        private fun quoted(text: String) = text.map {
            if (it == '"' || it == '\\') "\\$it" else if (it in ' '..'~') "$it" else "\\u%04x".format(it.code)
        }.joinToString("", "\"", "\"")
    }
}
