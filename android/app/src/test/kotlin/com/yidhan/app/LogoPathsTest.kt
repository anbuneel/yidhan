package com.yidhan.app

import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals

/** The logo drawables are copies of the web's paths. Fails when the web's mark changes. */
class LogoPathsTest {
    private val fullMark =
        File("../../src/components/logoPaths.ts").readText().substringAfter("FULL_MARK = {").substringBefore("}")

    private fun web(part: String) = Regex("$part: '([^']+)'").find(fullMark)?.groupValues?.get(1)

    private fun drawable(part: String) =
        Regex("pathData=\"([^\"]+)\"").find(File("src/main/res/drawable/logo_$part.xml").readText())?.groupValues?.get(1)

    @Test
    fun `the drawables match FULL_MARK`() {
        assertEquals("22.25 24.25 86 86", web("viewBox"))
        assertEquals(web("sun") ?: error("no sun in logoPaths.ts"), drawable("sun"))
        assertEquals(web("leaf") ?: error("no leaf in logoPaths.ts"), drawable("leaf"))
    }
}
