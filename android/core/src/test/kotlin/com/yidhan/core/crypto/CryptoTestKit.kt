package com.yidhan.core.crypto

import java.io.File
import kotlin.test.assertNotNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.boolean
import kotlinx.serialization.json.int
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.bouncycastle.crypto.generators.Argon2BytesGenerator
import org.bouncycastle.crypto.params.Argon2Parameters as BouncyCastleParameters

// Shared by the crypto tests. Nothing here holds a real secret: every key, salt, IV,
// passphrase and id is made up in the vector files or in the tests.

/** Argon2id on the JVM. The phone uses a native library; both must match the vectors. */
val testEngine = Argon2Engine { passphrase, salt, parameters, outputBytes ->
    val generator = Argon2BytesGenerator()
    generator.init(
        BouncyCastleParameters.Builder(BouncyCastleParameters.ARGON2_id)
            .withVersion(BouncyCastleParameters.ARGON2_VERSION_13)
            .withIterations(parameters.iterations)
            .withMemoryAsKB(parameters.memoryKiB)
            .withParallelism(1)
            .withSalt(salt)
            .build(),
    )
    ByteArray(outputBytes).also { generator.generateBytes(passphrase, it) }
}

val derivation = KeyDerivation(testEngine)

object Fixtures {
    private val directory = File(checkNotNull(System.getProperty("yidhan.contractFixtures")) { "run the tests through Gradle" })

    val kotlinVectorsFile = directory.resolve("kotlin-vectors.json")

    val web by lazy { read(directory.resolve("web-vectors.json")) }
    val swift by lazy { read(directory.resolve("swift-vectors.json")) }

    fun read(file: File): JsonObject = Json.parseToJsonElement(file.readText()).jsonObject

    /** The web file's note named [name]. */
    fun webNote(name: String): JsonObject =
        web.obj("notes").list("encrypted").first { it.text("name") == name }

    val webNoteKeys: MasterKey get() = masterKey(web.obj("notes").text("masterKeyHex"))
}

fun JsonObject.obj(name: String): JsonObject = getValue(name).jsonObject
fun JsonObject.list(name: String): List<JsonObject> = getValue(name).jsonArray.map { it.jsonObject }
fun JsonObject.text(name: String): String {
    val value = getValue(name).jsonPrimitive
    check(value.isString) { "$name is not text" }
    return value.content
}
fun JsonObject.textOrNull(name: String): String? = if (getValue(name) is JsonNull) null else text(name)
fun JsonObject.int(name: String): Int = getValue(name).jsonPrimitive.int
fun JsonObject.intOrNull(name: String): Int? = if (getValue(name) is JsonNull) null else int(name)
fun JsonObject.flag(name: String): Boolean = getValue(name).jsonPrimitive.boolean

/** The `stored` value of a `legacyVersions` entry, or null when the field was absent. */
fun JsonObject.storedVersion(): JsonElement? = if (flag("present")) getValue("stored") else null

/** The columns of a stored row holding this vector note. */
fun JsonObject.fields() = StoredNoteFields(
    title = "",
    content = "",
    encryptedPayload = text("ciphertext"),
    encryptionIv = text("iv"),
    encryptionVersion = int("version"),
    contentHash = text("contentHash"),
)

fun ByteArray.hex(): String = joinToString("") { "%02x".format(it) }

fun unhex(hex: String): ByteArray {
    require(hex.length % 2 == 0)
    return ByteArray(hex.length / 2) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
}

/** Text from UTF-16 code units in hex, for a string a JSON file cannot hold. */
fun utf16(hex: String): String = String(CharArray(hex.length / 4) { hex.substring(it * 4, it * 4 + 4).toInt(16).toChar() })

fun utf16Hex(text: String): String = text.map { "%04x".format(it.code) }.joinToString("")

fun bytes(count: Int, value: Int) = ByteArray(count) { value.toByte() }

fun uuid(text: String): LowercaseUuid = assertNotNull(LowercaseUuid.parse(text), text)

fun masterKey(hex: String): MasterKey = MasterKey.owning(SecureBytes.owning(unhex(hex)))

fun MasterKey.hex(): String = withBytes { it.hex() }

fun SecureBytes.hex(): String = withBytes { it.hex() }

fun base64(text: String): ByteArray = assertNotNull(Base64.decode(text), text)

/** Changes one bit of a base64 value. A negative [index] counts from the end. */
fun flippingBit(text: String, index: Int): String {
    val data = base64(text)
    val at = if (index < 0) data.size + index else index
    data[at] = (data[at].toInt() xor 1).toByte()
    return Base64.encode(data)
}
