package com.yidhan.core.notehtml

import com.yidhan.core.notehtml.InlineMark.Kind
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class LinkPolicyTest {
    // Where a link must not open comes first. The vectors are the iPhone's (LinkPolicyTests.swift).
    @Test
    fun `refused targets`() {
        val refused = listOf(
            "javascript:alert(1)",
            " JavaScript:alert(1)",
            "JAVASCRIPT:alert(1)",
            "java\tscript:alert(1)",
            "java\nscript:alert(1)",
            "javascript&colon;alert(1)",
            "data:text/html,<script>alert(1)</script>",
            "data:text/html;base64,PHNjcmlwdD5hbGVydCgxKTwvc2NyaXB0Pg==",
            "vbscript:msgbox(1)",
            "file:///etc/passwd",
            "file://localhost/etc/passwd",
            "tel:",
            "tel:+1 555 0100",
            "TEL:+15555550100",
            "sms:+15555550100",
            "facetime:someone@example.com",
            "yidhan://unlock",
            "shortcuts://run-shortcut?name=x",
            "itms-services://?action=download-manifest",
            "blob:https://example.com/uuid",
            "about:blank",
            "ftp://example.com/file",
            "",
            " ",
            "/notes/1",
            "notes/1",
            "#section",
            "?q=1",
            "//evil.example.com/path",
            "example.com",
            "www.example.com",
            "https:",
            "https://",
            "https:example.com",
            "https:/example.com",
            "http://",
            "mailto:",
            "HTTPS://example.com",
            "Http://example.com",
            "MAILTO:someone@example.com",
            " https://example.com",
            "https://example.com ",
            "\nhttps://example.com",
            "\u0000https://example.com",
            "\u007Fhttps://example.com",
            "\u0085https://example.com",
            "\uFEFFhttps://example.com",
            "\u2028https://example.com",
            "https://exa mple.com",
            "https://example.com/\tpath",
            "https\u0000://example.com",
            "\uFF48ttps://example.com", // fullwidth h
            "https\u200B://example.com", // zero-width space inside the scheme
            // Android's own: targets that start another app or read its files, and a web
            // address with no usable host.
            "intent://scan/#Intent;scheme=zxing;end",
            "android-app://com.example/https/example.com",
            "content://com.android.contacts/contacts",
            "market://details?id=com.example",
            "https:///path",
            "https://?q=1",
            "https://#x",
            "https://user@",
            "https://:443/",
            "https://example.com:port/",
            "https://[::1/",
            "https://good.example\\@evil.example/",
            "https://exa<mple.com/",
        )
        for (href in refused) assertNull(LinkPolicy.openable(href), "opened: $href")
        assertNull(LinkPolicy.openable(null))
    }

    @Test
    fun `allowed targets open as stored`() {
        val allowed = listOf(
            "https://example.com",
            "https://example.com/",
            "https://example.com/path?q=1&r=2#frag",
            "http://example.com",
            "https://user@example.com/",
            "https://example.com:8443/x",
            "https://xn--bcher-kva.example/",
            "https://example.com/caf%C3%A9",
            "mailto:someone@example.com",
            "mailto:someone@example.com?subject=Hi%20there",
            "tel:+15555550100",
            "tel:555-0100",
            // Web addresses java.net.URI would refuse or find no host in.
            "https://my_site.example.com/",
            "https://bücher.example/café",
            "https://example.com/a|b?c={d}&e=100%",
            "https://example.com?at=a@b:c",
            "http://192.0.2.1/",
            "http://[2001:db8::1]:8080/",
        )
        for (href in allowed) assertEquals(href, LinkPolicy.openable(href))
    }
}

class InlineStyleTest {
    private val safe = "https://example.com"

    private fun mark(kind: Kind, href: String? = null) =
        InlineMark(kind, "x", listOfNotNull(href?.let { HtmlAttribute("href", it) }))

    private fun style(vararg marks: InlineMark) = InlineStyle.of(marks.toList())

    @Test
    fun `a refused link is plain text`() {
        assertEquals(InlineStyle(), style(mark(Kind.LINK, "javascript:alert(1)")))
        assertEquals(InlineStyle(), style(mark(Kind.LINK)))
        assertEquals(InlineStyle(), style(mark(Kind.LINK, "")))
    }

    @Test
    fun `the innermost link decides`() {
        assertNull(style(mark(Kind.LINK, safe), mark(Kind.LINK, "javascript:x")).link)
        assertEquals(safe, style(mark(Kind.LINK, "javascript:x"), mark(Kind.LINK, safe)).link)
    }

    @Test
    fun `no marks and unknown marks are plain`() {
        assertEquals(InlineStyle(), style())
        assertEquals(InlineStyle(), style(mark(Kind.OTHER), mark(Kind.OTHER)))
    }

    @Test
    fun `nested marks combine`() {
        assertEquals(
            InlineStyle(isBold = true, isItalic = true, link = safe),
            style(mark(Kind.LINK, safe), mark(Kind.ITALIC), mark(Kind.BOLD)),
        )
        assertEquals(
            InlineStyle(isUnderlined = true, isStruck = true, isCode = true, background = InlineStyle.Background.CODE),
            style(mark(Kind.UNDERLINE), mark(Kind.STRIKE), mark(Kind.CODE)),
        )
    }

    @Test
    fun `the inner background wins`() {
        assertEquals(InlineStyle.Background.CODE, style(mark(Kind.HIGHLIGHT), mark(Kind.CODE)).background)
        assertEquals(InlineStyle.Background.HIGHLIGHT, style(mark(Kind.CODE), mark(Kind.HIGHLIGHT)).background)
    }

    @Test
    fun `runs of parsed HTML carry their style`() {
        val block = NoteHtmlParser.parse(
            "<p><a href=\"$safe\"><em><strong>all three</strong></em></a><mark></mark><a href=\"$safe\">   </a>x<blink>kept</blink></p>",
        ).blocks.single() as Paragraph
        val runs = InlineRun.runs(block.content)
        assertEquals(listOf("all three", " ", "x", "kept"), runs.map { it.text })
        assertEquals(InlineStyle(isBold = true, isItalic = true, link = safe), runs[0].style)
        assertEquals(InlineStyle(link = safe), runs[1].style)
        assertEquals(InlineStyle(), runs[3].style)
    }
}
