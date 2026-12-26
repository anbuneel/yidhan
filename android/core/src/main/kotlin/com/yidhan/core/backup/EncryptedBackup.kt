package com.yidhan.core.backup

import com.yidhan.core.crypto.AesGcm
import com.yidhan.core.crypto.AesGcmException
import com.yidhan.core.crypto.Argon2Engine
import com.yidhan.core.crypto.Argon2Exception
import com.yidhan.core.crypto.Argon2Parameters
import com.yidhan.core.crypto.Argon2id
import com.yidhan.core.crypto.Base64
import com.yidhan.core.crypto.PassphraseBytes
import com.yidhan.core.crypto.parseUtf8Json
import com.yidhan.core.vault.VaultRandom
import com.yidhan.core.vault.deriving
import com.yidhan.core.vault.isoMilliseconds
import com.yidhan.core.vault.isoNow
import com.yidhan.core.vault.numberValue
import com.yidhan.core.vault.stringValue
import java.time.Clock
import java.time.Instant
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject

/** Why a backup did not open. The message is the web's text and holds nothing from the file. */
class BackupException(val reason: Reason) : Exception(reason.text) {
    sealed class Reason(val text: String) {
        /** Over [EncryptedBackup.MAX_FILE_BYTES]. Nothing was parsed. */
        data object TooLarge : Reason("This backup file is too large to open.")

        data object NotABackup : Reason("This does not look like a Yidhan backup.")

        data object NewerVersion :
            Reason("This backup was made by a newer version of Yidhan. Update the app, then try again.")

        /** A backup, damaged or incomplete. Nothing was derived. [detail] is the web's, if it has one. */
        data class Damaged(val detail: String? = null) :
            Reason("This backup file looks incomplete or damaged." + detail?.let { " ($it)" }.orEmpty())

        /**
         * The file asks for 2 to 4 lanes. No app has written one and every app refuses it;
         * [Argon2Engine] runs one lane. It has its own reason, so it is not taken for a wrong
         * passphrase. After this text the web also says that nothing was restored.
         */
        data class UnsupportedParallelism(val lanes: Int) :
            Reason("This backup was made with settings this app cannot open.")

        data object PassphraseRequired : Reason("A backup passphrase is required.")

        /** A well-formed backup this passphrase does not open. Nothing of it is returned. */
        data object WrongPassphrase : Reason("That passphrase did not open this backup.")

        /** Argon2id could not run, for example for lack of memory. The passphrase was not tried. */
        data object CouldNotDeriveKey :
            Reason("This device could not open the backup just now. Close other apps and try again.")
    }
}

/**
 * The `.yidhan` file (`src/utils/encryptedBackup.ts`): an account export under a key that
 * Argon2id derives from a backup passphrase the user chooses.
 *
 * Nothing here uses the vault key. A backup must still open after the vault key changes.
 *
 * The 32-byte Argon2id output is the AES-256-GCM key. The AAD holds the format version and the
 * salt as the file spells it, so a header cannot be changed or moved to another file.
 *
 * The payload is whatever bytes the caller gives. The web seals its version 2 account export.
 */
class EncryptedBackup internal constructor(engine: Argon2Engine, private val clock: Clock, private val random: VaultRandom) {
    constructor(engine: Argon2Engine) : this(engine, Clock.systemUTC(), VaultRandom.SYSTEM)

    private val argon2id = Argon2id(engine)

    /**
     * Seals [payload] into a file body, byte for byte what `createEncryptedBackup` writes.
     * Runs Argon2id off the calling thread. [passphrase] is read before this first suspends; the
     * caller clears it.
     *
     * Throws [BackupException] for an empty passphrase and [Argon2Exception] when Argon2id
     * could not run.
     */
    suspend fun create(payload: ByteArray, passphrase: CharArray): ByteArray = PassphraseBytes(passphrase).use { create(payload, it) }

