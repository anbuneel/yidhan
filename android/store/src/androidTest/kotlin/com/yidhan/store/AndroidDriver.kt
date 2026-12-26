package com.yidhan.store

import androidx.test.platform.app.InstrumentationRegistry
import app.cash.sqldelight.db.SqlDriver
import app.cash.sqldelight.driver.android.AndroidSqliteDriver
import com.yidhan.store.db.NoteTables

/** The tables on the phone's own SQLite, in memory. */
fun memoryDriver(): SqlDriver = AndroidSqliteDriver(NoteTables.Schema, InstrumentationRegistry.getInstrumentation().targetContext, name = null)
