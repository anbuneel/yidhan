package com.yidhan.app

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import com.yidhan.app.session.SessionRoot
import com.yidhan.app.theme.YidhanTheme

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        val app = application as YidhanApplication
        app.biometricPrompter.attach(this)
        setContent {
            YidhanTheme { SessionRoot(app.session, app.library) }
        }
    }

    /** Also runs when the reader closes the sign-in browser. A callback has been handled by then. */
    override fun onResume() {
        super.onResume()
        (application as YidhanApplication).session.returnedToApp()
    }
}
