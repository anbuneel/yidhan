package com.yidhan.core.notehtml

/**
 * Why a note opens read-only. The gate reports the first reason it meets, in document order.
 * A note inside the subset that still fails the byte compare is [NOT_STORED_FORM].
 */
enum class ReadOnlyReason {
    // The web editor writes these and Android does not edit them yet. Each goes, or gets
    // narrower, in the K8 session named.

    /** A checklist (K8-2). */
    TASK_LIST,

    /** Underline, strikethrough, inline code or highlight (K8-3). */
    MARK,

    /**
     * Any link (K8-3). A link the web would not keep, such as `javascript:`, stays read-only
     * for good: K8-3 needs the iPhone's `LinkHref` rule before it opens the others.
     */
    LINK,

    /** `<blockquote>` (K8-4). */
    BLOCKQUOTE,

    /** `<pre>` (K8-4). */
    CODE_BLOCK,

    /** `<hr>` (K8-4). */
    HORIZONTAL_RULE,

    /** A `text-align` on a paragraph or heading, in any form (K8-5). */
    TEXT_ALIGN,

    /**
     * An item with more than its one paragraph (K8-5), or one that does not start with a
     * paragraph, which the web editor never writes.
     */
    LIST_ITEM_CONTENT,

    // The web editor does not write these; only an import can store them.

    /** `<h4>` to `<h6>`. */
    HEADING_LEVEL,

    /** `<ul></ul>` or `<ol></ol>`. */
    EMPTY_LIST,

    /** A list more than [MAX_LIST_DEPTH] levels deep. */
    LIST_DEPTH,

    /** An element outside the schema: `div`, `span`, an unknown tag. */
    OTHER_ELEMENT,

    /** An attribute on an element the editor writes without one. */
    ATTRIBUTE,

    /** Text or inline content outside any block. */
    LOOSE_CONTENT,

    /** A tab or line break in text, which ProseMirror would collapse, or U+2028 or U+2029. */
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

    private fun editable(parsed: NoteDocument) = EditableDocument(parsed.blocks.map(::block))

    private fun block(block: NoteBlock): EditableBlock = when (block) {
        is Paragraph -> EditableBlock.Paragraph(textBlock(block.attributes, block.content))
        is Heading -> {
            val level = HeadingLevel.of(block.level) ?: refuse(ReadOnlyReason.HEADING_LEVEL)
            EditableBlock.Heading(level, textBlock(block.attributes, block.content))
        }
        is BulletList -> list(ListKind.BULLET, block.attributes, block.items, depth = 1)
        is OrderedList -> list(ListKind.ORDERED, block.attributes, block.items, depth = 1)
        is TaskList -> refuse(ReadOnlyReason.TASK_LIST)
        is Blockquote -> refuse(ReadOnlyReason.BLOCKQUOTE)
        is CodeBlock -> refuse(ReadOnlyReason.CODE_BLOCK)
        is HorizontalRule -> refuse(ReadOnlyReason.HORIZONTAL_RULE)
        is Container -> refuse(ReadOnlyReason.OTHER_ELEMENT)
        is LooseInline -> refuse(ReadOnlyReason.LOOSE_CONTENT)
    }

    private fun list(kind: ListKind, attributes: List<HtmlAttribute>, items: List<ListItem>, depth: Int): EditableBlock.ItemList {
        if (depth > MAX_LIST_DEPTH) refuse(ReadOnlyReason.LIST_DEPTH)
        refuseAny(attributes)
        if (items.isEmpty()) refuse(ReadOnlyReason.EMPTY_LIST)
        return EditableBlock.ItemList(kind, items.map { item(it, depth) })
    }

    private fun item(item: ListItem, depth: Int): EditableListItem {
        refuseAny(item.attributes)
        val paragraph = item.blocks.firstOrNull() as? Paragraph ?: refuse(ReadOnlyReason.LIST_ITEM_CONTENT)
        val content = textBlock(paragraph.attributes, paragraph.content)
        val lists = item.blocks.drop(1).map {
            when (it) {
                is BulletList -> list(ListKind.BULLET, it.attributes, it.items, depth + 1)
                is OrderedList -> list(ListKind.ORDERED, it.attributes, it.items, depth + 1)
                is TaskList -> refuse(ReadOnlyReason.TASK_LIST)
                else -> refuse(ReadOnlyReason.LIST_ITEM_CONTENT)
            }
        }
        return EditableListItem(content, lists)
    }

    /** A paragraph's or heading's content. */
    private fun textBlock(attributes: List<HtmlAttribute>, content: List<NoteInline>): List<EditableInline> {
        if (attributes.valueOf("style")?.contains("text-align", ignoreCase = true) == true) refuse(ReadOnlyReason.TEXT_ALIGN)
        refuseAny(attributes)
        return buildList { flatten(content, emptySet()) }.normalized()
    }

    private fun MutableList<EditableInline>.flatten(content: List<NoteInline>, marks: Set<EditableMark>) {
        for (node in content) {
            when (node) {
                is NoteInline.Text -> {
                    if (node.text.any(Char::isLineStructure)) refuse(ReadOnlyReason.WHITESPACE)
                    add(EditableInline.Text(node.text, marks))
                }
                is NoteInline.HardBreak -> {
                    refuseAny(node.attributes)
                    add(EditableInline.HardBreak(marks))
                }
                is NoteInline.Element -> {
                    val added = mark(node.mark.kind)
                    refuseAny(node.mark.attributes)
                    flatten(node.content, marks + added)
                }
            }
        }
    }

    /** `<b>` and `<i>` map to bold and italic here; the compare refuses them, since the serializer writes `<strong>` and `<em>`. */
    private fun mark(kind: InlineMark.Kind): EditableMark = when (kind) {
        InlineMark.Kind.BOLD -> EditableMark.BOLD
        InlineMark.Kind.ITALIC -> EditableMark.ITALIC
        InlineMark.Kind.UNDERLINE, InlineMark.Kind.STRIKE, InlineMark.Kind.CODE, InlineMark.Kind.HIGHLIGHT -> refuse(ReadOnlyReason.MARK)
        InlineMark.Kind.LINK -> refuse(ReadOnlyReason.LINK)
        InlineMark.Kind.OTHER -> refuse(ReadOnlyReason.OTHER_ELEMENT)
    }
}
