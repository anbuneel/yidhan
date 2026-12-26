package com.yidhan.core.notehtml

/**
 * Writes an [EditableDocument] as the web stores it: what Tiptap's `getHTML()` gives after
 * `sanitizeHtml`, byte for byte. The twin of the iPhone's NoteHTMLSerializer.swift, for the
 * part of the schema Android edits. Each rule comes from the web code and is pinned by
 * `web-note-html.json`:
 *
 * - No attributes except a checklist's, a link's and an alignment's, `<br>` with no slash, nothing between tags.
 * - `&`, `<`, `>` and U+00A0 become `&amp;`, `&lt;`, `&gt;` and `&nbsp;`. Quotes stay. This
 *   is the HTML fragment serialization algorithm, which `getHTML()` and DOMPurify both run.
 * - A link opens first and then the marks in the schema's order, so bold is always outside
 *   italic. Each stays open across neighbours that share it.
 */
object NoteHtmlSerializer {
    /**
     * The model exactly as it is, with no save rules. The fidelity gate compares this with
     * the stored HTML, so opening a note never changes a byte.
     */
    fun serialize(document: EditableDocument): String = buildString { blocks(document.blocks) }

    private fun StringBuilder.blocks(blocks: List<EditableBlock>) {
        for (block in blocks) {
            when (block) {
                is EditableBlock.Paragraph -> textBlock("p", block.content, block.align)
                is EditableBlock.Heading -> textBlock("h${block.level.number}", block.content, block.align)
                is EditableBlock.ItemList -> list(block)
                is EditableBlock.Quote -> element("blockquote") { blocks(block.blocks) }
                is EditableBlock.Code -> element("pre") { element("code") { appendHtmlText(block.text) } }
                EditableBlock.Rule -> append("<hr>")
            }
        }
    }

    private fun StringBuilder.list(list: EditableBlock.ItemList) {
        val isTask = list.kind == ListKind.TASK
        append(if (isTask) "<ul data-type=\"taskList\">" else if (list.kind == ListKind.BULLET) "<ul>" else "<ol>")
        for (item in list.items) {
            append(if (isTask) taskItemOpen(item.checked) else "<li>")
            textBlock("p", item.content, item.align)
            blocks(item.blocks)
            append(if (isTask) "</div></li>" else "</li>")
        }
        append(if (list.kind == ListKind.ORDERED) "</ol>" else "</ul>")
    }

    /** The start of a checklist's item: Tiptap's `renderHTML` for TaskItem, after `sanitizeHtml`, which writes `checked=""` and adds `disabled=""`. */
    internal fun taskItemOpen(checked: Boolean): String =
        "<li data-checked=\"$checked\" data-type=\"taskItem\"><label><input type=\"checkbox\"${if (checked) " checked=\"\"" else ""} disabled=\"\"><span></span></label><div>"

    /** What Android saves: the save rules applied, then serialized. Every save goes through here. */
    fun serializeForSave(document: EditableDocument): String = serialize(document.applyingSaveRules())

    private fun StringBuilder.textBlock(tag: String, content: List<EditableInline>, align: NoteTextAlign?) {
        append('<').append(tag)
        if (align != null) append(" style=\"").append(align.style).append('"')
        append('>')
        inline(content)
        append("</").append(tag).append('>')
    }

    private fun StringBuilder.element(tag: String, content: () -> Unit) {
        append('<').append(tag).append('>')
        content()
        append("</").append(tag).append('>')
    }

    /**
     * ProseMirror's `DOMSerializer.serializeFragment`: keep the open marks the next node
     * shares, from the outside in, close the rest, then open what it adds.
     */
    private fun StringBuilder.inline(content: List<EditableInline>) {
        // The start tags that are open.
        val open = ArrayDeque<String>()
        fun closeTo(depth: Int) {
            while (open.size > depth) append("</").append(open.removeLast().drop(1).takeWhile(Char::isAsciiLetter)).append('>')
        }
        for (node in content.normalized()) {
            val wanted = listOfNotNull(node.link?.let(::linkOpen)) + EditableMark.entries.filter { it in node.marks }.map(::startTag)
            val shared = open.zip(wanted).takeWhile { (a, b) -> a == b }.size
            closeTo(shared)
            for (tag in wanted.drop(shared)) {
                append(tag)
                open.addLast(tag)
            }
            when (node) {
                is EditableInline.Text -> appendHtmlText(node.text)
                is EditableInline.HardBreak -> append("<br>")
            }
        }
        closeTo(0)
    }

    private fun startTag(mark: EditableMark) = when (mark) {
        EditableMark.BOLD -> "<strong>"
        EditableMark.CODE -> "<code>"
        EditableMark.ITALIC -> "<em>"
        EditableMark.STRIKE -> "<s>"
        EditableMark.UNDERLINE -> "<u>"
        EditableMark.HIGHLIGHT -> "<mark>"
    }

    /** Tiptap's `target` and `rel`, then the address. An attribute's value escapes `"` too. [LinkHref] keeps `<` and `>` out. */
    private fun linkOpen(href: String) = buildString {
        append("<a target=\"_blank\" rel=\"noopener noreferrer\" href=\"")
        append(href.replace("&", "&amp;").replace("\"", "&quot;").replace("\u00A0", "&nbsp;"))
        append("\">")
    }
}

