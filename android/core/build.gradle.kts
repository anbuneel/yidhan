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
    // In the API: account metadata is raw JSON, so fields this build does not know survive.
    api(libs.kotlinx.serialization.json)

    testImplementation(libs.bouncycastle.provider)
    testImplementation(libs.kotlin.test.junit)
}

// The files the web, Swift and Kotlin tests share. An input, so a change to one runs the
// tests again and never takes an old result from the build cache.
val contractFixtures = rootDir.resolve("../tests/contract-fixtures")

tasks.test {
    inputs.files(listOf("web", "swift", "kotlin").map { contractFixtures.resolve("$it-vectors.json") })
        .withPathSensitivity(PathSensitivity.NAME_ONLY)
        .withPropertyName("contractFixtures")
    inputs.property("writeKotlinVectors", providers.environmentVariable("YIDHAN_WRITE_KOTLIN_VECTORS").orElse(""))
    systemProperty("yidhan.contractFixtures", contractFixtures.path)
}
