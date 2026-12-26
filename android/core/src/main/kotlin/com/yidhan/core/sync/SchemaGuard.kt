package com.yidhan.core.sync

/**
 * What the database's migration level means for this build (`src/services/schemaVersion.ts`).
 *
 * Migrations are applied by hand. An app shipped ahead of its migration fails only when it
 * writes, and nothing says why. So the app knows the level it needs and reads the level the
 * database is at. A database known to be behind stops every write.
 */
sealed interface SchemaCompatibility {
    data class Ok(val appliedVersion: Int) : SchemaCompatibility

    data class DatabaseBehind(val appliedVersion: Int, val requiredVersion: Int) : SchemaCompatibility

    /** No answer: offline, a failed request, or a table with no row. Writes go on, so a reader on a train can write. */
    data object Unknown : SchemaCompatibility
}

/** What a read of `schema_version` came back with. */
sealed interface SchemaVersionRead {
    data class Version(val version: Int) : SchemaVersionRead

    /** The server answered with an error. */
    data class Refused(val code: String?, val message: String?) : SchemaVersionRead

    /** No answer, or one without a version in it. */
    data object Nothing : SchemaVersionRead
}

/** Reads `schema_version` for the signed-in user. Never throws, except when cancelled. */
fun interface SchemaVersionReader {
    suspend fun read(): SchemaVersionRead
}

object SchemaGuard {
    /**
     * The migration level this Android build needs (`REQUIRED_SCHEMA_VERSION` on the web). The
     * web, the iPhone and Android each have their own.
     *
     * Raise it in the same PR as a migration Android depends on. `verify_migration_state.sql`
     * must read `applied` before that build ships.
     */
    const val REQUIRED_VERSION = 1

    /** The table or column is not there, as opposed to a query that failed. */
    private val MISSING_CODES = setOf("42P01", "42703", "PGRST205")

    fun classify(read: SchemaVersionRead, requiredVersion: Int = REQUIRED_VERSION): SchemaCompatibility = when (read) {
        is SchemaVersionRead.Version -> evaluate(read.version, requiredVersion)
        // The table is itself a migration: a database without it is at version 0.
        is SchemaVersionRead.Refused -> if (isMissingTable(read)) evaluate(0, requiredVersion) else SchemaCompatibility.Unknown
        SchemaVersionRead.Nothing -> SchemaCompatibility.Unknown
    }

    private fun evaluate(applied: Int, required: Int) =
        if (applied >= required) SchemaCompatibility.Ok(applied) else SchemaCompatibility.DatabaseBehind(applied, required)

    /**
     * PostgREST names a missing table only in the message when its schema cache is stale. This
     * is the one place a message decides anything; [SyncFailure] never reads one.
     */
    private fun isMissingTable(read: SchemaVersionRead.Refused): Boolean {
        if (read.code in MISSING_CODES) return true
        val text = read.message.orEmpty().lowercase()
        return "schema_version" in text && ("does not exist" in text || "not find" in text)
    }
}

/**
 * The app's current answer, asked by the local store before every write. It starts as unknown,
 * so the app works while the check runs and when it never comes back.
 */
class SchemaGate(initial: SchemaCompatibility = SchemaCompatibility.Unknown) {
    @Volatile
    var compatibility: SchemaCompatibility = initial

    /** Only a definite answer blocks. */
    val blocksWrites get() = compatibility is SchemaCompatibility.DatabaseBehind
}
