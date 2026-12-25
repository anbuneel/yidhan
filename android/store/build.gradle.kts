// The notes on this device and the sync queue (SQLite). The K5 sessions fill it.
plugins {
    alias(libs.plugins.android.library)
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

dependencies {
    api(project(":core"))
    testImplementation(libs.kotlin.test.junit)
}
