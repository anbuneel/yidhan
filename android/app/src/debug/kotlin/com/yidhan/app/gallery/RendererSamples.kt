package com.yidhan.app.gallery

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import com.yidhan.app.renderer.NoteDocumentView
import com.yidhan.app.theme.Theme
import com.yidhan.core.notehtml.NoteHtmlParser

/** Stored-form HTML for one block of the renderer. All of it is made up. */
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
)

@Composable
fun RendererSampleScreen(sample: RendererSample) {
    NoteDocumentView(
        document = remember(sample) { NoteHtmlParser.parse(sample.html) },
        modifier = Modifier.fillMaxSize().background(Theme.colors.cardBg),
    )
}
