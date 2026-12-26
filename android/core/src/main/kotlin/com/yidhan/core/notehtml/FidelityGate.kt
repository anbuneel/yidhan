package com.yidhan.core.notehtml

/**
 * Why a note opens read-only. The gate reports the first reason it meets, in document order.
 * A note inside the subset that still fails the byte compare is [NOT_STORED_FORM].
 */
enum class ReadOnlyReason {
    // The web editor does not write these; only an import can store them.

    /** A `text-align` written in another way than the web's editor writes it. */
    TEXT_ALIGN,

    /** An item that does not start with a paragraph. The web's editor puts an empty one there. */
    LIST_ITEM_CONTENT,

    /**
     * A link the web's editor would not write: no address, one [LinkHref] refuses, such as
     * `javascript:`, or another `target` or `rel`. Never editable, and never repaired.
     */
    LINK,

    /** `<h4>` to `<h6>`. */
    HEADING_LEVEL,

    /** `<ul></ul>` or `<ol></ol>`, or a checklist with no items. */
    EMPTY_LIST,

    /** A list more than [MAX_LIST_DEPTH] levels deep. */
    LIST_DEPTH,

    /** A quote more than [MAX_QUOTE_DEPTH] levels deep. */
    QUOTE_DEPTH,

    /** An element outside the schema: `div`, `span`, an unknown tag. */
    OTHER_ELEMENT,

    /** An attribute on an element the editor writes without one. */
    ATTRIBUTE,

    /** Text or inline content outside any block. */
    LOOSE_CONTENT,

    /** A tab or line break in text, which ProseMirror would collapse, or U+2028 or U+2029. Code may hold tabs and line feeds. */
    WHITESPACE,

    /**
     * Inside the subset, but the serializer does not give the stored bytes back: a `<br />`,
     * `&quot;`, `<b>`, marks in another order, a class, whitespace between blocks. Never
     * repaired.
     */
    NOT_STORED_FORM,
}

/** What the gate decided. A refused note gives a reason and no document, so there is nothing to save. */
sealed interface FidelityResult {
    /** The note can be edited. [NoteHtmlSerializer.serialize] gives back exactly the stored HTML. */
    data class Editable(val document: EditableDocument) : FidelityResult

    /** The note opens read-only and is never saved from Android. */
    data class ReadOnly(val reason: ReadOnlyReason) : FidelityResult
}

/**
 * A note is editable only when it uses nothing outside [EditableDocument] and serializing it
 * gives the stored HTML back unchanged. This is the locked-note rule again: never save over
 * content you could not read whole.
 *
 * The comparison is the serializer's output against the stored string, never a jsoup
 * re-print: jsoup decodes entities and tidies markup as it parses. Whatever the parser drops
 * on the way (a class, a comment, whitespace between blocks) is caught there too. Kotlin
 * compares strings by UTF-16 unit, so a composed and a decomposed é differ.
 */
object FidelityGate {
    fun check(storedHtml: String): FidelityResult {
        val document = try {
            editable(NoteHtmlParser.parse(storedHtml))
        } catch (refusal: Refusal) {
            return FidelityResult.ReadOnly(refusal.reason)
        }
        if (NoteHtmlSerializer.serialize(document) != storedHtml) {
            return FidelityResult.ReadOnly(ReadOnlyReason.NOT_STORED_FORM)
        }
        return FidelityResult.Editable(document)
    }

    /** Stops the conversion. Never leaves this file, and carries no note text. */
    private class Refusal(val reason: ReadOnlyReason) : Exception(reason.name, null, false, false)

    private fun refuse(reason: ReadOnlyReason): Nothing = throw Refusal(reason)

    private fun refuseAny(attributes: List<HtmlAttribute>) {
        if (attributes.isNotEmpty()) refuse(ReadOnlyReason.ATTRIBUTE)
    }

    private fun editable(parsed: NoteDocument) = EditableDocument(parsed.blocks.map { block(it, quotes = 0, lists = 0) })

    /** [quotes] and [lists] are how many of each it is in. */
    private fun block(block: NoteBlock, quotes: Int, lists: Int): EditableBlock = when (block) {
        is Paragraph -> EditableBlock.Paragraph(textBlock(block.attributes, block.content), align(block.attributes, block.textAlign))
        is Heading -> {
            val level = HeadingLevel.of(block.level) ?: refuse(ReadOnlyReason.HEADING_LEVEL)
            EditableBlock.Heading(level, textBlock(block.attributes, block.content), align(block.attributes, block.textAlign))
        }
        is BulletList -> list(ListKind.BULLET, block.attributes, block.items, lists) { item(it.attributes, it.blocks, quotes, lists) }
        is OrderedList -> list(ListKind.ORDERED, block.attributes, block.items, lists) { item(it.attributes, it.blocks, quotes, lists) }
        // The byte compare checks the values of these attributes, the label, the box and the `div`.
        is TaskList -> list(ListKind.TASK, block.attributes.without("data-type"), block.items, lists) {
            item(it.attributes.without("data-type", "data-checked"), it.blocks, quotes, lists, it.isChecked)
        }
        is Blockquote -> {
            // The web's editor drops a quote's `text-align`, so one with it is an import's.
            refuseAny(block.attributes)
            if (quotes == MAX_QUOTE_DEPTH) refuse(ReadOnlyReason.QUOTE_DEPTH)
            // It fills an empty quote in, too.
            if (block.blocks.isEmpty()) refuse(ReadOnlyReason.NOT_STORED_FORM)
            EditableBlock.Quote(block.blocks.map { block(it, quotes + 1, lists) })
        }
        is CodeBlock -> {
            refuseAny(block.preAttributes)
            refuseAny(block.codeAttributes ?: refuse(ReadOnlyReason.NOT_STORED_FORM))
            if (block.text.any { it != '\n' && it != '\t' && it.isLineStructure() }) refuse(ReadOnlyReason.WHITESPACE)
            EditableBlock.Code(block.text)
        }
        is HorizontalRule -> {
            refuseAny(block.attributes)
            EditableBlock.Rule
        }
        is Container -> refuse(ReadOnlyReason.OTHER_ELEMENT)
        is LooseInline -> refuse(ReadOnlyReason.LOOSE_CONTENT)
    }

