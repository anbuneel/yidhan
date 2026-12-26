package com.yidhan.core.notehtml

// The part of the note schema the Android editor edits, as the plan's milestone K4 sets it:
// paragraphs (empty ones too), hard breaks, headings 1 to 3, bullet and numbered lists and
// checklists, quotes, code blocks, rules, alignment, the six marks, and links. K8 widened it to
// all that the web's editor writes.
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
    data class Paragraph(val content: List<EditableInline>, val align: NoteTextAlign? = null) : EditableBlock

    /** `<h1>` to `<h3>`. */
    data class Heading(val level: HeadingLevel, val content: List<EditableInline>, val align: NoteTextAlign? = null) : EditableBlock

    /** `<ul>`, `<ol>` or `<ul data-type="taskList">`. A numbered list always counts from 1: the web sanitizer drops `start`. */
    data class ItemList(val kind: ListKind, val items: List<EditableListItem>) : EditableBlock

    /** `<blockquote>`, holding any of these blocks, other quotes too. Never empty in stored HTML. */
    data class Quote(val blocks: List<EditableBlock>) : EditableBlock

    /** `<pre><code>`. A `\n` in [text] starts a new line. It has no marks and no links. */
    data class Code(val text: String) : EditableBlock

    /** `<hr>`. */
    data object Rule : EditableBlock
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
 * `<li><p>…</p>…</li>`: every item starts with a paragraph, whose text is [content] and whose alignment is
 * [align]. Any other [blocks] come after it: lists nested in the item, more paragraphs, quotes, code or
 * rules. [checked] is the tick of a checklist's item, and false in any other list.
 */
data class EditableListItem(
    val content: List<EditableInline>,
    val blocks: List<EditableBlock> = emptyList(),
    val checked: Boolean = false,
    val align: NoteTextAlign? = null,
)

/** Lists nested deeper than this are not edited. The walks over them are recursive, and no one writes so deep. */
const val MAX_LIST_DEPTH = 50

/** The same for quotes in quotes. */
const val MAX_QUOTE_DEPTH = 50

/**
 * Text or a hard break, with its marks. Two neighbours with the same marks are one run to
 * ProseMirror; the serializer joins them, so building them apart is allowed.
 */
sealed interface EditableInline {
    val marks: Set<EditableMark>

    /** The target of the link this is in, exactly as `href` holds it, or null. [LinkHref] says which there can be. */
    val link: String?

    /**
     * Text as the writer typed it. A non-breaking space is U+00A0 here and `&nbsp;` in HTML.
     * Line breaks and tabs never come from the gate; a save turns any of them into spaces.
     */
    data class Text(val text: String, override val marks: Set<EditableMark> = emptySet(), override val link: String? = null) : EditableInline

    /** `<br>`. A hard break inside bold text carries bold, as it does in ProseMirror. */
    data class HardBreak(override val marks: Set<EditableMark> = emptySet(), override val link: String? = null) : EditableInline
}

/**
 * The marks of a run, in the schema's order, outermost first. They are held as a set, so the
 * order the writer applied them in cannot matter: the serializer writes them in this order.
 * A link is outside all of them. It is no mark here, because it has a value ([EditableInline.link]).
 *
 * [CODE] excludes every other mark and a link, as Tiptap's Code mark does. [HIGHLIGHT] has no colour.
 */
enum class EditableMark { BOLD, CODE, ITALIC, STRIKE, UNDERLINE, HIGHLIGHT }