    /** As above, for a backup in more than one file. The caller wipes [passphrase] after the last. */
    internal suspend fun create(payload: ByteArray, passphrase: PassphraseBytes): ByteArray = deriving {
        if (passphrase.isEmpty) fail(BackupException.Reason.PassphraseRequired)
        val salt = random.bytes(Argon2id.SALT_BYTES)
        val iv = random.bytes(AesGcm.IV_BYTES)
        val saltText = Base64.encode(salt)
        val sealed = argon2id.derive(passphrase, salt, AesGcm.KEY_BYTES, WRITE_PARAMETERS).use { key ->
            key.withBytes { AesGcm.seal(payload, it, iv, aad(FORMAT_VERSION, saltText)) }
        }
        envelopeText(clock.isoNow(), saltText, Base64.encode(iv), Base64.encode(sealed)).encodeToByteArray()
    }

    /**
     * Opens a file body and returns the payload. Runs Argon2id off the calling thread.
     * [passphrase] is read before this first suspends; the caller clears it.
     *
     * The header is checked in full before Argon2id runs, so a damaged file and a wrong
     * passphrase give different reasons. Throws [BackupException] and returns nothing unless
     * the whole payload is authentic.
     */
    suspend fun open(file: ByteArray, passphrase: CharArray): ByteArray = PassphraseBytes(passphrase).use { bytes ->
        deriving {
            val envelope = readEnvelope(file)
            if (bytes.isEmpty) fail(BackupException.Reason.PassphraseRequired)
            val derived = try {
                argon2id.derive(bytes, envelope.salt, AesGcm.KEY_BYTES, envelope.parameters)
            } catch (_: Argon2Exception) {
                fail(BackupException.Reason.CouldNotDeriveKey)
            }
            derived.use { key ->
                try {
                    key.withBytes { AesGcm.open(envelope.ciphertext, it, envelope.iv, aad(envelope.formatVersion, envelope.saltText)) }
                } catch (_: AesGcmException) {
                    // A wrong key and changed bytes look the same. The header was sound, so
                    // the passphrase is the likely cause, and the web says so too.
                    fail(BackupException.Reason.WrongPassphrase)
                }
            }
        }
    }

    /** A checked header, with the bytes it holds. */
    internal class Envelope(
        val formatVersion: Int,
        /** When it was made, as the file says. Null when it does not say. Nothing vouches for it. */
        val createdAt: Instant?,
        /** As the file spells it. The AAD uses this text, not the bytes. */
        val saltText: String,
        val salt: ByteArray,
        val parameters: Argon2Parameters,
        val iv: ByteArray,
        val ciphertext: ByteArray,
    )

