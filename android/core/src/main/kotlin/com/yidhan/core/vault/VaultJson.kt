package com.yidhan.core.vault

import com.yidhan.core.crypto.KeyCheckFormat
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

// Untyped JSON read as the web's JavaScript reads it.

/** The text of a JSON string. Null for anything else, a number included. */
internal val JsonElement?.stringValue: String?
    get() = (this as? JsonPrimitive)?.takeIf { it.isString }?.content

/** The number, or null for a string, a boolean and everything else. */
internal val JsonElement?.numberValue: Double?
    get() = (this as? JsonPrimitive)
        ?.takeIf { !it.isString && KeyCheckFormat.JSON_NUMBER.matches(it.content) }
        ?.content?.toDouble()

/**
 * The value as JavaScript's `Number.isInteger` and `>= 1` accept it: `1` and `1.0` are both 1.
 *
 * A number that does not fit an `Int` gives null too. These are counters that start at 1, so
 * none is that large; refusing it leaves the stored value alone.
 */
internal val JsonElement?.positiveInteger: Int?
    get() = numberValue?.takeIf { it >= 1.0 && it <= Int.MAX_VALUE.toDouble() && it % 1.0 == 0.0 }?.toInt()

/** JavaScript truthiness, for the web's `if (metadata.encryption_salt)` checks. */
internal val JsonElement?.isTruthy: Boolean
    get() = when (this) {
        null, JsonNull -> false
        is JsonObject, is JsonArray -> true
        is JsonPrimitive -> if (isString) content.isNotEmpty() else content != "false" && numberValue != 0.0
    }
