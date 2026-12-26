package com.yidhan.core.editor

import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.LinkHref
import com.yidhan.core.notehtml.ListKind
import org.jsoup.Jsoup
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode

/**
 * Reads pasted HTML as ProseMirror's `parseSlice` reads it with the web editor's schema, kept to
 * what the editor holds (`PasteHTMLReader.swift`).
 *
 * It keeps `p`, `h1` to `h3`, `ul`, `ol`, checklists, `li`, `br`, `blockquote`, `pre` and `hr`; bold from `strong`, `b` and
 * `font-weight`; italic from `em`, `i` and `font-style`; underline from `u` and strikethrough from
 * `s`, `del` and `strike`, both from `text-decoration` too; `code`; `mark`, without its colour; and a
 * link whose address [LinkHref] allows. Everything else keeps its words and loses itself:
 * - Any other link, a span, colours, sizes and alignment leave plain text.
 * - A `div`, a table or an `h4` ends the paragraph before it.
 * - An item holds one paragraph here (K8-5). A second one, or a code block, is a paragraph or a code
 *   block after it. Code that starts an item is its text, with hard breaks. A quote in an item leaves
 *   its words, and a rule nothing.
 * - Scripts, styles, images and inputs leave nothing.
 *
 * With `keepSpaces` (the web's Markdown paste) only line ends become spaces. Without it, white
 * space collapses as a browser collapses it.
 *
 * With [copy], an editor wrote the HTML: every `br` is a hard break the writer made, and the text
 * comes from inside an item when the copy says so.
 */
internal object PasteHtmlReader {
    fun read(html: String, links: LinkTable, keepSpaces: Boolean, copy: EditorHtml.Context? = null): List<PasteSlice.Block> =
        Reader(links, keepSpaces, copy).run {
            visit(Jsoup.parseBodyFragment(html).body().childNodes(), 0)
            close()
            blocks
        }

    /** ProseMirror's `blockTags`, less those read by name below. */
    private val BLOCKS = setOf(
        "address", "article", "aside", "canvas", "dd", "div", "dl", "fieldset", "figcaption", "figure",
        "footer", "form", "h4", "h5", "h6", "header", "hgroup", "output", "section", "table", "tfoot",
    )

    /** Gone with their content. */
    private val IGNORED = setOf(
        "head", "noscript", "object", "script", "style", "title", "template", "img", "input", "video", "audio", "iframe",
        "embed", "svg", "canvas", "picture", "source", "track", "meta", "link", "base", "select", "textarea", "button", "wbr",
    )

    /** A `br` that ends one of these is kept. One that ends a block is only how browsers write an empty line. */
    private val INLINE_PARENTS = setOf(
        "a", "abbr", "acronym", "b", "cite", "code", "del", "em", "i", "ins", "kbd", "label", "output", "q", "ruby", "s",
        "samp", "span", "strong", "sub", "sup", "time", "u", "tt", "var",
    )

    private val BOLD_WEIGHT = Regex("bold(er)?|[5-9][0-9]{2,}")
    private val BOLD = MarkBits.of(EditableMark.BOLD)
    private val ITALIC = MarkBits.of(EditableMark.ITALIC)
    private val UNDERLINE = MarkBits.of(EditableMark.UNDERLINE)
    private val STRIKE = MarkBits.of(EditableMark.STRIKE)

    /** Deeper than this the rest is read as plain text. The walk is recursive, and real pages nest far less. */
    private const val MAX_DEPTH = 48

    private fun Char.isSpace() = this == ' ' || this == '\t' || this == '\n' || this == '\r' || this == '\u000C'

    private class Reader(private val links: LinkTable, private val keepSpaces: Boolean, private val copy: EditorHtml.Context?) {
        val blocks = mutableListOf<PasteSlice.Block>()

        /** The paragraph being filled, or null between two. */
        private var open: EditorBlock? = null
        private val text = StringBuilder()
        private val marks = mutableListOf<Int>()

        /** The number of the last list or quote. */
        private var lists = 0

