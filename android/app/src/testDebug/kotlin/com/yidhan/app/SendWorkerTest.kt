package com.yidhan.app

import android.content.ComponentName
import android.content.pm.PackageManager
import androidx.work.ListenableWorker
import androidx.work.NetworkType
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.testing.TestListenableWorkerBuilder
import androidx.work.testing.WorkManagerTestInitHelper
import com.yidhan.app.session.testSession
import com.yidhan.core.session.AppSession
import com.yidhan.core.session.SessionState
import com.yidhan.core.vault.webAccount
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.annotation.Config

/** The app as Android starts it for the worker, with nobody signed in. */
class SendTestApplication : YidhanApplication() {
    override val session: AppSession by lazy { testSession(webAccount("migrated"), CoroutineScope(Dispatchers.Main.immediate)) { 5.seconds } }
}

/** What the app asks of WorkManager. What the worker then sends is in `SyncByItselfTest`. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], application = SendTestApplication::class)
class SendWorkerTest {
    private val app = RuntimeEnvironment.getApplication() as SendTestApplication

    private fun works() = WorkManager.getInstance(app).getWorkInfosForUniqueWork(WorkManagerSends.NAME).get()

    /** Its own start would open a database at each launch, for every account. */
    @Test
    fun `WorkManager does not start with the app`() {
        val starter = ComponentName(app, "androidx.startup.InitializationProvider")
        val started = app.packageManager.getProviderInfo(starter, PackageManager.GET_META_DATA).metaData.keySet()
        assertFalse("androidx.work.WorkManagerInitializer" in started, "$started")
    }

    @Test
    fun `one send waits for a network, a newer one takes its place, and a sign-out takes it away`() {
        WorkManagerTestInitHelper.initializeTestWorkManager(app)
        val sends = WorkManagerSends(app)
        sends.schedule()
        sends.schedule()
        val waiting = works().single { !it.state.isFinished }
        assertEquals(WorkInfo.State.ENQUEUED, waiting.state)
        assertEquals(NetworkType.CONNECTED, waiting.constraints.requiredNetworkType)
        sends.cancel()
        assertEquals(emptyList(), works().filter { !it.state.isFinished })
    }

    @Test
    fun `with nobody signed in the worker does nothing, and is done`() = runBlocking {
        assertEquals(ListenableWorker.Result.success(), TestListenableWorkerBuilder<SendWorker>(app).build().doWork())
        assertEquals(null, app.session.state.value.user)
        assertEquals(SessionState.Screen.STARTING, app.session.state.value.screen)
    }
}
