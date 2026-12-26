package com.yidhan.core.session

import com.yidhan.core.crypto.LowercaseUuid
import java.time.Instant

/** The deletion calls, over one row in memory. The password and the code are fixed. */
class FakeDeletion : AccountDeletionGateway {
    var identity = DeletionIdentity(codeProvider = null, email = "a@example.test")
    var stored: AccountDeletionStatus? = null

    /** Every call, in order, with what it was given. */
    val calls = mutableListOf<String>()

    /** Runs before each call is answered, with the call's name. */
    var before: suspend (String) -> Unit = {}
    private var tokens = 0

    private suspend fun call(name: String, detail: String = "") {
        calls += "$name $detail".trim()
        before(name)
    }

    override suspend fun identity(userId: LowercaseUuid): DeletionIdentity {
        call("identity")
        return identity
    }

    override suspend fun status(userId: LowercaseUuid): AccountDeletionStatus? {
        // As the server saw it when it read, however long the answer takes.
        val read = stored
        call("status")
        return read
    }

    override suspend fun confirmPassword(userId: LowercaseUuid, password: String) = confirmed(userId, "password", password, PASSWORD)

    override suspend fun sendCode(userId: LowercaseUuid) = call("sendCode")

    override suspend fun confirmCode(userId: LowercaseUuid, code: String) = confirmed(userId, "code", code, CODE)

    private suspend fun confirmed(userId: LowercaseUuid, name: String, given: String, right: String): DeletionConfirmation {
        call(name, given)
        if (given != right) throw AccountDeletionException(AccountDeletionException.Reason.VERIFICATION_FAILED)
        return DeletionConfirmation(userId, "token-${++tokens}")
    }

    override suspend fun request(confirmation: DeletionConfirmation): AccountDeletionStatus {
        call("request", confirmation.token)
        return waiting.also { stored = it }
    }

    override suspend fun cancel(userId: LowercaseUuid) {
        call("cancel")
        stored = null
    }

    companion object {
        const val PASSWORD = "fake password 1"
        const val CODE = "123456"
        val waiting = AccountDeletionStatus("pending", Instant.parse("2027-01-09T10:00:00Z"), isCancelled = false)
    }
}
