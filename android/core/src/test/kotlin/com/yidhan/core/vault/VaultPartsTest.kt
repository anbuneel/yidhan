package com.yidhan.core.vault

import com.yidhan.core.crypto.hex
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.serialization.json.Json

/** The small parts the procedures are built from. */
class VaultPartsTest {
    @Test
    fun `numbers and truthiness read as in JavaScript`() {
        fun read(text: String) = Json.parseToJsonElement(text)
        // 1.0 and 1e0 are 1 there. The vector files cannot hold either: JSON.stringify writes 1.
        for ((text, value) in listOf("1" to 1, "1.0" to 1, "1e0" to 1, "7" to 7, "2147483647" to Int.MAX_VALUE)) {
            assertEquals(value, read(text).positiveInteger, text)
        }
        for (text in listOf("0", "-1", "1.5", "2147483648", "1e300", "\"1\"", "true", "null", "[1]", "{}")) {
            assertNull(read(text).positiveInteger, text)
        }
        assertNull(null.positiveInteger)
        for (text in listOf("null", "false", "0", "0.0", "-0", "\"\"")) assertFalse(read(text).isTruthy, text)
        for (text in listOf("true", "1", "-1", "0.5", "\"0\"", "\"false\"", "\" \"", "[]", "{}")) assertTrue(read(text).isTruthy, text)
    }

    @Test
    fun `timestamps print as toISOString does`() {
        assertEquals("1970-01-01T00:00:00.000Z", fixedClock("1970-01-01T00:00:00Z").isoNow())
        assertEquals("2026-03-04T05:06:07.089Z", fixedClock("2026-03-04T05:06:07.089Z").isoNow())
        // Whole milliseconds, never rounded up.
        assertEquals("2026-12-31T23:59:59.999Z", fixedClock("2026-12-31T23:59:59.999999Z").isoNow())
    }

    @Test
    fun `generated recovery keys are fresh, read back and wipe`() {
        val keys = List(50) { RecoveryKey.generate(VaultRandom.SYSTEM) }
        for (key in keys) {
            val bytes = key.withBytes { it.hex() }
            assertEquals(bytes, RecoveryKey.parse(key.text)?.withBytes { it.hex() })
            assertEquals(bytes, RecoveryKey.parse(key.text.lowercase().replace("-", " "))?.withBytes { it.hex() })
            assertTrue(RecoveryKey.textsMatch(key.text, key.text.lowercase()))
        }
        assertEquals(50, keys.map { it.text }.toSet().size)
        assertFalse(RecoveryKey.textsMatch(keys[0].text, keys[1].text))
        assertFalse(RecoveryKey.textsMatch(keys[0].text, "not a key"))
        assertFalse(RecoveryKey.textsMatch("not a key", "not a key"))
        for (size in listOf(31, 33)) assertFailsWith<IllegalArgumentException> { RecoveryKey.owning(ByteArray(size)) }

        keys[0].wipe()
        assertEquals("", keys[0].text)
    }
}
