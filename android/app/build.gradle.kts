import java.util.Properties

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.compose.compiler)
}

/**
 * A build setting from the environment, or from local.properties, which is not committed.
 * Empty when neither has it: the app then says "Not configured" and makes no network call.
 */
fun buildSetting(environment: String, property: String): Provider<String> {
    val local = providers.fileContents(rootProject.layout.projectDirectory.file("local.properties")).asText.map { text ->
        Properties().apply { load(text.reader()) }.getProperty(property).orEmpty()
    }
    return providers.environmentVariable(environment).orElse(local).orElse("")
}

android {
    namespace = "com.yidhan.app"
    compileSdk {
        version = release(libs.versions.compileSdk.get().toInt()) {
            minorApiLevel = libs.versions.compileSdkMinor.get().toInt()
        }
    }
    defaultConfig {
        applicationId = "com.yidhan.app"
        minSdk = libs.versions.minSdk.get().toInt()
        targetSdk = libs.versions.targetSdk.get().toInt()
        versionCode = 1
        versionName = "0.1.0"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
        // docs/setup/android-build.md, "The Supabase project". The key is the public one.
        buildConfigField("String", "SUPABASE_HOST", "\"${buildSetting("YIDHAN_SUPABASE_HOST", "yidhan.supabase.host").get()}\"")
        buildConfigField("String", "SUPABASE_ANON_KEY", "\"${buildSetting("YIDHAN_SUPABASE_ANON_KEY", "yidhan.supabase.anonKey").get()}\"")
        // "The test account" in the same file: the one account that may edit.
        buildConfigField("String", "TEST_ACCOUNT_USER_ID", "\"${buildSetting("YIDHAN_TEST_ACCOUNT_USER_ID", "yidhan.testAccount.userId").get()}\"")
    }
    buildTypes {
        release {
            // R8, with the optimising default rules. The keep rules of this app's libraries are in proguard-rules.pro.
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
    buildFeatures {
        buildConfig = true
        compose = true
    }
    compileOptions {
        sourceCompatibility = JavaVersion.toVersion(libs.versions.jvmTarget.get())
        targetCompatibility = JavaVersion.toVersion(libs.versions.jvmTarget.get())
    }
    sourceSets {
        // The vectors the device tests check the native library against.
        getByName("androidTest").assets.directories.add("../../tests/contract-fixtures")
    }
    testOptions {
        // Robolectric reads the merged manifest and resources.
        unitTests.isIncludeAndroidResources = true
        // All the tests share one JVM, and a passphrase takes tens of megabytes to turn into a key.
        // Gradle's default of 512 MB ran out.
        unitTests.all { it.maxHeapSize = "1536m" }
    }
    lint {
        // One run covers the app, store and supabase.
        checkDependencies = true
        warningsAsErrors = true
        // These fail when someone else publishes a release, not when this code changes.
        disable += setOf("AndroidGradlePluginVersion", "GradleDependency", "NewerVersionAvailable", "OldTargetApi")
    }
}

dependencies {
    implementation(project(":core"))
    implementation(project(":store"))
    implementation(project(":supabase"))

    implementation(libs.argon2kt)
    implementation(platform(libs.compose.bom))
    implementation(libs.androidx.activity.compose)
    // Custom Tabs, for Google and GitHub sign-in.
    implementation(libs.androidx.browser)
    implementation(libs.androidx.biometric)
    implementation(libs.androidx.core)
    implementation(libs.androidx.lifecycle.process)
    implementation(libs.androidx.work.runtime)
    implementation(libs.compose.foundation)
    implementation(libs.compose.ui.tooling.preview)
    implementation(libs.kotlinx.coroutines.android)
    debugImplementation(libs.compose.ui.tooling)
    // The empty activity the Compose tests draw in.
    debugImplementation(libs.compose.ui.test.manifest)

    testImplementation(testFixtures(project(":core")))
    testImplementation(libs.kotlin.test.junit)
    // Draws the real Compose screens on the JVM.
    testDebugImplementation(platform(libs.compose.bom))
    testDebugImplementation(libs.compose.ui.test.junit4)
    testDebugImplementation(libs.robolectric)
    testDebugImplementation(libs.androidx.work.testing)
    androidTestImplementation(testFixtures(project(":core")))
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.kotlin.test.junit)
}
