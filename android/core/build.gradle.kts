import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// Crypto, models, the note HTML schema and the sync engine. A plain Kotlin/JVM module: it
// must not import Android, so its tests need no device and no Android SDK.
plugins {
    alias(libs.plugins.kotlin.jvm)
}

java {
    sourceCompatibility = JavaVersion.toVersion(libs.versions.jvmTarget.get())
    targetCompatibility = JavaVersion.toVersion(libs.versions.jvmTarget.get())
}

kotlin {
    compilerOptions {
        jvmTarget = JvmTarget.fromTarget(libs.versions.jvmTarget.get())
        // Refuse Java library calls newer than the target, whatever JDK runs the build.
        freeCompilerArgs.add("-Xjdk-release=${libs.versions.jvmTarget.get()}")
    }
}

dependencies {
    testImplementation(libs.kotlin.test.junit)
}
