package com.yidhan.app.renderer

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.UriHandler
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.click
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTouchInput
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.height
import com.yidhan.app.theme.LightColors
import com.yidhan.app.theme.Theme
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.notehtml.NoteHtmlParser
import kotlin.math.abs
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The renderer's marks, links and lists, laid out and drawn on the JVM. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class RendererInlineTest {
    @get:Rule
    val compose = createComposeRule()

    private val opened = mutableListOf<String>()

    private fun show(html: String, fontScale: Float = 1f, open: (String) -> Unit = { opened += it }) = compose.setContent {
        val handler = object : UriHandler {
            override fun openUri(uri: String) = open(uri)
        }
        CompositionLocalProvider(
            LocalUriHandler provides handler,
            LocalDensity provides Density(LocalDensity.current.density, fontScale),
        ) {
            YidhanTheme(dark = false) {
                NoteDocumentView(NoteHtmlParser.parse(html), Modifier.fillMaxSize().background(Theme.colors.cardBg))
            }
        }
    }

    // Links that must not open

    @Test
    fun `a refused link is plain text and a tap on it opens nothing`() {
        val refused = listOf(
            "javascript:alert(1)", " JavaScript:alert(1)", "java&#9;script:alert(1)", "data:text/html,x", "file:///etc/passwd",
            "sms:+15555550100", "yidhan://unlock", "intent://x#Intent;end", "content://contacts", "", "/notes/1", "//evil.example.com/x",
            "HTTPS://example.com", "&#1;https://example.com",
        )
        show(refused.mapIndexed { i, href -> "<p><a href=\"$href\">refused $i</a></p>" }.joinToString("") + "<p><a>no href</a></p>")
        for (words in refused.indices.map { "refused $it" } + "no href") {
            assertEquals(emptyList(), links(words), words)
            assertEquals(LightColors.textNote, spans(words).single().color, words)
            assertEquals(null, spans(words).single().textDecoration, words)
            tap(words, words)
        }
        assertEquals(emptyList(), opened)
    }

    @Test
    fun `a refused link inside an allowed one opens nothing`() {
        show("<p><a href=\"https://example.com/\">out <a href=\"javascript:x\">these inner words are refused</a></a></p>")
        val words = "out these inner words are refused"
        assertEquals(listOf(0 to 4), text(words).getLinkAnnotations(0, words.length).map { it.start to it.end })
        // Well away from "out": Compose widens a small link's touch area to 48dp.
        tap(words, "refused")
        assertEquals(emptyList(), opened)
    }

    @Test
    fun `words beside a link, code and typed addresses open nothing`() {
        show("<p>before <a href=\"https://example.com/\">link</a> after</p><p>https://typed.example/</p><pre><code>https://code.example/</code></pre>")
        tap("before link after", "before")
        tap("before link after", "after")
        tap("https://typed.example/", "typed")
        tap("https://code.example/", "code")
        assertEquals(emptyList(), opened)
    }

    @Test
    fun `the page's own handler refuses what the policy refuses`() {
        lateinit var handler: UriHandler
        compose.setContent {
            CompositionLocalProvider(LocalUriHandler provides object : UriHandler { override fun openUri(uri: String) { opened += uri } }) {
                YidhanTheme(dark = false) {
                    NoteDocumentView(NoteHtmlParser.parse("<p>a</p>"), header = { handler = LocalUriHandler.current })
                }
            }
        }
        compose.runOnIdle {
            handler.openUri("javascript:alert(1)")
            handler.openUri("intent://x#Intent;end")
            handler.openUri("https://example.com/")
        }
        assertEquals(listOf("https://example.com/"), opened)
    }

    @Test
    fun `a link no app can open does not crash`() {
        show("<p><a href=\"mailto:a@example.com\">write</a></p>") { opened += it; throw IllegalArgumentException("no app") }
        tap("write", "write")
        assertEquals(listOf("mailto:a@example.com"), opened)
    }

    // Links that open

    @Test
    fun `an allowed link opens its own target`() {
        show("<p>a <a href=\"https://example.com/a?b=c\">web</a> b <a href=\"tel:+15555550100\">call</a></p>")
        tap("a web b call", "web")
        tap("a web b call", "call")
        assertEquals(listOf("https://example.com/a?b=c", "tel:+15555550100"), opened)
    }

    @Test
    fun `a link with marks inside is one link`() {
        show("<p><a href=\"https://example.com/\">one <strong>two</strong> three</a> <a href=\"https://example.org/\">four</a></p>")
        val found = text("one two three four").getLinkAnnotations(0, 18)
        assertEquals(listOf(0 to 13, 14 to 18), found.map { it.start to it.end })
        assertEquals(listOf(LightColors.accentText), spans("one two three four").filter { it.textDecoration != null }.map { it.color }.distinct())
    }

    @Test
    fun `a link in a finished task opens`() {
        show("<ul data-type=\"taskList\">${task(true, "<p><a href=\"https://example.com/\">link</a></p>")}</ul>")
        tap("link", "link")
        assertEquals(listOf("https://example.com/"), opened)
    }

    // Marks

    @Test
    fun `each mark has its style and nothing else does`() {
        show("<p>a<strong>b</strong><em>i</em><u>u</u><s>s</s><mark>m</mark><code>c</code><blink>x</blink></p>")
        val plain = SpanStyle(color = LightColors.textNote)
        assertEquals(
            listOf(
                plain,
                plain.copy(fontWeight = FontWeight.SemiBold),
                plain.copy(fontStyle = FontStyle.Italic),
                plain.copy(textDecoration = TextDecoration.Underline),
                plain.copy(textDecoration = TextDecoration.LineThrough, color = LightColors.textNote.copy(alpha = 0.7f)),
                plain.copy(background = LightColors.accentGlow),
                plain.copy(fontFamily = ReadingFonts.mono, fontSize = 0.9.em, background = LightColors.bgSecondary),
                plain,
            ),
            spans("abiusmcx"),
        )
    }

    @Test
    fun `marks do not change the height of a line`() {
        show("<p>plain</p><p>a <strong>b</strong> <code>c</code> <mark>d</mark></p><h1>Title</h1><h1>T <code>c</code></h1>")
        assertEquals(bounds("plain").height, bounds("a b c d").height)
        assertEquals(bounds("Title").height, bounds("T c").height)
    }

    // Lists: where a marker or a state should not show

    @Test
    fun `an open task is not struck and its neighbour's state does not reach it`() {
        show("<ul data-type=\"taskList\">${task(true, "<p>done</p>")}${task(false, "<p>open</p>")}</ul><p>after</p>")
        assertEquals(TextDecoration.LineThrough, spans("done").single().textDecoration)
        assertEquals(null, spans("open").single().textDecoration)
        assertEquals(null, spans("after").single().textDecoration)
    }

    @Test
    fun `bullets are not read aloud, and a task box has no action`() {
        show("<ul><li><p>a</p></li></ul><ul data-type=\"taskList\">${task(true, "<p>b</p>")}${task(false, "<p>c</p>")}</ul>")
        compose.onAllNodesWithText("•", substring = true).assertCountEquals(0)
        compose.onAllNodes(SemanticsMatcher.keyIsDefined(SemanticsActions.OnClick)).assertCountEquals(0)
        val boxes = compose.onAllNodes(hasContentDescription("Task")).fetchSemanticsNodes()
        assertEquals(listOf("Checked", "Not checked"), boxes.map { it.config[SemanticsProperties.StateDescription] })
    }

    // Lists

    @Test
    fun `numbers count from one at every level and end at one edge`() {
        show("<ol>" + (1..11).joinToString("") { "<li><p>item $it</p></li>" } + "<li><p>last</p><ol><li><p>nested</p></li></ol></li></ol>")
        compose.onAllNodesWithText("1.").assertCountEquals(2)
        assertNear(bounds("9.").right.value, bounds("10.").right, "right edges")
        assertNear(bounds("item 9").left.value, bounds("item 10").left, "the text's edge")
        assertTrue(bounds("10.").right < bounds("item 10").left)
    }

    @Test
    fun `list spacing and indents are the web's`() {
        show("<ul><li><p>a</p></li><li><p>b</p><ul><li><p>c</p></li></ul></li><li><p>d</p></li></ul><p>e</p>")
        assertNear(17f * 4 / 19.2f, bounds("b").top - bounds("a").bottom, "items")
        assertNear(17f * 12 / 19.2f, bounds("c").top - bounds("b").bottom, "above a nested list")
        assertNear(17f * 12 / 19.2f, bounds("d").top - bounds("c").bottom, "below a nested list")
        assertNear(17f, bounds("e").top - bounds("d").bottom, "after the list")
        assertNear(17f * 20 / 19.2f, bounds("a").left - bounds("e").left, "indent")
        assertNear(17f * 20 / 19.2f, bounds("c").left - bounds("b").left, "nested indent")
    }

    @Test
    fun `a marker stands on the first line's baseline and adds no height`() {
        show("<ol><li><p>plain</p></li><li><h1>Title</h1></li></ol><p>text</p><h1>Alone</h1>")
        assertNear((bounds("plain").top + baseline("plain")).value, bounds("1.").top + baseline("1."), "beside text")
        assertNear((bounds("Title").top + baseline("Title")).value, bounds("2.").top + baseline("2."), "beside a heading")
        assertEquals(bounds("text").height, bounds("plain").height)
        assertEquals(bounds("Alone").height, bounds("Title").height)
    }

    @Test
    fun `an empty item keeps its number and its line`() {
        show("<ol><li><p>a</p></li><li></li><li><p>c</p></li></ol>")
        assertNear(17f * 1.65f + 2 * 17f * 4 / 19.2f, bounds("c").top - bounds("a").bottom, "the empty item")
        compose.onNodeWithText("2.").assertIsDisplayed()
    }

    @Test
    fun `everything in a finished task is struck, its nested items too`() {
        show(
            "<ul data-type=\"taskList\">" +
                task(true, "<p>a <u>b</u></p><pre><code>code</code></pre><ul data-type=\"taskList\">${task(false, "<p>nested</p>")}</ul>") + "</ul>",
        )
        val both = TextDecoration.combine(listOf(TextDecoration.Underline, TextDecoration.LineThrough))
        assertEquals(listOf(TextDecoration.LineThrough, both), spans("a b").map { it.textDecoration })
        assertEquals(TextDecoration.LineThrough, spans("nested").single().textDecoration)
        assertEquals(TextDecoration.LineThrough, layout("code").layoutInput.style.textDecoration)
    }

    @Test
    fun `very deep lists at a large text size keep a readable column`() {
        var html = "<p>deep words</p>"
        repeat(600) { html = if (it % 2 == 0) "<ul><li>$html</li></ul>" else "<ul data-type=\"taskList\">${task(false, html)}</ul>" }
        show(html, fontScale = 2f)
        val words = bounds("deep words")
        assertTrue(words.right - words.left >= Dp(95f), "only ${words.right - words.left} wide")
        assertTrue(words.right.value <= 381f, "runs off the page")
    }

    private fun task(checked: Boolean, html: String) =
        "<li data-checked=\"$checked\" data-type=\"taskItem\"><label><input type=\"checkbox\"><span></span></label><div>$html</div></li>"

    private fun bounds(text: String) = compose.onNodeWithText(text).getUnclippedBoundsInRoot()

    private fun assertNear(expected: Float, actual: Dp, what: String) =
        assertTrue(abs(expected - actual.value) < 1f, "$what: expected about $expected dp, got ${actual.value}")

    private fun text(words: String): AnnotatedString =
        compose.onNodeWithText(words).fetchSemanticsNode().config[SemanticsProperties.Text].single()

    private fun spans(words: String) = text(words).spanStyles.map { it.item }

    private fun links(words: String) = text(words).getLinkAnnotations(0, words.length).map { (it.item as LinkAnnotation.Url).url }

    /** Touches the middle of [part] inside the text [words]. */
    private fun tap(words: String, part: String) {
        val box = layout(words).getBoundingBox(words.indexOf(part) + part.length / 2)
        compose.onNodeWithText(words).performTouchInput { click(box.center) }
        compose.waitForIdle()
    }

    private fun baseline(text: String): Dp = with(compose.density) { layout(text).firstBaseline.toDp() }

    private fun layout(text: String): TextLayoutResult {
        val results = mutableListOf<TextLayoutResult>()
        compose.onNodeWithText(text).performSemanticsAction(SemanticsActions.GetTextLayoutResult) { action -> check(action(results)) }
        return results.single()
    }
}
