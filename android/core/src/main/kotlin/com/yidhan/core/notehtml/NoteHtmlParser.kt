package com.yidhan.core.notehtml

import org.jsoup.Jsoup
import org.jsoup.nodes.Element
import org.jsoup.nodes.Node
import org.jsoup.nodes.TextNode

/**
 * Parses a note's stored HTML into [NoteDocument].
 *
 * The input is decrypted stored HTML, which the web sanitized before encrypting. The parser
 * still treats it as untrusted: it never fetches, never runs anything, and never turns
 * markup into text. Its rules mirror the web's:
 *
 * - Elements the web sanitizer removes along with their content are dropped whole.
 * - Any other unknown element keeps its content, as DOMPurify's `KEEP_CONTENT` does.
 * - Only attributes the sanitizer allows reach the model.
 * - Whitespace-only text between blocks is dropped, as ProseMirror's parser drops it.
 *   `getHTML()` never writes any.
 *
 * jsoup stops nesting at 512 levels and keeps the text, so the recursion here is bounded.
 */
object NoteHtmlParser {
    /** `ALLOWED_ATTR` in src/utils/sanitize.ts. */
    val allowedAttributes: Set<String> = setOf(
        "href", "target", "rel", "style", "data-type", "data-checked", "type", "checked", "disabled",
    )

    /** Dropped with everything inside: DOMPurify's `DEFAULT_FORBID_CONTENTS` (3.5). */
    internal val droppedWithContent = setOf(
        "annotation-xml", "audio", "colgroup", "desc", "foreignobject", "head", "iframe", "math", "mi",
        "mn", "mo", "ms", "mtext", "noembed", "noframes", "noscript", "plaintext", "script",
        "selectedcontent", "style", "svg", "template", "thead", "title", "video", "xmp",
    )

    /** Outside the editor's schema and never holding text, so nothing is left once the sanitizer unwraps them. */
    private val emptyElements = setOf(
        "area", "base", "col", "embed", "frame", "image", "img", "link", "meta", "param", "source", "track",
    )

    /**
     * Elements that sit inside a line of text. In a block container they join the current
     * run of inline content; everything else there starts a block.
     */
    private val inlineElements = setOf(
        "a", "abbr", "b", "bdi", "bdo", "br", "cite", "code", "data", "del", "dfn", "em",
        "font", "i", "input", "ins", "kbd", "label", "mark", "q", "s", "samp", "small",
        "span", "strike", "strong", "sub", "sup", "time", "u", "var", "wbr", "button",
    )

    fun parse(html: String): NoteDocument = NoteDocument(blocks(Jsoup.parseBodyFragment(html).body().childNodes()))

    internal fun isDropped(tag: String) = tag in droppedWithContent || tag in emptyElements

    private fun isBlankText(node: Node) = node is TextNode && node.wholeText.all(Char::isHtmlWhitespace)

    // Blocks

    private fun blocks(nodes: List<Node>): List<NoteBlock> {
        val result = mutableListOf<NoteBlock>()
        val run = mutableListOf<Node>()

        fun flushRun() {
            if (!run.all(::isBlankText)) {
                val content = inlines(run)
                if (content.isNotEmpty()) result += LooseInline(content)
            }
            run.clear()
        }

        for (node in nodes) {
            // Comments, data nodes and doctype nodes carry nothing to show.
            if (node is TextNode) run.add(node)
            if (node !is Element) continue
            val tag = node.normalName()
            when {
                isDropped(tag) -> continue
                tag !in inlineElements -> {
                    flushRun()
                    result += block(node, tag)
                }
                containsBlock(node) -> {
                    // Malformed HTML can leave a block inside an inline element, such as an
                    // <h2> inside an unclosed <strong>. Keep the element as a container so
                    // its blocks stay blocks.
                    flushRun()
                    result += Container(tag, allowedAttributes(node), blocks(node.childNodes()))
                }
                else -> run.add(node)
            }
        }
        flushRun()
        return result
    }

    /** True if any descendant is a block element that is kept. */
    private fun containsBlock(element: Element): Boolean = element.children().any { child ->
        val tag = child.normalName()
        !isDropped(tag) && (tag !in inlineElements || containsBlock(child))
    }

    private fun block(element: Element, tag: String): NoteBlock {
        val attributes = allowedAttributes(element)
        val children = element.childNodes()
        return when (tag) {
            "p" -> Paragraph(attributes, inlines(children))
            "h1", "h2", "h3", "h4", "h5", "h6" -> Heading(tag.drop(1).toInt(), attributes, inlines(children))
            "blockquote" -> Blockquote(attributes, blocks(children))
            "pre" -> codeBlock(element, attributes)
            "hr" -> HorizontalRule(attributes)
            "ul" ->
                if (attributes.valueOf("data-type") == "taskList") {
                    TaskList(attributes, taskItems(element))
                } else {
                    BulletList(attributes, listItems(element))
                }
            "ol" -> OrderedList(attributes, listItems(element))
            else -> Container(tag, attributes, blocks(children))
        }
    }

