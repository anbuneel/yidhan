package com.yidhan.app.crypto

import android.os.Build
import android.os.SystemClock
import android.util.Log
import androidx.test.platform.app.InstrumentationRegistry
import com.yidhan.core.crypto.Argon2Parameters
import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.KeyDerivation
import com.yidhan.core.crypto.PassphraseBytes
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive

/**
 * The phone's Argon2id against the web's vectors. Needs a device or an emulator, because the
 * library is native code; `core`'s tests check the same vectors on the JVM with another
 * library. Run it after any change to argon2kt: a wrong key here is an account nobody can
 * open.
 */
class NativeArgon2Test {
    private val vectors: JsonObject = InstrumentationRegistry.getInstrumentation().context.assets
        .open("web-vectors.json").use { Json.parseToJsonElement(it.reader().readText()) }.jsonObject

    private val engine = NativeArgon2()

    private fun JsonObject.text(name: String) = getValue(name).jsonPrimitive.content

    private fun hex(bytes: ByteArray) = bytes.joinToString("") { "%02x".format(it) }

    private fun derive(vector: JsonObject, salt: String, outputBytes: Int): String = hex(
        engine.derive(
            vector.text("passphrase").encodeToByteArray(),
            checkNotNull(Base64.decode(vector.text(salt))),
            Argon2Parameters.ACCOUNT,
            outputBytes,
        ),
    )

    @Test
    fun derivesTheWebsKeys() {
        val keys = vectors.getValue("keys").jsonObject
        val legacy = keys.getValue("legacy").jsonArray.map { it.jsonObject }
        val kek = keys.getValue("kek").jsonArray.map { it.jsonObject }
        assertTrue(legacy.size >= 7 && kek.size >= 3)
        for (vector in legacy) {
            assertEquals(vector.text("encryptionKeyHex") + vector.text("hashKeyHex"), derive(vector, "salt", 64), vector.text("name"))
        }
        for (vector in kek) assertEquals(vector.text("kekHex"), derive(vector, "kekSalt", 32), vector.text("name"))
    }

    /** One `UNLOCK-TIMING` line in Logcat, for the oldest phone the app supports. */
    @Test
    fun logsHowLongOneUnlockTakes() {
        val derivation = KeyDerivation(engine)
        val times = PassphraseBytes("fake timing passphrase 01").use { passphrase ->
            List(5) {
                val start = SystemClock.elapsedRealtime()
                derivation.keyEncryptionKey(passphrase, ByteArray(16)).wipe()
                SystemClock.elapsedRealtime() - start
            }
        }
        Log.i("UNLOCK-TIMING", "${Build.MODEL} api=${Build.VERSION.SDK_INT} abi=${Build.SUPPORTED_ABIS[0]} ms=$times")
    }
}