        /** The quotes the walk is in. */
        private var quotes = List(copy?.quotes ?: 0) { ++lists }

        /** An item of the list the walk is in, or null outside any. Its path is the lists around it. */
        private var list = copy?.list?.let { EditorBlock.Item(listOf(ListLevel(it, ++lists)), quotes = quotes) }

        /** The item an `li` opened and nothing has filled yet. */
        private var pendingItem = list?.copy(checked = copy?.checked == true)
        private var depth = 0

        fun visit(children: List<Node>, inherited: Int) {
            if (depth >= MAX_DEPTH) {
                for (node in children) {
                    if (node is TextNode) addText(node.wholeText, inherited)
                    else if (node is Element && node.normalName() !in IGNORED) addText(node.text(), inherited)
                }
                return
            }
            depth++
            val last = children.indexOfLast { it !is TextNode || it.wholeText.isNotEmpty() }
            children.forEachIndexed { i, node ->
                if (node is TextNode) addText(node.wholeText, inherited)
                else if (node is Element) visit(node, inherited, isLast = i >= last)
            }
            depth--
        }

        private fun visit(element: Element, inherited: Int, isLast: Boolean) {
            when (val tag = element.normalName()) {
                in IGNORED -> return
                "br" -> if (!isLast || copy != null || element.parent()?.normalName() in INLINE_PARENTS) {
                    ensureOpen()
                    add('\n', inherited or MarkBits.BREAK)
                }
                "p" -> block(element, inherited, EditorBlock.Paragraph(quotes))
                "h1", "h2", "h3" -> block(element, inherited, EditorBlock.Heading(HeadingLevel.of(tag[1].digitToInt())!!, quotes))
                "ul", "ol" -> {
                    close()
                    pendingItem = null
                    val outer = list
                    list = newList(kind(element), outer)
                    visit(element.childNodes(), styled(element, inherited))
                    close()
                    pendingItem = null
                    list = outer
                }
                "li" -> {
                    close()
                    val outer = list
                    // One with no list around it: ProseMirror puts a run of them in one `ul`.
                    val item = outer
                        ?: bare?.takeIf { bare -> (blocks.lastOrNull()?.block as? EditorBlock.Item)?.path?.isIn(bare.path) == true }
                        ?: newList(ListKind.BULLET, null).also { bare = it }
                    list = item
                    // Tiptap's rule (`TaskItem.parseHTML`).
                    val isTicked = item.kind == ListKind.TASK && element.hasAttr("data-checked") && element.attr("data-checked").let { it == "" || it == "true" }
                    pendingItem = item.copy(checked = isTicked)
                    val before = blocks.size
                    visit(element.childNodes(), styled(element, inherited))
                    // An empty item is still an item.
                    if (pendingItem != null && blocks.size == before && open == null) ensureOpen()
                    close()
                    pendingItem = null
                    list = outer
                }
                "pre" -> {
                    close()
                    code(element)
                }
                "blockquote" -> {
                    close()
                    val outer = quotes
                    if (list == null) quotes = outer + ++lists
                    visit(element.childNodes(), styled(element, inherited))
                    close()
                    quotes = outer
                }
                "hr" -> {
                    close()
                    if (list == null) blocks += PasteSlice.Block(EditorBlock.Rule(quotes), "", IntArray(0))
                }
                in BLOCKS -> {
                    close()
                    visit(element.childNodes(), styled(element, inherited))
                    close()
                }
                else -> visit(element.childNodes(), styled(element, inherited))
            }
        }

        private fun kind(list: Element) = when {
            list.normalName() == "ol" -> ListKind.ORDERED
            list.attr("data-type") == "taskList" -> ListKind.TASK
            else -> ListKind.BULLET
        }

        private fun newList(kind: ListKind, outer: EditorBlock.Item?) =
            EditorBlock.Item(outer?.path.orEmpty() + ListLevel(kind, ++lists), quotes = quotes)

        /** The list of the `li`s with no list around them. */
        private var bare: EditorBlock.Item? = null

