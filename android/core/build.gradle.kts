import org.jetbrains.kotlin.gradle.dsl.JvmTarget

// Crypto, models, the note HTML schema and the sync engine. A plain Kotlin/JVM module: it
// must not import Android, so its tests need no device and no Android SDK.
plugins {
    alias(libs.plugins.kotlin.jvm)
    // src/testFixtures holds the fake account store and the web's test accounts, for this module's tests and the app's.
    `java-test-fixtures`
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
    implementation(libs.jsoup)
    implementation(libs.kotlinx.coroutines.core)

    // The fixtures read the shared vectors and run Argon2id, for other modules' tests too.
    testFixturesImplementation(libs.bouncycastle.provider)
    testFixturesImplementation(libs.kotlin.test.junit)

    testImplementation(libs.bouncycastle.provider)
    testImplementation(libs.kotlin.test.junit)
    testImplementation(libs.kotlinx.coroutines.test)
}

tasks.test {
    // A changed fixture must run the tests again.
    inputs.dir("../../tests/contract-fixtures")
        .withPropertyName("contractFixtures")
        .withPathSensitivity(PathSensitivity.RELATIVE)
    // The suggested passphrase's words must stay the web's (PassphraseSuggestionTest).
    inputs.file("../../src/data/passphraseWords.ts")
        .withPropertyName("passphraseWords")
        .withPathSensitivity(PathSensitivity.RELATIVE)
    // The starter notes too (StarterNotesTest).
    inputs.file("../../src/components/PassphraseSetup.tsx")
        .withPropertyName("starterNotes")
        .withPathSensitivity(PathSensitivity.RELATIVE)
    // So must a request to rewrite kotlin-vectors.json (KotlinVectorTest).
    inputs.property("writeKotlinVectors", providers.environmentVariable("YIDHAN_WRITE_KOTLIN_VECTORS").orElse(""))
}
