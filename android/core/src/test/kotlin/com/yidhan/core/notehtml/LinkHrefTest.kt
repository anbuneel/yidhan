package com.yidhan.core.notehtml

import kotlin.test.Test
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

// The addresses that must not be stored come first. Every input is synthetic.
class LinkHrefTest {
    @Test
    fun `an address the web would drop is refused`() {
        for (href in listOf(
            "", "javascript:alert(1)", "JavaScript:alert(1)", "java script:alert(1)", "java\u00A0script:alert(1)", "vbscript:x", "data:text/html,x",
            "file:///etc/passwd", "intent://a.example", "content://x", "blob:x", "about:blank", "a.b:c", "x-y:z",
            // Tiptap has no `matrix`, and DOMPurify no scheme with a digit.
            "matrix:r/x",
        )) assertFalse(LinkHref.isKeptByWeb(href), href)
    }

    @Test
    fun `an address the web would change is refused`() {
        for (href in listOf(
            " https://a.example", "https://a.example ", "https://a.example\u00A0", "\uFEFFhttps://a.example", "https://a.example\u2028",
            "https://a.example/<b>", "https://a.example/>", "https://a.example/\nb", "https://a.example/\tb", "https://a.example/\u0000", "https://a.example/\u007F",
        )) assertFalse(LinkHref.isKeptByWeb(href), href)
    }

    @Test
    fun `an address both keep may be stored, and does not open for that`() {
        for (href in listOf("https://a.example", "HTTP://A.example/x?y=1&z=\"2\"#w", "mailto:a@b.example", "tel:+15551234", "https://a.example/a b")) assertTrue(LinkHref.isKeptByWeb(href), href)
        for (href in listOf("ftp://a.example", "sms:1", "callto:x", "cid:x", "xmpp:x", "/notes", "#top", "?q", "notes", "a.example/x", "//a.example", "a1:b", "http\u017F:x", "HTTPS://a.example")) {
            assertTrue(LinkHref.isKeptByWeb(href), href)
            assertNull(LinkPolicy.openable(href), href)
        }
    }
}