    private fun codeBlock(pre: Element, attributes: List<HtmlAttribute>): CodeBlock {
        val onlyChild = pre.childNodes().singleOrNull() as? Element
        return if (onlyChild?.normalName() == "code") {
            CodeBlock(attributes, allowedAttributes(onlyChild), literalText(onlyChild))
        } else {
            CodeBlock(attributes, null, literalText(pre))
        }
    }

    /** Every descendant's text, in order, exactly as stored. A `<br>` counts as a newline. */
    private fun literalText(node: Node): String = buildString {
        for (child in node.childNodes()) {
            if (child is TextNode) append(child.wholeText)
            if (child !is Element) continue
            val tag = child.normalName()
            when {
                isDropped(tag) -> continue
                tag == "br" -> append('\n')
                else -> append(literalText(child))
            }
        }
    }

    private fun listItems(list: Element): List<ListItem> = groupItems(list).map { item ->
        when (item) {
            is ItemNodes.Li -> ListItem(allowedAttributes(item.element), blocks(item.element.childNodes()))
            is ItemNodes.Stray -> ListItem(emptyList(), blocks(item.nodes))
        }
    }

    private fun taskItems(list: Element): List<TaskItem> = groupItems(list).map { item ->
        when (item) {
            is ItemNodes.Stray -> TaskItem(emptyList(), null, blocks(item.nodes))
            is ItemNodes.Li -> {
                val li = item.element
                val label = li.children().firstOrNull { it.normalName() == "label" }
                val checkbox = label?.children()?.firstOrNull { it.normalName() == "input" }
                // Tiptap reads the content from the item's first <div>, or the item itself.
                val content = firstDescendant(li, "div")?.childNodes() ?: li.childNodes().filter { it !== label }
                TaskItem(allowedAttributes(li), checkbox?.let(::allowedAttributes), blocks(content))
            }
        }
    }

    private sealed interface ItemNodes {
        class Li(val element: Element) : ItemNodes

        /** Content that sat in the list outside any `<li>`. Kept as an item of its own so its text is not lost. */
        class Stray(val nodes: List<Node>) : ItemNodes
    }

    private fun groupItems(list: Element): List<ItemNodes> {
        val result = mutableListOf<ItemNodes>()
        var stray = mutableListOf<Node>()
        fun flushStray() {
            if (stray.any { it is Element || (it is TextNode && !isBlankText(it)) }) result += ItemNodes.Stray(stray)
            stray = mutableListOf()
        }
        for (node in list.childNodes()) {
            if (node is Element && node.normalName() == "li") {
                flushStray()
                result += ItemNodes.Li(node)
            } else {
                stray.add(node)
            }
        }
        flushStray()
        return result
    }

    private fun firstDescendant(element: Element, tag: String): Element? =
        element.children().firstNotNullOfOrNull { if (it.normalName() == tag) it else firstDescendant(it, tag) }

    // Inlines

    private fun inlines(nodes: List<Node>): List<NoteInline> {
        val result = mutableListOf<NoteInline>()
        for (node in nodes) {
            if (node is TextNode && node.wholeText.isNotEmpty()) result += NoteInline.Text(node.wholeText)
            if (node !is Element) continue
            val tag = node.normalName()
            if (isDropped(tag)) continue
            val attributes = allowedAttributes(node)
            result += if (tag == "br") {
                NoteInline.HardBreak(attributes)
            } else {
                NoteInline.Element(InlineMark(markKind(tag), tag, attributes), inlines(node.childNodes()))
            }
        }
        return result
    }

    private fun markKind(tag: String): InlineMark.Kind = when (tag) {
        "strong", "b" -> InlineMark.Kind.BOLD
        "em", "i" -> InlineMark.Kind.ITALIC
        "u" -> InlineMark.Kind.UNDERLINE
        "s", "strike", "del" -> InlineMark.Kind.STRIKE
        "code" -> InlineMark.Kind.CODE
        "mark" -> InlineMark.Kind.HIGHLIGHT
        "a" -> InlineMark.Kind.LINK
        else -> InlineMark.Kind.OTHER
    }

    private fun allowedAttributes(element: Element): List<HtmlAttribute> =
        element.attributes().mapNotNull { attribute ->
            val name = attribute.key.lowercase()
            if (name in allowedAttributes) HtmlAttribute(name, attribute.value) else null
        }
}

/** HTML's ASCII whitespace: space, tab, line feed, form feed, carriage return. */
internal fun Char.isHtmlWhitespace(): Boolean =
    this == ' ' || this == '\t' || this == '\n' || this == '\u000C' || this == '\r'
