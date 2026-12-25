package com.yidhan.core.crypto

import java.util.UUID

/**
 * A UUID as the contract writes it: lowercase, with hyphens.
 *
 * An uppercase id in an AAD makes ciphertext the web cannot open. `UUID.toString()` is
 * lowercase, but ids also arrive as text from the server, files and links, so every function
 * that builds an AAD takes this type and not a `String`.
 */
class LowercaseUuid private constructor(
    /** The 36 lowercase characters that go into an AAD. */
    val value: String,
) {
    constructor(uuid: UUID) : this(uuid.toString())

    override fun equals(other: Any?) = other is LowercaseUuid && other.value == value

    override fun hashCode() = value.hashCode()

    override fun toString() = value

    companion object {
        // Not UUID.fromString: it accepts "1-1-1-1-1".
        private val PATTERN = Regex("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")

        /** Reads a UUID in any letter case. Null for anything else. */
        fun parse(text: String): LowercaseUuid? =
            if (PATTERN.matches(text)) LowercaseUuid(text.lowercase()) else null
    }
}