        private fun block(element: Element, inherited: Int, block: EditorBlock) {
            close()
            open = pendingItem ?: block
            pendingItem = null
            visit(element.childNodes(), styled(element, inherited))
            close()
        }

        private fun code(element: Element) {
            element.select("br").forEach { it.replaceWith(TextNode("\n")) }
            element.select("script, style, template").remove()
            // The line end pages put after the last line stays, as on the web, but not in an item's text.
            val code = element.wholeText().withPlainLineEnds().let { if (pendingItem == null) it else it.removeSuffix("\n") }
            open = pendingItem ?: EditorBlock.Code(quotes)
            pendingItem = null
            for (char in code) add(char, if (char == '\n') MarkBits.BREAK else PasteMarkRules.CODE_BLOCK)
            finish()
        }

        private fun ensureOpen() {
            if (open != null) return
            open = pendingItem ?: EditorBlock.Paragraph(quotes)
            pendingItem = null
        }

        private fun add(char: Char, mask: Int) {
            text.append(char)
            marks += mask
        }

        private fun addText(raw: String, mask: Int) {
            if (open == null) {
                // White space between blocks is not content.
                if (raw.all { it.isSpace() }) return
                ensureOpen()
            }
            for (char in raw) when {
                !char.isSpace() -> add(char, mask)
                keepSpaces -> add(if (char == '\n' || char == '\r') ' ' else char, mask)
                // One space for a run of them, and none at the start of a line.
                text.isNotEmpty() && !text.last().isSpace() -> add(' ', mask)
            }
        }

        fun close() {
            if (open == null) return
            if (!keepSpaces) while (text.isNotEmpty() && text.last().isSpace() && marks.last() and MarkBits.BREAK == 0) {
                text.setLength(text.length - 1)
                marks.removeAt(marks.lastIndex)
            }
            finish()
        }

        private fun finish() {
            blocks += PasteSlice.Block(open!!, text.toString().withWholeCharacters(), marks.toIntArray())
            open = null
            text.setLength(0)
            marks.clear()
        }

        /** The marks inside an element: its style first, which can also clear one, then its tag. */
        private fun styled(element: Element, inherited: Int): Int {
            val style = declarations(element)
            val weight = style["font-weight"]
            val slant = style["font-style"]
            var mask = inherited
            if (weight == "400") mask = mask and BOLD.inv() else if (weight != null && BOLD_WEIGHT.matches(weight)) mask = MarkBits.add(mask, BOLD)
            if (slant == "normal") mask = mask and ITALIC.inv() else if (slant == "italic") mask = MarkBits.add(mask, ITALIC)
            val lines = style["text-decoration"].orEmpty()
            if ("line-through" in lines) mask = MarkBits.add(mask, STRIKE)
            if ("underline" in lines) mask = MarkBits.add(mask, UNDERLINE)
            val mark = when (element.normalName()) {
                "strong" -> BOLD
                "b" -> if (weight == "normal") 0 else BOLD
                "em" -> ITALIC
                "i" -> if (slant == "normal") 0 else ITALIC
                "u" -> UNDERLINE
                "s", "del", "strike" -> STRIKE
                "code" -> MarkBits.of(EditableMark.CODE)
                "mark" -> MarkBits.of(EditableMark.HIGHLIGHT)
                "a" -> address(element)?.let(links::bits) ?: 0
                else -> 0
            }
            return MarkBits.add(mask, mark)
        }

        /** Tiptap keeps a link it allows, and the sanitizer trims its address on the next save. */
        private fun address(link: Element): String? {
            val href = link.attr("href")
            return NoteValidation.ecmaScriptTrim(href).takeIf { LinkHref.tiptapAllows(href) && LinkHref.isKeptByWeb(it) }
        }

        private fun declarations(element: Element): Map<String, String> =
            element.attr("style").split(';').mapNotNull { declaration ->
                val colon = declaration.indexOf(':')
                if (colon < 0) null
                else declaration.take(colon).trim().lowercase() to declaration.drop(colon + 1).trim().lowercase().removeSuffix("!important").trim()
            }.toMap()
    }
}
