package com.yidhan.store.sync

import kotlin.test.Test
import kotlinx.coroutines.runBlocking

/** The sync engine on this phone's own SQLite. */
class SyncSelfCheckDeviceTest {
    @Test
    fun everyCheckPasses() = runBlocking { SyncSelfCheck.run() }
}
