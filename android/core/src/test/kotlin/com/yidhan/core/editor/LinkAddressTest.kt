package com.yidhan.core.editor

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.text
import com.yidhan.core.notehtml.LinkHref
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.serialization.json.contentOrNull
import kotlinx.serialization.json.jsonPrimitive

class LinkAddressTest {
    @Test
    fun `what the web's popover refuses is refused`() {
        for (input in listOf(
            "", " ", "example.com", "//example.com", "/notes", "#top", "javascript:alert(1)", "JAVASCRIPT:alert(1)", " java\nscript:alert(1)",
            "data:text/html,x", "vbscript:x", "file:///etc/passwd", "ftp://a.example", "intent://a.example#Intent;end", "content://x", "sms:1",
            "https://", "http://?q", "https://a b.example", "https://a.example:99999", "https://a.example:x", "https://1.2.3.4.5", "https://256.1.1.1",
            "https://user@", "https://a%zz.example",
        )) assertNull(LinkAddress.parse(input), input)
    }

    @Test
    fun `three addresses the web takes are refused here`() {
        for (input in listOf("https://m\u00FCnchen.example", "https://[::1]/", "mailto:/x")) assertNull(LinkAddress.parse(input), input)
    }

    /** `linkAddresses` in `web-note-html.json`: the web's answers. */
    @Test
    fun `an address is stored as the web stores it`() {
        val cases = Fixtures.read(File("../../tests/contract-fixtures/web-note-html.json")).list("linkAddresses")
        var stricter = 0
        for (case in cases) {
            val input = case.text("input")
            val web = case.getValue("address").jsonPrimitive.contentOrNull
            val here = LinkAddress.parse(input)
            if (here == null && web != null) {
                stricter++
                assertTrue(web.contains('[') || web.contains("xn--") || Regex("(mailto|tel):/.*").matches(web), "$input gives $web")
            } else {
                assertEquals(web, here, input)
            }
            // What the dialog stores must open for editing again.
            if (here != null) assertTrue(LinkHref.isKeptByWeb(here), here)
        }
        assertTrue(cases.size > 100 && stricter < 10, "$stricter of ${cases.size}")
    }
}
