// Every call to Supabase, behind interfaces in core.
plugins {
    alias(libs.plugins.android.library)
}

android {
    namespace = "com.yidhan.supabase"
    compileSdk {
        version = release(libs.versions.compileSdk.get().toInt()) {
            minorApiLevel = libs.versions.compileSdkMinor.get().toInt()
        }
    }
    defaultConfig {
        minSdk = libs.versions.minSdk.get().toInt()
    }
    compileOptions {
        sourceCompatibility = JavaVersion.toVersion(libs.versions.jvmTarget.get())
        targetCompatibility = JavaVersion.toVersion(libs.versions.jvmTarget.get())
    }
    testOptions {
        unitTests.isIncludeAndroidResources = true
    }
}

dependencies {
    api(project(":core"))
    implementation(libs.androidx.core)
    implementation(libs.kotlinx.coroutines.core)
    implementation(libs.ktor.client.okhttp)

    testImplementation(testFixtures(project(":core")))
    testImplementation(libs.kotlin.test.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.ktor.client.mock)
    testImplementation(libs.okhttp.mockwebserver)
    testImplementation(libs.robolectric)
}

tasks.withType<Test>().configureEach {
    // A changed fixture must run the tests again, and so must a request to rewrite kotlin-letter-rows.json (LetterServerTest).
    inputs.dir("../../tests/contract-fixtures").withPropertyName("contractFixtures").withPathSensitivity(PathSensitivity.RELATIVE)
    inputs.property("writeLetterRows", providers.environmentVariable("YIDHAN_WRITE_LETTER_ROWS").orElse(""))
}
