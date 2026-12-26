// Versions are in gradle/libs.versions.toml. Declaring the plugins here once gives every
// module the same Kotlin: the Android plugin brings its own, older or newer, otherwise.
plugins {
    alias(libs.plugins.android.application) apply false
    alias(libs.plugins.android.library) apply false
    alias(libs.plugins.compose.compiler) apply false
    alias(libs.plugins.kotlin.jvm) apply false
    alias(libs.plugins.sqldelight) apply false
}
