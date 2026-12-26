package com.yidhan.supabase

import android.security.keystore.KeyGenParameterSpec
import java.io.InputStream
import java.io.OutputStream
import java.security.Key
import java.security.KeyStoreSpi
import java.security.Provider
import java.security.SecureRandom
import java.security.Security
import java.security.cert.Certificate
import java.security.spec.AlgorithmParameterSpec
import java.util.Collections
import java.util.Date
import java.util.Enumeration
import java.util.concurrent.ConcurrentHashMap
import javax.crypto.KeyGeneratorSpi
import javax.crypto.SecretKey
import javax.crypto.spec.SecretKeySpec

/** "AndroidKeyStore" for the JVM, which has none: AES keys in memory. The real one is in `KeystoreSealDeviceTest`. */
object FakeKeystore {
    val keys = ConcurrentHashMap<String, SecretKey>()

    /** Runs before each use of the Keystore, with its name: "load", "get", "make" or "delete". */
    @Volatile
    var before: (String) -> Unit = {}

    /** Empty and working. */
    fun reset() {
        keys.clear()
        before = {}
        // The last one may be another Android version's: Robolectric loads this file once for each.
        Security.removeProvider(NAME)
        Security.addProvider(FakeProvider())
    }

    private const val NAME = "AndroidKeyStore"

    // The constructor with a string for the version is newer than API 28.
    @Suppress("DEPRECATION")
    private class FakeProvider : Provider(NAME, 1.0, "fake") {
        init {
            put("KeyStore.$NAME", Store::class.java.name)
            put("KeyGenerator.AES", Generator::class.java.name)
        }
    }

    class Generator : KeyGeneratorSpi() {
        private lateinit var name: String

        override fun engineInit(params: AlgorithmParameterSpec, random: SecureRandom?) {
            name = (params as KeyGenParameterSpec).keystoreAlias
        }

        override fun engineGenerateKey(): SecretKey {
            before("make")
            return SecretKeySpec(ByteArray(32).also(SecureRandom()::nextBytes), "AES").also { keys[name] = it }
        }

        override fun engineInit(random: SecureRandom?) = error("not used")
        override fun engineInit(keysize: Int, random: SecureRandom?) = error("not used")
    }

    class Store : KeyStoreSpi() {
        override fun engineLoad(stream: InputStream?, password: CharArray?) = before("load")

        override fun engineGetKey(alias: String, password: CharArray?): Key? {
            before("get")
            return keys[alias]
        }

        override fun engineDeleteEntry(alias: String) {
            before("delete")
            keys.remove(alias)
        }

        override fun engineAliases(): Enumeration<String> = Collections.enumeration(keys.keys)
        override fun engineContainsAlias(alias: String) = keys.containsKey(alias)
        override fun engineSize() = keys.size
        override fun engineIsKeyEntry(alias: String) = keys.containsKey(alias)
        override fun engineIsCertificateEntry(alias: String) = false
        override fun engineGetCertificateChain(alias: String): Array<Certificate>? = null
        override fun engineGetCertificate(alias: String): Certificate? = null
        override fun engineGetCreationDate(alias: String): Date? = null
        override fun engineSetKeyEntry(alias: String, key: Key, password: CharArray?, chain: Array<out Certificate>?) = error("not used")
        override fun engineSetKeyEntry(alias: String, key: ByteArray, chain: Array<out Certificate>?) = error("not used")
        override fun engineSetCertificateEntry(alias: String, cert: Certificate?) = error("not used")
        override fun engineGetCertificateAlias(cert: Certificate?): String? = null
        override fun engineStore(stream: OutputStream?, password: CharArray?) = error("not used")
    }
}