    companion object {
        const val FILE_EXTENSION = ".yidhan"

        /**
         * The reader's limit. The web counts characters and this counts bytes, which are never
         * fewer, so no file the web calls too large passes here.
         */
        const val MAX_FILE_BYTES = 50 * 1024 * 1024

        private const val FORMAT = "yidhan-backup"
        private const val FORMAT_VERSION = 1
        private const val KDF = "argon2id"
        private const val CIPHER = "AES-256-GCM"
        private const val MAX_SAFE_INTEGER = 9_007_199_254_740_991.0

        /** What every backup is written with. The same cost as the vault's. */
        private val WRITE_PARAMETERS = Argon2Parameters(iterations = 3, memoryKiB = 65_536)

        // The web's bounds on what a file may ask for (`KDF_PARAM_BOUNDS`). The file is not
        // trusted: without them it could ask for gigabytes. Raise both together.
        private val MEMORY_KIB = 8 * 1024..128 * 1024
        private val ITERATIONS = 1..4
        private val PARALLELISM = 1..4

        internal fun aad(formatVersion: Int, saltText: String): ByteArray =
            "$FORMAT:$formatVersion:$saltText".encodeToByteArray()

        /** `JSON.stringify(envelope, null, 2)` for the web's object. No value needs escaping. */
        private fun envelopeText(createdAt: String, saltText: String, ivText: String, ciphertextText: String) =
            """
            {
              "format": "$FORMAT",
              "formatVersion": $FORMAT_VERSION,
              "createdAt": "$createdAt",
              "kdf": {
                "name": "$KDF",
                "salt": "$saltText",
                "iterations": ${WRITE_PARAMETERS.iterations},
                "memorySize": ${WRITE_PARAMETERS.memoryKiB},
                "parallelism": 1
              },
              "cipher": {
                "name": "$CIPHER",
                "iv": "$ivText"
              },
              "ciphertext": "$ciphertextText"
            }
            """.trimIndent()

        /**
         * Checks everything of a file that needs no passphrase, so a file that is no backup, or a
         * damaged one, is refused before the reader is asked for one. Throws [BackupException].
         * Returns when the file says it was made.
         */
        fun check(file: ByteArray): Instant? = readEnvelope(file).createdAt

        /** The longest payload whose file has at most [fileBytes]. All of a file but its contents has a fixed length. */
        internal fun maxPayloadBytes(fileBytes: Int): Int {
            fun zeros(count: Int) = Base64.encode(ByteArray(count))
            val header = envelopeText(Instant.EPOCH.isoMilliseconds(), zeros(Argon2id.SALT_BYTES), zeros(AesGcm.IV_BYTES), "").length
            return (fileBytes - header) / 4 * 3 - AesGcm.TAG_BYTES
        }

        /** Reads and checks a header in the web's order (`readBackupEnvelope`). Runs no crypto. */
        internal fun readEnvelope(file: ByteArray): Envelope {
            if (file.size > MAX_FILE_BYTES) fail(BackupException.Reason.TooLarge)
            // A file cut off partway is not valid JSON, so this is where that usually shows.
            val parsed = parseUtf8Json(file) ?: fail(BackupException.Reason.Damaged())
            val root = parsed as? JsonObject ?: fail(BackupException.Reason.NotABackup)
            if (root["format"].stringValue != FORMAT) fail(BackupException.Reason.NotABackup)

            val version = root["formatVersion"].numberValue
            if (version == null || !version.isSafeInteger || version < 1) fail(BackupException.Reason.Damaged())
            if (version > FORMAT_VERSION) fail(BackupException.Reason.NewerVersion)

            val kdf = root["kdf"] as? JsonObject
            if (kdf == null || kdf["name"].stringValue != KDF) damaged("unknown key derivation")
            val cipher = root["cipher"] as? JsonObject
            if (cipher == null || cipher["name"].stringValue != CIPHER) damaged("unknown cipher")

            val salt = bytes(kdf["salt"], "salt")
            if (salt.size != Argon2id.SALT_BYTES) damaged("salt is the wrong length")
            val iv = bytes(cipher["iv"], "iv")
            if (iv.size != AesGcm.IV_BYTES) damaged("nonce is the wrong length")
            val ciphertext = bytes(root["ciphertext"], "contents")
            if (ciphertext.size <= AesGcm.TAG_BYTES) damaged("its contents are missing")

            // A value outside its bounds refuses the file. Falling back to the usual cost would
            // derive another key and look like a wrong passphrase.
            val iterations = parameter(kdf, "iterations", ITERATIONS)
            val memoryKiB = parameter(kdf, "memorySize", MEMORY_KIB)
            val lanes = parameter(kdf, "parallelism", PARALLELISM)
            if (lanes != 1) fail(BackupException.Reason.UnsupportedParallelism(lanes))

            return Envelope(
                formatVersion = version.toInt(),
                createdAt = root["createdAt"].stringValue?.let { ImportedDate.parse(it) },
                saltText = checkNotNull(kdf["salt"].stringValue),
                salt = salt,
                parameters = Argon2Parameters(iterations, memoryKiB),
                iv = iv,
                ciphertext = ciphertext,
            )
        }

        private fun bytes(value: JsonElement?, field: String): ByteArray {
            val text = value.stringValue
            if (text.isNullOrEmpty()) fail(BackupException.Reason.Damaged())
            return Base64.decode(text) ?: damaged("$field could not be read")
        }

        private fun parameter(kdf: JsonObject, field: String, bounds: IntRange): Int {
            val number = kdf[field].numberValue?.takeIf(Double::isFinite) ?: damaged("$field is not a number")
            if (!number.isSafeInteger || number < bounds.first || number > bounds.last) damaged("$field is out of range")
            return number.toInt()
        }

        /** JavaScript's `Number.isSafeInteger`. */
        private val Double.isSafeInteger: Boolean
            get() = this % 1.0 == 0.0 && this in -MAX_SAFE_INTEGER..MAX_SAFE_INTEGER

        private fun damaged(detail: String): Nothing = fail(BackupException.Reason.Damaged(detail))

        private fun fail(reason: BackupException.Reason): Nothing = throw BackupException(reason)
    }
}
