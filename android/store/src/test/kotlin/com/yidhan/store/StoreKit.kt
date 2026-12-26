package com.yidhan.store

import app.cash.sqldelight.db.QueryResult
import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.store.TestAccountSetting
import com.yidhan.core.store.fakeWrite
import com.yidhan.core.store.noteOne
import com.yidhan.core.store.ownUser
import com.yidhan.core.sync.SchemaGate
import com.yidhan.store.db.NoteTables
import java.io.File

val testAccount = TestAccountSetting(ownUser)

/** The tables on the JVM's SQLite, in memory or in [file]. */
fun jvmDriver(file: File? = null): SqlDriver =
    JdbcSqliteDriver(file?.let { "jdbc:sqlite:$it" } ?: JdbcSqliteDriver.IN_MEMORY).also { NoteTables.Schema.create(it).value }

fun database(
    driver: SqlDriver = jvmDriver(),
    userId: LowercaseUuid = ownUser,
    setting: TestAccountSetting = testAccount,
    gate: SchemaGate = SchemaGate(),
) = LocalNoteDatabase(userId, driver, setting, gate)

fun SqlDriver.run(sql: String) = execute(null, sql, 0).value

/** The first column of every row, as text. */
fun SqlDriver.column(sql: String, index: Int = 0): List<String?> = executeQuery(null, sql, { cursor ->
    QueryResult.Value(buildList { while (cursor.next().value) add(cursor.getString(index)) })
}, 0).value

/** [noteOne] as a pull leaves it: synced, with nothing queued. */
fun SqlDriver.storeSynced(title: String, html: String) {
    val database = database(this)
    database.apply(fakeWrite(title, html, isNew = true, at = 1000))
    run("DELETE FROM syncQueue")
    run(
        "UPDATE notes SET syncStatus = 'synced', lastSyncedAt = 1500, serverUpdatedAt = 1400, " +
            "serverUpdatedAtRaw = '2027-01-15T08:00:00.123456+00:00', confirmedContentHash = contentHash WHERE id = '$noteOne'",
    )
}

/** Every row of every table, to see that nothing has changed. */
fun SqlDriver.everything(): Map<String, List<String?>> =
    listOf("notes", "tags", "noteTags", "syncQueue", "noteConflicts", "pullCursors").associateWith { table ->
        val columns = column("PRAGMA table_info($table)", 1).joinToString(" || '|' || ") { "quote($it)" }
        column("SELECT $columns FROM $table ORDER BY 1")
    }
