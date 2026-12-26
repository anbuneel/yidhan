package com.yidhan.core.crypto

import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/** A note's decrypted text. */
data class NoteText(val title: String, val content: String) {
    /** Never prints the note. */
    override fun toString() = "NoteText"
}

/**
 * The JSON a note travels in: `{"title":…,"content":…}`.
 *
 * The content hash is an HMAC over the exact bytes of the web's
 * `JSON.stringify({ title, content })`, so those bytes are written by hand here. A JSON
 * library may order or escape them differently in its next version.
 */
internal object NoteJson {
    fun encode(title: String, content: String): ByteArray {
        val out = StringBuilder(title.length + content.length + 32)
        out.append("{\"title\":")
        appendQuoted(title, out)
        out.append(",\"content\":")
        appendQuoted(content, out)
        out.append('}')
        // No unpaired surrogate is left in the text, so this encoder replaces nothing.
        return out.toString().encodeToByteArray()
    }

    /**
     * ECMAScript's `QuoteJSONString`: `\"`, `\\`, `\b`, `\t`, `\n`, `\f`, `\r`, any other
     * character below U+0020 and any unpaired surrogate as lowercase `\uxxxx`, and everything
     * else as itself. `/`, U+007F, U+2028 and U+2029 are not escaped.
     */
    fun appendQuoted(text: String, out: StringBuilder) {
        out.append('"')
        for ((index, char) in text.withIndex()) {
            when {
                char == '"' -> out.append("\\\"")
                char == '\\' -> out.append("\\\\")
                char == '\b' -> out.append("\\b")
                char == '\t' -> out.append("\\t")
                char == '\n' -> out.append("\\n")
                char == '\u000C' -> out.append("\\f")
                char == '\r' -> out.append("\\r")
                char < ' ' || text.isUnpairedSurrogateAt(index) -> {
                    out.append("\\u")
                    for (shift in 12 downTo 0 step 4) out.append("0123456789abcdef"[(char.code shr shift) and 0xF])
                }
                else -> out.append(char)
            }
        }
        out.append('"')
    }

    /**
     * Reads a decrypted blob. Null unless it is UTF-8 and a JSON object whose `title` and
     * `content` are both strings.
     *
     * Also null when either holds an unpaired surrogate (`\udxxx`). A Kotlin string can hold
     * one, but the contract says such a note is locked: shown as a locked card and never
     * saved over.
     */
    fun decode(bytes: ByteArray): NoteText? {
        val root = parseUtf8Json(bytes) as? JsonObject ?: return null
        val title = root["title"].asText() ?: return null
        val content = root["content"].asText() ?: return null
        return NoteText(title, content)
    }

    /** A JSON string without half an emoji in it. Null for anything else. */
    fun JsonElement?.asText(): String? =
        (this as? JsonPrimitive)?.takeIf { it.isString }?.content?.takeUnless { it.hasUnpairedSurrogate() }
}

/** Reads UTF-8 JSON text. Null when it is not UTF-8, not JSON, or nested too deep to read. */
internal fun parseUtf8Json(bytes: ByteArray): JsonElement? = try {
    // A new decoder reports bad bytes. String(bytes) would replace them. The web drops a byte
    // order mark too.
    Json.parseToJsonElement(Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(bytes)).toString().removePrefix("\uFEFF"))
} catch (_: CharacterCodingException) {
    null
} catch (_: SerializationException) {
    null
} catch (_: StackOverflowError) {
    // The parser calls itself for each `[`, and a backup file can come from anywhere.
    null
}

internal fun String.isUnpairedSurrogateAt(index: Int): Boolean {
    val char = this[index]
    return when {
        char.isHighSurrogate() -> index + 1 >= length || !this[index + 1].isLowSurrogate()
        char.isLowSurrogate() -> index == 0 || !this[index - 1].isHighSurrogate()
        else -> false
    }
}

internal fun String.hasUnpairedSurrogate(): Boolean = indices.any { isUnpairedSurrogateAt(it) }
