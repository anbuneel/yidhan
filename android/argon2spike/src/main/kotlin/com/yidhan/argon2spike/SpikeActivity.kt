package com.yidhan.argon2spike

import android.app.Activity
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import com.goterl.lazysodium.LazySodiumAndroid
import com.goterl.lazysodium.SodiumAndroid
import com.goterl.lazysodium.interfaces.PwHash
import com.lambdapioneer.argon2kt.Argon2Kt
import com.lambdapioneer.argon2kt.Argon2Mode
import com.sun.jna.NativeLong
import kotlin.concurrent.thread
import org.bouncycastle.crypto.generators.Argon2BytesGenerator
import org.bouncycastle.crypto.params.Argon2Parameters

/** `am start -n com.yidhan.argon2spike/.SpikeActivity --es engine bc --es round jit` */
class SpikeActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val name = intent.getStringExtra("engine") ?: "bc"
        val round = intent.getStringExtra("round") ?: ""
        thread(name = "spike") {
            try {
                measure(name, round)
            } catch (error: Throwable) {
                log("engine=$name round=$round FAILED $error")
            }
            log("DONE $name $round")
        }
    }

    private fun measure(name: String, round: String) {
        val passphrase = "fake passphrase for vectors 01".toByteArray()
        val salt = ByteArray(16) { it.toByte() }
        val derive = engine(name)
        val times = ArrayList<Long>()
        var output = ByteArray(0)
        repeat(6) {
            val start = SystemClock.elapsedRealtime()
            output = derive(passphrase, salt)
            times += SystemClock.elapsedRealtime() - start
        }
        val hex = output.joinToString("") { "%02x".format(it) }.take(16)
        val heap = Runtime.getRuntime().maxMemory() / 1048576
        log("engine=$name round=$round api=${Build.VERSION.SDK_INT} abi=${Build.SUPPORTED_ABIS[0]} maxHeapMB=$heap first=${times[0]}ms all=$times out=$hex")
    }

    private fun engine(name: String): (ByteArray, ByteArray) -> ByteArray = when (name) {
        "bc" -> { passphrase, salt ->
            val generator = Argon2BytesGenerator()
            generator.init(
                Argon2Parameters.Builder(Argon2Parameters.ARGON2_id).withVersion(Argon2Parameters.ARGON2_VERSION_13)
                    .withIterations(3).withMemoryAsKB(65536).withParallelism(1).withSalt(salt).build(),
            )
            ByteArray(64).also { generator.generateBytes(passphrase, it) }
        }
        "argon2kt" -> {
            val argon2 = Argon2Kt()
            val run = { passphrase: ByteArray, salt: ByteArray ->
                argon2.hash(Argon2Mode.ARGON2_ID, passphrase, salt, 3, 65536, 1, 64).rawHashAsByteArray()
            }
            run
        }
        "libsodium" -> {
            val sodium = LazySodiumAndroid(SodiumAndroid())
            val run = { passphrase: ByteArray, salt: ByteArray ->
                ByteArray(64).also {
                    check(sodium.cryptoPwHash(it, 64, passphrase, passphrase.size, salt, 3L, NativeLong(65536L * 1024), PwHash.Alg.PWHASH_ALG_ARGON2ID13))
                }
            }
            run
        }
        else -> error("no engine $name")
    }

    private fun log(line: String) {
        Log.i("ARGON2SPIKE", line)
    }
}
