package com.yidhan.app

import java.io.File
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals

/** `res/font` holds copies of the iPhone's note fonts, and their licences ship in the APK. */
class NoteFontsTest {
    private val ios = File("../../ios/Yidhan/Fonts")

    private fun resourceName(file: File) = file.name.replace(Regex("([a-z])([A-Z])"), "$1_$2").replace('-', '_').lowercase()

    @Test
    fun `the fonts match the iPhone's`() {
        val sources = ios.listFiles { file -> file.name.startsWith("Piazzolla-") || file.name.startsWith("CourierPrime-") }.orEmpty()
        val fonts = File("src/main/res/font")
        assertEquals(8, sources.size)
        assertEquals(sources.map(::resourceName).toSet(), fonts.list().orEmpty().toSet())
        for (source in sources) assertContentEquals(source.readBytes(), File(fonts, resourceName(source)).readBytes(), source.name)
    }

    @Test
    fun `the licences are in the app`() {
        for (name in listOf("piazzolla-OFL.txt", "courier-prime-OFL.txt")) {
            assertEquals(File(ios, name).readText(), File("src/main/assets/licenses", name).readText(), name)
        }
    }
}
