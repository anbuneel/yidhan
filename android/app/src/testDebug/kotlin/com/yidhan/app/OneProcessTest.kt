package com.yidhan.app

import android.app.Application
import android.content.pm.ComponentInfo
import android.content.pm.PackageManager
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/**
 * Every part of the app, WorkManager's too, runs in one process. The locks that keep two refreshes of
 * the sign-in apart, and two writes of it, are in that process's memory (`PreferencesSessionStorage`).
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [35], application = Application::class)
class OneProcessTest {
    @Test
    fun `no part of the app has a process of its own`() {
        val app = RuntimeEnvironment.getApplication()
        val parts = PackageManager.GET_ACTIVITIES or PackageManager.GET_SERVICES or PackageManager.GET_RECEIVERS or
            PackageManager.GET_PROVIDERS or PackageManager.MATCH_DISABLED_COMPONENTS
        val info = app.packageManager.getPackageInfo(app.packageName, parts)
        val processes = listOf<Array<out ComponentInfo>?>(info.activities, info.services, info.receivers, info.providers)
            .flatMap { it.orEmpty().toList() }.associate { it.name to it.processName }
        assertTrue(processes.keys.any { it.startsWith("androidx.work.") }, "WorkManager's parts are not seen")
        assertEquals(emptyMap(), processes.filterValues { it != app.packageName })
    }
}
