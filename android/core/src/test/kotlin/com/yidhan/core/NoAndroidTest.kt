package com.yidhan.core

import kotlin.test.Test
import kotlin.test.assertFailsWith

/** core must run on a plain JVM. An Android class on its classpath means it no longer does. */
class NoAndroidTest {
    @Test
    fun `core cannot see Android`() {
        for (name in listOf("android.content.Context", "android.util.Base64", "androidx.annotation.Keep")) {
            assertFailsWith<ClassNotFoundException>(name) { Class.forName(name) }
        }
    }
}
