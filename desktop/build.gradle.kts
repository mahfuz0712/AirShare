import groovy.json.JsonSlurper

plugins {
    kotlin("jvm") version "1.9.24"
    id("org.jetbrains.compose") version "1.6.11"
}

val appMetadata = JsonSlurper().parse(file("../metadata.json")) as Map<*, *>
val appVersion = appMetadata["version"] as String
require(Regex("^\\d+\\.\\d+\\.\\d+$").matches(appVersion)) {
    "metadata.json version must use MAJOR.MINOR.PATCH (for example 1.0.2)"
}

group = "com.mux.desktop.airshare"
version = appVersion

kotlin {
    jvmToolchain(17)
}

// ASTP transfer core, shared with the Android app
sourceSets["main"].java.srcDir("../shared/src/main/java")

dependencies {
    implementation(compose.desktop.currentOs)
    implementation(compose.material3)
    // Bonjour / mDNS discovery, compatible with Apple's and Android's
    implementation("org.jmdns:jmdns:3.5.12")
}

compose.desktop {
    application {
        mainClass = "com.airshare.desktop.MainKt"
        nativeDistributions {
            modules("java.naming", "jdk.crypto.ec")
            targetFormats(
                org.jetbrains.compose.desktop.application.dsl.TargetFormat.Msi,
                org.jetbrains.compose.desktop.application.dsl.TargetFormat.Dmg,
                org.jetbrains.compose.desktop.application.dsl.TargetFormat.Deb
            )
            packageName = "AirShare"
            packageVersion = appVersion
            description = "Offline peer-to-peer file sharing"
            vendor = "Air Share"
            macOS {
                bundleID = "com.mux.macos.airshare"
            }
            windows {
                upgradeUuid = "7c9a35a8-60b7-4c8a-9c47-6f4b8a2a1d30"
            }
            linux {
                packageName = "com.mux.linux.airshare"
                debMaintainer = "mahfuz0712"
            }
        }
    }
}
