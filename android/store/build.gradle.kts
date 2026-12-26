// The notes on this device and the sync queue (SQLite, through SQLDelight).
plugins {
    alias(libs.plugins.android.library)
    alias(libs.plugins.sqldelight)
}

android {
    namespace = "com.yidhan.store"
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
}

sqldelight {
    databases {
        // The default dialect is SQLite 3.18. Android 9, the oldest supported, has 3.22: a
        // newer dialect would accept SQL that phone cannot run.
        create("NoteTables") {
            packageName = "com.yidhan.store.db"
        }
    }
}

dependencies {
    api(project(":core"))
    implementation(libs.kotlinx.coroutines.core)
    implementation(libs.sqldelight.android.driver)

    testImplementation(testFixtures(project(":core")))
    testImplementation(libs.kotlin.test.junit)
    testImplementation(libs.kotlinx.coroutines.test)
    testImplementation(libs.robolectric)
    testImplementation(libs.sqldelight.jvm.driver)
}

tasks.withType<Test>().configureEach {
    // A changed fixture must run the tests again.
    inputs.dir("../../tests/contract-fixtures")
        .withPropertyName("contractFixtures")
        .withPathSensitivity(PathSensitivity.RELATIVE)
}