    private fun <T> list(kind: ListKind, attributes: List<HtmlAttribute>, items: List<T>, lists: Int, item: (T) -> EditableListItem): EditableBlock.ItemList {
        if (lists == MAX_LIST_DEPTH) refuse(ReadOnlyReason.LIST_DEPTH)
        refuseAny(attributes)
        if (items.isEmpty()) refuse(ReadOnlyReason.EMPTY_LIST)
        return EditableBlock.ItemList(kind, items.map(item))
    }

    private fun List<HtmlAttribute>.without(vararg names: String) = filter { it.name !in names }

    private fun item(attributes: List<HtmlAttribute>, blocks: List<NoteBlock>, quotes: Int, lists: Int, checked: Boolean = false): EditableListItem {
        refuseAny(attributes)
        val first = blocks.firstOrNull() as? Paragraph ?: refuse(ReadOnlyReason.LIST_ITEM_CONTENT)
        val content = textBlock(first.attributes, first.content)
        return EditableListItem(content, blocks.drop(1).map { block(it, quotes, lists + 1) }, checked, align(first.attributes, first.textAlign))
    }

    /** The alignment of a paragraph or heading, written exactly as the web's editor writes it. */
    private fun align(attributes: List<HtmlAttribute>, align: NoteTextAlign?): NoteTextAlign? {
        val style = attributes.valueOf("style") ?: return null
        if (align == null || style != align.style) refuse(if (style.contains("text-align", ignoreCase = true)) ReadOnlyReason.TEXT_ALIGN else ReadOnlyReason.ATTRIBUTE)
        return align
    }

    /** A paragraph's or heading's content. */
    private fun textBlock(attributes: List<HtmlAttribute>, content: List<NoteInline>): List<EditableInline> {
        refuseAny(attributes.without("style"))
        return buildList { flatten(content, emptySet(), null) }.normalized()
    }

    private fun MutableList<EditableInline>.flatten(content: List<NoteInline>, marks: Set<EditableMark>, link: String?) {
        for (node in content) {
            when (node) {
                is NoteInline.Text -> {
                    if (node.text.any(Char::isLineStructure)) refuse(ReadOnlyReason.WHITESPACE)
                    add(EditableInline.Text(node.text, marks, link))
                }
                is NoteInline.HardBreak -> {
                    refuseAny(node.attributes)
                    add(EditableInline.HardBreak(marks, link))
                }
                is NoteInline.Element -> if (node.mark.kind == InlineMark.Kind.LINK) {
                    flatten(node.content, marks, link(node.mark.attributes))
                } else {
                    val added = mark(node.mark.kind)
                    refuseAny(node.mark.attributes)
                    flatten(node.content, marks + added, link)
                }
            }
        }
    }

    /** The address of a link in the web's form. The compare checks the order of the attributes. */
    private fun link(attributes: List<HtmlAttribute>): String {
        val href = attributes.valueOf("href")
        val isStoredForm = attributes.size == 3 && attributes.valueOf("target") == "_blank" && attributes.valueOf("rel") == "noopener noreferrer"
        if (href == null || !isStoredForm || !LinkHref.isKeptByWeb(href)) refuse(ReadOnlyReason.LINK)
        return href
    }

    /**
     * `<b>`, `<i>`, `<del>` and `<strike>` map to a mark here; the compare refuses them, since the
     * serializer writes `<strong>`, `<em>` and `<s>`. It refuses code with another mark too.
     */
    private fun mark(kind: InlineMark.Kind): EditableMark = when (kind) {
        InlineMark.Kind.BOLD -> EditableMark.BOLD
        InlineMark.Kind.ITALIC -> EditableMark.ITALIC
        InlineMark.Kind.UNDERLINE -> EditableMark.UNDERLINE
        InlineMark.Kind.STRIKE -> EditableMark.STRIKE
        InlineMark.Kind.CODE -> EditableMark.CODE
        InlineMark.Kind.HIGHLIGHT -> EditableMark.HIGHLIGHT
        InlineMark.Kind.LINK, InlineMark.Kind.OTHER -> refuse(ReadOnlyReason.OTHER_ELEMENT)
    }
}
