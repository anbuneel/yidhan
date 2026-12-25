// Temporary: the Argon2id timing for K2-1. Removed before the PR is merged.
plugins {
    alias(libs.plugins.android.application)
}

android {
    namespace = "com.yidhan.argon2spike"
    compileSdk {
        version = release(libs.versions.compileSdk.get().toInt()) {
            minorApiLevel = libs.versions.compileSdkMinor.get().toInt()
        }
    }
    defaultConfig {
        applicationId = "com.yidhan.argon2spike"
        minSdk = libs.versions.minSdk.get().toInt()
        targetSdk = libs.versions.targetSdk.get().toInt()
        versionCode = 1
    }
    buildTypes {
        // Not debuggable, so ART compiles it as it would the shipped app.
        release { signingConfig = signingConfigs.getByName("debug") }
    }
}

dependencies {
    implementation("org.bouncycastle:bcprov-jdk18on:1.87")
    implementation("com.lambdapioneer.argon2kt:argon2kt:1.6.0")
    implementation("com.goterl:lazysodium-android:5.2.0@aar")
    implementation("net.java.dev.jna:jna:5.17.0@aar")
}
