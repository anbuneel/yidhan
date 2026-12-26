package com.yidhan.core.notehtml

// The typed model of a note's stored HTML: what `sanitizeHtml` in src/utils/sanitize.ts
// leaves after the web editor's `getHTML()`. The twin of the iPhone's NoteDocument.swift.
//
// The model keeps what the stored HTML carries: every element's tag, the attributes the web
// sanitizer allows (in document order), and text exactly as stored, with entities decoded
// once. Display rules such as whitespace collapsing are applied when reading (`InlineRun`),
// never by changing the model.

/** One attribute as stored. Only names in [NoteHtmlParser.allowedAttributes] reach the model. */
data class HtmlAttribute(val name: String, val value: String)

/** The value of the first attribute with this name, or null. */
fun List<HtmlAttribute>.valueOf(name: String): String? = firstOrNull { it.name == name }?.value

/** A whole note body. */
data class NoteDocument(val blocks: List<NoteBlock>)

/**
 * A block node. The cases follow the web editor's schema (`RichTextEditor.tsx`), plus
 * [Container] and [LooseInline] for HTML that schema would not produce but the sanitizer
 * lets through.
 */
sealed interface NoteBlock

/** `<p>`. Empty when the writer left a blank line. */
data class Paragraph(
    val attributes: List<HtmlAttribute> = emptyList(),
    val content: List<NoteInline>,
) : NoteBlock {
    val textAlign: NoteTextAlign? get() = NoteTextAlign.of(attributes.valueOf("style"), "p")
}

/**
 * `<h1>` to `<h6>`. The web editor is configured for levels 1 to 3; the sanitizer lets 4 to
 * 6 through, so the parser keeps the [level] it finds.
 */
data class Heading(
    val level: Int,
    val attributes: List<HtmlAttribute> = emptyList(),
    val content: List<NoteInline>,
) : NoteBlock {
    val textAlign: NoteTextAlign? get() = NoteTextAlign.of(attributes.valueOf("style"), "h$level")
}

/** `<blockquote>`, holding blocks. */
data class Blockquote(
    val attributes: List<HtmlAttribute> = emptyList(),
    val blocks: List<NoteBlock>,
) : NoteBlock {
    /**
     * Kept because the sanitizer keeps it. The web editor's TextAlign extension covers
     * headings and paragraphs only, so no client applies it.
     */
    val textAlign: NoteTextAlign? get() = NoteTextAlign.of(attributes.valueOf("style"), "blockquote")
}

/** `<pre><code>`. */
data class CodeBlock(
    /** Attributes on `<pre>`. */
    val preAttributes: List<HtmlAttribute> = emptyList(),
    /** Attributes on the inner `<code>`, or null when the `<pre>` had no `<code>`. */
    val codeAttributes: List<HtmlAttribute>? = emptyList(),
    /** The code exactly as stored, entities decoded once, whitespace and newlines kept. */
    val text: String,
) : NoteBlock

/** `<hr>`. */
data class HorizontalRule(val attributes: List<HtmlAttribute> = emptyList()) : NoteBlock

/** `<ul>`. */
data class BulletList(
    val attributes: List<HtmlAttribute> = emptyList(),
    val items: List<ListItem>,
) : NoteBlock

/** `<ol>`. */
data class OrderedList(
    val attributes: List<HtmlAttribute> = emptyList(),
    val items: List<ListItem>,
) : NoteBlock

/** `<ul data-type="taskList">`. */
data class TaskList(
    val attributes: List<HtmlAttribute> = emptyList(),
    val items: List<TaskItem>,
) : NoteBlock

/**
 * A block element outside the editor's schema, such as `<div>` or an unknown tag. Its
 * children are kept, so its text is never lost.
 */
data class Container(
    val tag: String,
    val attributes: List<HtmlAttribute> = emptyList(),
    val blocks: List<NoteBlock>,
) : NoteBlock

/**
 * Inline content that sits directly in a block container with no `<p>` around it. The web
 * editor would wrap it in a paragraph; the renderer draws it as one.
 */
data class LooseInline(val content: List<NoteInline>) : NoteBlock

/** `<li>`. Tiptap wraps every item's text in `<p>`, so this is usually one paragraph, and a nested list after it. */
data class ListItem(
    val attributes: List<HtmlAttribute> = emptyList(),
    val blocks: List<NoteBlock>,
)

/** `<li data-type="taskItem" data-checked="…"><label><input type="checkbox" …><span></span></label><div>…</div></li>`. */
data class TaskItem(
    /** Attributes on `<li>`, including `data-checked` and `data-type`. */
    val attributes: List<HtmlAttribute>,
    /** Attributes on the checkbox `<input>`, or null when there was none. */
    val checkboxAttributes: List<HtmlAttribute>?,
    /** The item's content, from its `<div>`. */
    val blocks: List<NoteBlock>,
) {
    /** Tiptap's rule (`TaskItem.parseHTML`): checked when `data-checked` is empty or "true". */
    val isChecked: Boolean get() = attributes.valueOf("data-checked").let { it == "" || it == "true" }
}

/**
 * Text alignment, as the web sanitizer allows it: `style="text-align: X;"` with X one of
 * four values, on `p`, `h1` to `h3` and `blockquote` only. Any other style is dropped.
 */
enum class NoteTextAlign {
    LEFT, RIGHT, CENTER, JUSTIFY;

    /** The `style` the web's editor writes for it. */
    val style: String get() = "text-align: ${name.lowercase()};"

    companion object {
        /** Tags whose `text-align` the sanitizer keeps (`ALLOWED_TEXT_ALIGN_TAGS`). */
        val allowedTags: Set<String> = setOf("p", "h1", "h2", "h3", "blockquote")

        // The sanitizer's own pattern, matched against the whole trimmed style.
        private val pattern = Regex("text-align\\s*:\\s*(left|right|center|justify)\\s*;?", RegexOption.IGNORE_CASE)

        /** The alignment a stored `style` value gives this tag, or null. */
        fun of(style: String?, tag: String): NoteTextAlign? {
            if (style == null || tag !in allowedTags) return null
            val match = pattern.matchEntire(style.trim()) ?: return null
            return valueOf(match.groupValues[1].uppercase())
        }
    }
}

/**
 * An inline node: text, a hard break, or an element wrapping inline content. Nesting is
 * kept as stored, so the order of nested marks survives for the serializer.
 */
sealed interface NoteInline {
    /** Text exactly as stored, entities decoded once. */
    data class Text(val text: String) : NoteInline

    /** `<br>`. */
    data class HardBreak(val attributes: List<HtmlAttribute> = emptyList()) : NoteInline

    /** An inline element and its content. */
    data class Element(val mark: InlineMark, val content: List<NoteInline>) : NoteInline
}

/** What an inline element means. */
data class InlineMark(
    val kind: Kind,
    /** The tag as stored, so `<b>` and `<strong>` stay apart. */
    val tag: String,
    val attributes: List<HtmlAttribute> = emptyList(),
) {
    enum class Kind {
        BOLD, ITALIC, UNDERLINE, STRIKE, CODE, HIGHLIGHT, LINK,

        /** `<span>`, `<label>` or an unknown inline tag: no meaning of its own; its content still shows. */
        OTHER,
    }
}
