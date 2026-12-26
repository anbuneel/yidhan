package com.yidhan.store.sync

import kotlin.test.Test
import kotlinx.coroutines.runBlocking

class SyncSelfCheckTest {
    @Test
    fun `every check passes on the JVM's SQLite`() = runBlocking { SyncSelfCheck.run() }
}
