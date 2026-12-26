package com.yidhan.core.editor

import com.yidhan.core.crypto.NoteValidation
import com.yidhan.core.notehtml.EditableMark
import com.yidhan.core.notehtml.HeadingLevel
import com.yidhan.core.notehtml.LinkHref
import com.yidhan.core.notehtml.ListKind
import com.yidhan.core.notehtml.NoteTextAlign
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
 * - Any other link, a span, colours and sizes leave plain text. Alignment stays on a paragraph or a heading.
 * - A `div`, a table or an `h4` ends the paragraph before it.
 * - An item that starts with anything but a paragraph gets an empty one first, as the schema asks.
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

        /** The quotes and lists the walk is in. */
        private var places: List<Place> = copy?.around.orEmpty().map { if (it == null) QuoteLevel(++lists) else ListLevel(it, ++lists) }

        /** The tick of the item an `li` opened and nothing has filled yet, or null. */
        private var pendingItem: Boolean? = if (copy?.around?.lastOrNull() != null) copy.checked else null

        /** The [pendingItem] held a list and no words of its own, so it is there only if some come. */
        private var isItemOptional = false

        /** The walk is in a list and in no item of it. What comes then is an item of its own. */
        private var isBetweenItems = copy?.around?.lastOrNull() != null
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
                "p" -> block(element, inherited) { EditorBlock.Paragraph(places, alignOf(element)) }
                "h1", "h2", "h3" -> block(element, inherited) { EditorBlock.Heading(HeadingLevel.of(tag[1].digitToInt())!!, places, alignOf(element)) }
                "ul", "ol" -> inside(ListLevel(kind(element), ++lists)) { visit(element.childNodes(), styled(element, inherited)) }
                "li" -> {
                    close()
                    if (!isBetweenItems) fillItem()
                    val list = places.lastOrNull() as? ListLevel
                    // One with no list around it: ProseMirror puts a run of them in one `ul`.
                    if (list != null) item(element, list, inherited)
                    else {
                        val last = blocks.lastOrNull()?.block?.places
                        val run = bare?.takeIf { last != null && last.size > places.size && last[places.size] == it } ?: ListLevel(ListKind.BULLET, ++lists)
                        bare = run
                        inside(run) { item(element, run, inherited) }
                    }
                }
                "pre" -> {
                    close()
                    startItem()
                    fillItem()
                    code(element)
                }
                "blockquote" -> inside(QuoteLevel(++lists)) {
                    val before = blocks.size
                    visit(element.childNodes(), styled(element, inherited))
                    close()
                    if (blocks.size == before) ensureOpen()
                }
                "hr" -> {
                    close()
                    startItem()
                    fillItem()
                    blocks += PasteSlice.Block(EditorBlock.Rule(places), "", IntArray(0))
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

        /** The list of the `li`s with no list around them. */
        private var bare: ListLevel? = null

        private inline fun inside(place: Place, visit: () -> Unit) {
            close()
            val outer = places
            val wasBetween = isBetweenItems
            val waiting = pendingItem
            var isAlone = false
            if (place is ListLevel && (wasBetween || pendingItem != null)) {
                // A list right in a list goes into the item before it. With none, and where an item has no words
                // before it, the outer list is not there.
                val isInItem = pendingItem == null && blocks.lastOrNull()?.block?.places?.let { it.shared(places) == places.size } == true
                isAlone = !isInItem
                if (isAlone) places = places.dropLast(1)
                pendingItem = null
            } else {
                startItem()
                fillItem()
            }
            places = places + place
            isBetweenItems = place is ListLevel
            visit()
            close()
            isBetweenItems = wasBetween
            places = outer
            // Words after that list are still the item's first ones. With none, it is no item.
            if (isAlone && waiting != null) {
                pendingItem = waiting
                isItemOptional = true
            }
        }

        private fun startItem() {
            if (isBetweenItems && pendingItem == null) pendingItem = false
        }

        private fun item(element: Element, list: ListLevel, inherited: Int) {
            // Tiptap's rule (`TaskItem.parseHTML`).
            pendingItem = list.isTask && element.hasAttr("data-checked") && element.attr("data-checked").let { it == "" || it == "true" }
            isBetweenItems = false
            isItemOptional = false
            visit(element.childNodes(), styled(element, inherited))
            close()
            // An empty item is still an item.
            if (isItemOptional) pendingItem = null else fillItem()
            isItemOptional = false
            isBetweenItems = true
        }

        /** An item that starts with something else than a paragraph has an empty one first. */
        private fun fillItem() {
            if (pendingItem == null) return
            ensureOpen()
            finish()
        }

        private fun block(element: Element, inherited: Int, block: () -> EditorBlock) {
            close()
            startItem()
            val made = block()
            if (made is EditorBlock.Paragraph) openItem(made.align)
            else fillItem()
            if (open == null) open = made
            visit(element.childNodes(), styled(element, inherited))
            close()
        }

        /** Opens the paragraph the item starts with, when none has. */
        private fun openItem(align: NoteTextAlign?) {
            open = EditorBlock.Item(places, pendingItem ?: return, align)
            pendingItem = null
            isItemOptional = false
        }

        private fun alignOf(element: Element) = declarations(element)["text-align"]?.let { value -> NoteTextAlign.entries.firstOrNull { it.name.lowercase() == value } }

        private fun code(element: Element) {
            element.select("br").forEach { it.replaceWith(TextNode("\n")) }
            element.select("script, style, template").remove()
            // The line end pages put after the last line stays, as on the web.
            val code = element.wholeText().withPlainLineEnds()
            open = EditorBlock.Code(places)
            for (char in code) add(char, if (char == '\n') MarkBits.BREAK else PasteMarkRules.CODE_BLOCK)
            finish()
        }

        private fun ensureOpen() {
            if (open != null) return
            startItem()
            openItem(null)
            if (open == null) open = EditorBlock.Paragraph(places)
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
