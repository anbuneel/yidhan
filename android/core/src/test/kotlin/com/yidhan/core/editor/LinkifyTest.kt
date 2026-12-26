package com.yidhan.core.editor

import com.yidhan.core.crypto.Fixtures
import com.yidhan.core.crypto.list
import com.yidhan.core.crypto.text
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonPrimitive

/** Replays `linkify-vectors.json`: what linkifyjs, the web's autolinker, returns. */
class LinkifyTest {
    private val vectors = Fixtures.read(File("../../tests/contract-fixtures/linkify-vectors.json"))

    private fun match(json: JsonObject) = Linkify.Match(
        Linkify.Kind.valueOf(json.text("type").uppercase()), json.text("value"), json.text("href"),
        json.getValue("start").jsonPrimitive.int, json.getValue("end").jsonPrimitive.int,
    )

    @Test
    fun `text is cut where linkify cuts it`() {
        val cases = vectors.list("tokenize")
        assertTrue(cases.size > 600)
        for (case in cases) assertEquals(case.list("tokens").map(::match), Linkify.tokenize(case.text("input")), case.text("input"))
    }

    /** Also that no address is lost to the quick look for a dot, a colon or an `@`. */
    @Test
    fun `the same links are found`() {
        for (case in vectors.list("find")) assertEquals(case.list("links").map(::match), Linkify.find(case.text("input")), case.text("input"))
    }

    @Test
    fun `the top-level domains are linkify's`() {
        fun names(key: String) = vectors.getValue(key).jsonArray.map { it.jsonPrimitive.content }
        assertEquals(names("tlds"), Linkify.decode(Linkify.TLDS))
        assertEquals(names("utlds"), Linkify.decode(Linkify.UTLDS))
    }

    @Test
    fun `a very long word is read in a moment`() {
        val start = System.nanoTime()
        Linkify.tokenize("a.".repeat(50_000))
        Linkify.tokenize("a@".repeat(50_000))
        assertTrue(System.nanoTime() - start < 10_000_000_000)
    }
}
