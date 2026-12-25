package com.yidhan.app.gallery

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import com.yidhan.app.renderer.NoteDocumentView
import com.yidhan.app.theme.Theme
import com.yidhan.core.notehtml.NoteHtmlParser

/** Stored-form HTML for one block or mark of the renderer. All of it is made up. */
class RendererSample(val name: String, val html: String)

val rendererSamples: List<RendererSample> = listOf(
    RendererSample(
        "paragraph",
        "<p>A first paragraph of plain text that runs long enough to wrap onto a second line on a phone.</p>" +
            "<p>A second paragraph.<br>A line after a hard break.</p><p></p><p>After an empty paragraph.</p>",
    ),
    RendererSample(
        "headings",
        "<h1>Heading one, long enough to wrap onto a second line</h1><p>Text under heading one.</p>" +
            "<h2>Heading two</h2><p>Text under heading two.</p><h3>Heading three</h3><p>Text under heading three.</p>" +
            "<h4>Heading four reads as a paragraph</h4>",
    ),
    RendererSample(
        "alignment",
        "<p style=\"text-align: left;\">Left aligned.</p><p style=\"text-align: center;\">Centred.</p>" +
            "<p style=\"text-align: right;\">Right aligned.</p>" +
            "<p style=\"text-align: justify;\">Justified text runs long enough to wrap across more than one line on a phone, so both edges line up.</p>" +
            "<h2 style=\"text-align: center;\">Centred heading</h2>",
    ),
    RendererSample(
        "blockquote",
        "<p>Before the quote.</p><blockquote><p>A quoted paragraph that runs long enough to wrap onto a second line.</p>" +
            "<p>A second quoted paragraph.</p></blockquote><p>After the quote.</p>",
    ),
    RendererSample(
        "code block",
        "<p>Before the code.</p><pre><code>function greet(name) {\n\treturn `&lt;p&gt;\${name}&lt;/p&gt;`;\n}\n\n" +
            "    a long line that does not wrap and scrolls sideways instead</code></pre><p>After the code.</p>",
    ),
    RendererSample("horizontal rule", "<p>Above the rule.</p><hr><p>Below the rule.</p>"),
    RendererSample(
        "unknown HTML",
        "<p>Before.</p><script>alert('ran')</script><section><p>Inside a section.</p></section>" +
            "Loose text.<p>&lt;b&gt;typed, not bold&lt;/b&gt;</p>",
    ),
    mark("bold", "strong"),
    mark("italic", "em"),
    mark("underline", "u"),
    mark("strike", "s"),
    mark("highlight", "mark"),
    mark("inline code", "code"),
    RendererSample(
        "link",
        "<p>Read <a href=\"https://example.com/\">a web page, by a link long enough to wrap onto a second line</a>, " +
            "<a href=\"mailto:someone@example.com\">write</a> or <a href=\"tel:+15555550100\">call</a>.</p>" +
            "<p>These open nothing: <a href=\"javascript:alert(1)\">a script</a>, <a href=\"/notes/1\">a relative link</a>, " +
            "<a href=\"intent://x#Intent;end\">another app</a>.</p>",
    ),
    RendererSample(
        "marks together",
        "<p><strong><em>Bold italic</em></strong>, <u><s>underlined and struck</s></u>, <mark><strong>bold highlight</strong></mark>, " +
            "<a href=\"https://example.com/\">a <strong>link</strong> with <code>code</code></a>, <s><a href=\"https://example.com/\">a struck link</a></s>.</p>" +
            "<h2>A heading with <em>italic</em> and <code>code</code></h2>" +
            "<blockquote><p>A quote with <strong>bold</strong>, <mark>highlight</mark> and <code>code</code>.</p></blockquote>",
    ),
    RendererSample(
        "bullet list",
        "<p>Before the list.</p><ul><li><p>A first item that runs long enough to wrap onto a second line.</p></li>" +
            "<li><p>Second</p><ul><li><p>Nested</p><ul><li><p>Nested again</p></li></ul></li></ul></li><li><p>Third</p></li></ul><p>After the list.</p>",
    ),
    RendererSample(
        "numbered list",
        "<ol>" + (1..10).joinToString("") { "<li><p>Item $it</p></li>" } +
            "<li><p>An item with a list</p><ol><li><p>Counts from one</p></li><li><p>Again</p></li></ol></li></ol>",
    ),
    RendererSample(
        "task list",
        "<ul data-type=\"taskList\">" + task(false, "<p>An open task that runs long enough to wrap onto a second line</p>") +
            task(true, "<p>A finished task with <strong>bold</strong> and <a href=\"https://example.com/\">a link</a></p>") +
            task(false, "<p>With tasks inside</p><ul data-type=\"taskList\">" + task(true, "<p>Done</p>") + task(false, "<p>Open</p>") + "</ul>") + "</ul>",
    ),
    RendererSample(
        "blocks in lists",
        "<ul><li><h2>A heading</h2><p>and its text</p></li><li><pre><code>code()</code></pre></li><li><blockquote><p>A quote</p></blockquote></li>" +
            "<li></li><li><p>After an empty item</p></li></ul><blockquote><ol><li><p>A list in a quote</p></li></ol></blockquote>",
    ),
)

private fun mark(name: String, tag: String) = RendererSample(
    name,
    "<p>Plain words, <$tag>words marked $name that run on to a second line</$tag>, and plain words after.</p>" +
        "<h2>A heading with <$tag>$name</$tag></h2><blockquote><p>A quote with <$tag>$name</$tag>.</p></blockquote>",
)

private fun task(checked: Boolean, html: String) =
    "<li data-checked=\"$checked\" data-type=\"taskItem\"><label><input type=\"checkbox\"><span></span></label><div>$html</div></li>"

@Composable
fun RendererSampleScreen(sample: RendererSample) {
    NoteDocumentView(
        document = remember(sample) { NoteHtmlParser.parse(sample.html) },
        modifier = Modifier.fillMaxSize().background(Theme.colors.cardBg),
    )
}
