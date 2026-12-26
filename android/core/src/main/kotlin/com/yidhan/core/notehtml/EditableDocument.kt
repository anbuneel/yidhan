package com.yidhan.core.notehtml

// The part of the note schema the Android editor edits, as the plan's milestone K4 sets it:
// paragraphs (empty ones too), hard breaks, headings 1 to 3, bullet and numbered lists and
// checklists with one paragraph per item and lists nested in it, bold and italic. K8 widens it.
//
// This is a second model beside `NoteDocument`, not a change to it. `NoteDocument` keeps
// whatever stored HTML holds, so the reader can draw any note. This one holds only what the
// editor can write, shaped as ProseMirror holds it: a text block's content is a flat run of
// text and hard breaks, each with a set of marks. Tag spellings, attributes and the nesting
// of marks have no place here, so it cannot carry something the serializer cannot write in
// the web's stored form.
//
// `FidelityGate.check` builds it from stored HTML; `NoteHtmlSerializer` writes it back.

/** A note body the editor can edit. */
data class EditableDocument(val blocks: List<EditableBlock>)

sealed interface EditableBlock {
    /** `<p>`. Empty content is an empty paragraph. */
    data class Paragraph(val content: List<EditableInline>) : EditableBlock

    /** `<h1>` to `<h3>`. */
    data class Heading(val level: HeadingLevel, val content: List<EditableInline>) : EditableBlock

    /** `<ul>`, `<ol>` or `<ul data-type="taskList">`. A numbered list always counts from 1: the web sanitizer drops `start`. */
    data class ItemList(val kind: ListKind, val items: List<EditableListItem>) : EditableBlock
}

/** The heading levels the web editor is configured for (`RichTextEditor.tsx`). */
enum class HeadingLevel(val number: Int) {
    ONE(1), TWO(2), THREE(3);

    companion object {
        fun of(number: Int): HeadingLevel? = entries.firstOrNull { it.number == number }
    }
}

/** [TASK] is a checklist: Tiptap's `taskList`, whose items are another node than a bullet's or a number's and never mix with them. */
enum class ListKind { BULLET, ORDERED, TASK }

/**
 * `<li><p>…</p></li>`: Tiptap wraps every item's text in a paragraph. The [lists] nested in the item
 * come after it. [checked] is the tick of a checklist's item, and false in any other list.
 */
data class EditableListItem(
    val content: List<EditableInline>,
    val lists: List<EditableBlock.ItemList> = emptyList(),
    val checked: Boolean = false,
)

/** Lists nested deeper than this are not edited. The walks over them are recursive, and no one writes so deep. */
const val MAX_LIST_DEPTH = 50

/**
 * Text or a hard break, with its marks. Two neighbours with the same marks are one run to
 * ProseMirror; the serializer joins them, so building them apart is allowed.
 */
sealed interface EditableInline {
    val marks: Set<EditableMark>

    /**
     * Text as the writer typed it. A non-breaking space is U+00A0 here and `&nbsp;` in HTML.
     * Line breaks and tabs never come from the gate; a save turns any of them into spaces.
     */
    data class Text(val text: String, override val marks: Set<EditableMark> = emptySet()) : EditableInline

    /** `<br>`. A hard break inside bold text carries bold, as it does in ProseMirror. */
    data class HardBreak(override val marks: Set<EditableMark> = emptySet()) : EditableInline
}

/**
 * The marks of a run, in the schema's order, outermost first. They are held as a set, so the
 * order the writer applied them in cannot matter: the serializer writes them in this order.
 */
enum class EditableMark { BOLD, ITALIC }
