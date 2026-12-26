package com.yidhan.core.crypto

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith

class Argon2SelfCheckTest {
    /** Counts its calls, and passes each answer through [change]. */
    private class Engine(var change: (ByteArray) -> ByteArray = { it }) : Argon2Engine {
        var calls = 0

        override fun derive(passphrase: ByteArray, salt: ByteArray, parameters: Argon2Parameters, outputBytes: Int): ByteArray {
            calls++
            return change(testEngine.derive(passphrase, salt, parameters, outputBytes))
        }
    }

    @Test
    fun `an engine one bit off, or that ignores a setting, is refused for good`() {
        val wrong = listOf<Pair<String, Argon2Engine>>(
            "one bit" to Engine { it.apply { set(63, (get(63).toInt() xor 1).toByte()) } },
            "short" to Engine { it.copyOf(32) },
            "zeros" to Engine { ByteArray(it.size) },
            "passes" to Argon2Engine { p, s, cost, n -> testEngine.derive(p, s, cost.copy(iterations = 2), n) },
            "memory" to Argon2Engine { p, s, cost, n -> testEngine.derive(p, s, cost.copy(memoryKiB = 512), n) },
        )
        for ((name, engine) in wrong) {
            val check = Argon2SelfCheck()
            assertFailsWith<IllegalStateException>(name) { check.require(engine) }
            // Not asked a second time, and a right answer later does not clear it.
            assertFailsWith<IllegalStateException>(name) { check.require(testEngine) }
        }
    }

    @Test
    fun `a right engine is asked once`() {
        val engine = Engine()
        val check = Argon2SelfCheck()
        repeat(3) { check.require(engine) }
        assertEquals(1, engine.calls)
    }

    @Test
    fun `an engine that throws is asked again`() {
        val engine = Engine { throw OutOfMemoryError("fake") }
        val check = Argon2SelfCheck()
        assertFailsWith<OutOfMemoryError> { check.require(engine) }
        engine.change = { it }
        check.require(engine)
        assertEquals(2, engine.calls)
    }
}
