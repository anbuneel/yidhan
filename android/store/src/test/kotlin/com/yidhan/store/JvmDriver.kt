package com.yidhan.store

import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.jdbc.sqlite.JdbcSqliteDriver
import com.yidhan.store.db.NoteTables
import java.io.File

/** The tables on the JVM's SQLite, in memory or in [file]. */
fun jvmDriver(file: File? = null): SqlDriver =
    JdbcSqliteDriver(file?.let { "jdbc:sqlite:$it" } ?: JdbcSqliteDriver.IN_MEMORY).also { NoteTables.Schema.create(it).value }

fun memoryDriver(): SqlDriver = jvmDriver()
