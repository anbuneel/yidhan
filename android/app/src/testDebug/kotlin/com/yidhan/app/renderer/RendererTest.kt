package com.yidhan.app.renderer

import android.graphics.Bitmap
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.test.SemanticsMatcher
import androidx.compose.ui.test.assertCountEquals
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.getUnclippedBoundsInRoot
import androidx.compose.ui.test.junit4.v2.createComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.onRoot
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.text.TextLayoutResult
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.height
import com.yidhan.app.gallery.RendererSampleScreen
import com.yidhan.app.gallery.rendererSamples
import com.yidhan.app.theme.Theme
import com.yidhan.app.theme.YidhanTheme
import com.yidhan.core.notehtml.NoteHtmlParser
import java.io.File
import kotlin.math.abs
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/** The renderer's blocks, laid out and drawn on the JVM. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-xhdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class RendererTest {
    @get:Rule
    val compose = createComposeRule()

    private fun show(html: String) = compose.setContent {
        YidhanTheme(dark = false) {
            NoteDocumentView(NoteHtmlParser.parse(html), Modifier.fillMaxSize().background(Theme.colors.cardBg))
        }
    }

    private fun bounds(text: String) = compose.onNodeWithText(text).getUnclippedBoundsInRoot()

    private fun assertNear(expected: Float, actual: Dp, what: String) =
        assertTrue(abs(expected - actual.value) < 1f, "$what: expected about $expected dp, got ${actual.value}")

    private val headings = SemanticsMatcher.keyIsDefined(SemanticsProperties.Heading)

    // Where it should not fire

    @Test
    fun `script content is not drawn and escaped markup is text`() {
        show("<p>a</p><script>alert(1)</script><p>&lt;b&gt;b&lt;/b&gt;</p>")
        compose.onAllNodesWithText("alert", substring = true).assertCountEquals(0)
        compose.onNodeWithText("<b>b</b>").assertIsDisplayed()
        assertNear(17f, bounds("<b>b</b>").top - bounds("a").bottom, "the gap where the script was")
    }

    @Test
    fun `headings four to six are not headings`() {
        show("<h1>One</h1><h3>Three</h3><h4>Four</h4><h6>Six</h6><p>Text</p>")
        compose.onAllNodes(headings).assertCountEquals(2)
        assertEquals(bounds("Text").height, bounds("Four").height)
    }

    @Test
    fun `a style other than one text-align does not move the text`() {
        show("<p style=\"text-align: center; color: red;\">Text</p>")
        assertEquals(0f, layout("Text").getLineLeft(0))
    }

    @Test
    fun `an empty paragraph is a blank line that is not read aloud`() {
        show("<p>a</p><p></p><p>b</p>")
        val line = bounds("a").height
        assertNear(2 * 17f + line.value, bounds("b").top - bounds("a").bottom, "two margins and a line")
        compose.onAllNodesWithText(" ").assertCountEquals(0)
    }

    // Blocks

    @Test
    fun `top-level paragraphs are 1em apart and quoted ones sit together`() {
        show("<p>a</p><p>b</p><blockquote><p>c</p><p>d</p></blockquote>")
        assertNear(17f, bounds("b").top - bounds("a").bottom, "paragraphs")
        assertNear(17f * 28 / 19.2f, bounds("c").top - bounds("b").bottom, "above the quote")
        assertNear(0f, bounds("d").top - bounds("c").bottom, "quoted paragraphs")
        assertNear(24f, bounds("c").left - bounds("a").left, "the quote's indent")
    }

    @Test
    fun `every line has its line height`() {
        show("<p>a</p><p>one<br>two</p><p>ends<br></p><h1>Title</h1><h1>Two<br>lines</h1>")
        assertNear(17 * 1.65f, bounds("a").height, "one line")
        assertNear(17 * 1.65f * 2, bounds("one\ntwo").height, "two lines")
        assertNear(17 * 1.65f * 2, bounds("ends\n").height, "a break at the end opens a line")
        assertNear(32 * 1.21f, bounds("Title").height, "heading one")
        assertNear(32 * 1.21f * 2, bounds("Two\nlines").height, "heading one over two lines")
    }

    @Test
    fun `alignment is applied`() {
        show("<p style=\"text-align: right;\">Right</p><p style=\"text-align: center;\">Centre</p>")
        val right = layout("Right")
        assertEquals(right.size.width.toFloat(), right.getLineRight(0), 1f)
        val centre = layout("Centre")
        assertEquals(centre.size.width / 2f, (centre.getLineLeft(0) + centre.getLineRight(0)) / 2, 1f)
    }

    @Test
    fun `a long line of code does not wrap`() {
        val code = "word ".repeat(60).trim()
        show("<pre><code>$code</code></pre>")
        assertEquals(1, layout(code).lineCount)
    }

    @Test
    fun `tabs in code reach the next stop, 8 columns apart`() {
        assertEquals("        a\n1234567 b\n12345678        c", expandTabs("\ta\n1234567\tb\n12345678\tc"))
        assertEquals("no tabs\r\n", expandTabs("no tabs\r\n"))
    }

    @Test
    fun `very long code draws every line`() {
        val code = "line of code\n".repeat(20_000)
        show("<pre><code>$code</code></pre>")
        assertNear(20_001 * 25f, bounds(code).height, "20,000 lines and the empty last one")
    }

    @Test
    fun `a very long paragraph does not crash`() = show("<p>" + "word ".repeat(100_000) + "</p>")

    @Test
    fun `a very long line of code does not crash`() = show("<pre><code>" + "word ".repeat(100_000) + "</code></pre>")

    @Test
    fun `very deep quotes show their words and do not crash`() {
        show("<blockquote>".repeat(600) + "<p>deep</p>")
        compose.onNodeWithText("deep").assertIsDisplayed()
    }

    @Test
    fun `list items show their words`() {
        show("<ul><li><p>bullet</p></li></ul><ol><li><p>number</p></li></ol><ul data-type=\"taskList\"><li data-checked=\"true\"><div><p>task</p></div></li></ul>")
        for (words in listOf("bullet", "number", "task")) compose.onNodeWithText(words).assertIsDisplayed()
    }

    @Test
    fun `a note of 5000 blocks builds only what is on screen`() {
        show("<p>Paragraph</p>".repeat(5000))
        assertTrue(compose.onAllNodesWithText("Paragraph").fetchSemanticsNodes().size < 50)
    }

    /** One PNG per gallery sample and theme, in `app/build/outputs/renderer-gallery/`. */
    @Test
    @Config(sdk = [35])
    fun `every gallery sample draws in light and dark`() {
        val folder = File("build/outputs/renderer-gallery").apply { mkdirs() }
        var sample by mutableStateOf(rendererSamples.first())
        var dark by mutableStateOf(false)
        compose.setContent { YidhanTheme(dark) { RendererSampleScreen(sample) } }
        for (next in rendererSamples) for (theme in listOf(false, true)) {
            sample = next
            dark = theme
            compose.waitForIdle()
            val image = compose.onRoot().captureToImage().asAndroidBitmap()
            assertTrue(coloursIn(image) > 10, "${next.name} drew nothing")
            File(folder, "${next.name.replace(' ', '-')}-${if (theme) "dark" else "light"}.png").outputStream()
                .use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
        }
    }

    private fun coloursIn(image: Bitmap): Int {
        val pixels = IntArray(image.width * image.height)
        image.getPixels(pixels, 0, image.width, 0, 0, image.width, image.height)
        return pixels.toSet().size
    }

    private fun layout(text: String): TextLayoutResult {
        val results = mutableListOf<TextLayoutResult>()
        compose.onNodeWithText(text).performSemanticsAction(SemanticsActions.GetTextLayoutResult) { action -> check(action(results)) }
        return results.single()
    }
}
