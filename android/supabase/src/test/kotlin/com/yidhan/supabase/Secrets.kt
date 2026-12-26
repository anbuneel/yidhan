package com.yidhan.supabase

import com.yidhan.core.crypto.unhex
import com.yidhan.core.vault.AccountVector
import java.util.Base64
import kotlinx.serialization.json.JsonObject

/** The passphrase and `K`, as text that a request or a file could hold. */
fun secretSpellings(account: AccountVector): List<String> {
    val key = unhex(account.masterKeyHex)
    return listOf(account.passphrase) + listOf(key, key.copyOf(32), key.copyOfRange(32, 64)).flatMap { bytes ->
        listOf(
            Base64.getEncoder().encodeToString(bytes).trimEnd('='),
            Base64.getUrlEncoder().withoutPadding().encodeToString(bytes),
            bytes.joinToString("") { "%02x".format(it) },
            String(bytes, Charsets.ISO_8859_1),
        )
    }
}

fun JsonObject.pick(vararg fields: String) = JsonObject(filterKeys { it in fields })
