// Every call to Supabase, behind interfaces in core. The K3 sessions fill it.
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
}

dependencies {
    api(project(":core"))
    testImplementation(libs.kotlin.test.junit)
}