/** Text as `innerHTML` writes it. */
internal fun StringBuilder.appendHtmlText(text: String) {
    for (char in text) {
        when (char) {
            '&' -> append("&amp;")
            '<' -> append("&lt;")
            '>' -> append("&gt;")
            '\u00A0' -> append("&nbsp;")
            else -> append(char)
        }
    }
}

/** ProseMirror's own rules for inline content: no empty text, neighbouring text with the same marks is one node, and code has no other mark. */
internal fun List<EditableInline>.normalized(): List<EditableInline> {
    val result = mutableListOf<EditableInline>()
    for (given in this) {
        val node = given.withoutMarksOnCode()
        val last = result.lastOrNull()
        when {
            node is EditableInline.Text && node.text.isEmpty() -> continue
            node is EditableInline.Text && last is EditableInline.Text && last.marks == node.marks && last.link == node.link ->
                result[result.lastIndex] = last.copy(text = last.text + node.text)
            else -> result += node
        }
    }
    return result
}

private fun EditableInline.withoutMarksOnCode(): EditableInline {
    if (EditableMark.CODE !in marks || marks.size == 1 && link == null) return this
    val code = setOf(EditableMark.CODE)
    return when (this) {
        is EditableInline.Text -> EditableInline.Text(text, code)
        is EditableInline.HardBreak -> EditableInline.HardBreak(code)
    }
}

/**
 * The document as Android saves it. These rules apply when the writer edits, never when a
 * note opens.
 *
 * 1. **It ends in a paragraph.** StarterKit's TrailingNode adds an empty one to a document
 *    that ends in anything else, and the web then autosaves a note nobody edited. An empty
 *    document becomes one empty paragraph, as in the web editor.
 * 2. **Spaces survive the web's load.** ProseMirror collapses a run of ASCII whitespace to
 *    one space, and drops a space at the start of a block, after a hard break, or at the end
 *    of a block. Each space it would drop is written as U+00A0 instead, as a browser does.
 *    Line breaks and tabs become spaces first.
 * 3. Empty text is dropped and neighbours with the same marks are joined. So is a list with
 *    no items or a quote with nothing in it, which holds no words and which the web would not keep.
 * 4. Code keeps its spaces and tabs. Any other line break in it becomes a line feed.
 */
fun EditableDocument.applyingSaveRules(): EditableDocument {
    val settled = blocks.mapNotNull(::settling)
    return EditableDocument(if (settled.lastOrNull() is EditableBlock.Paragraph) settled else settled + EditableBlock.Paragraph(emptyList()))
}

private fun settling(block: EditableBlock): EditableBlock? = when (block) {
    is EditableBlock.Paragraph -> block.copy(content = settlingSpaces(block.content))
    is EditableBlock.Heading -> block.copy(content = settlingSpaces(block.content))
    is EditableBlock.ItemList -> settlingList(block)
    is EditableBlock.Quote -> block.blocks.mapNotNull(::settling).takeIf { it.isNotEmpty() }?.let(EditableBlock::Quote)
    is EditableBlock.Code -> EditableBlock.Code(block.text.replace("\r\n", "\n").map(::settlingCode).joinToString(""))
    EditableBlock.Rule -> block
}

private fun settlingCode(char: Char): Char = when {
    char == '\u0000' || char == '\u000C' -> ' '
    char != '\t' && char.isLineStructure() -> '\n'
    else -> char
}

private fun settlingList(list: EditableBlock.ItemList): EditableBlock.ItemList? =
    list.copy(items = list.items.map { it.copy(content = settlingSpaces(it.content), blocks = it.blocks.mapNotNull(::settling)) })
        .takeIf { it.items.isNotEmpty() }

private fun settlingSpaces(content: List<EditableInline>): List<EditableInline> {
    val nodes = content.normalized()
    // The character before this one in the block; null at the start and after a break.
    var previous: Char? = null
    return nodes.mapIndexed { index, node ->
        if (node !is EditableInline.Text) {
            previous = null
            return@mapIndexed node
        }
        val settled = StringBuilder(node.text.length)
        node.text.forEachIndexed { position, original ->
            var char = if (original.isLineStructure() || original == '\u0000') ' ' else original
            val atBlockEnd = index == nodes.lastIndex && position == node.text.lastIndex
            if (char == ' ' && (previous == null || previous == ' ' || atBlockEnd)) char = '\u00A0'
            settled.append(char)
            previous = char
        }
        node.copy(text = settled.toString())
    }
}

/**
 * Characters that never sit in an editable note's text: tab, line feed, carriage return and
 * form feed, which ProseMirror would collapse, and U+2028 and U+2029, which break lines.
 */
internal fun Char.isLineStructure(): Boolean =
    (isHtmlWhitespace() && this != ' ') || this == '\u2028' || this == '\u2029'
