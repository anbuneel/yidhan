package com.yidhan.app

import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.junit4.v2.createAndroidComposeRule
import androidx.compose.ui.test.onNodeWithText
import kotlin.test.Test
import org.junit.Assume.assumeTrue
import org.junit.Rule
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35])
class MainActivityTest {
    @get:Rule
    val compose = createAndroidComposeRule<MainActivity>()

    @Test
    fun `a build with no Supabase project starts, says so and survives a rotation`() {
        assumeTrue(BuildConfig.SUPABASE_HOST.isEmpty())
        compose.onNodeWithText("Not configured").assertIsDisplayed()
        compose.activityRule.scenario.recreate()
        compose.onNodeWithText("Not configured").assertIsDisplayed()
    }
}
