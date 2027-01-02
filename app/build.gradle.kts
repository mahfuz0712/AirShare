plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}

// The version comes only from metadata.json. Raise it there and push to main to release.
val appVersionName = (groovy.json.JsonSlurper().parseText(
    providers.fileContents(rootProject.layout.projectDirectory.file("metadata.json")).asText.get()
) as Map<*, *>)["version"] as String

val releaseStoreFile = providers.environmentVariable("AIRSHARE_RELEASE_STORE_FILE").orNull
val releaseStorePassword = providers.environmentVariable("AIRSHARE_RELEASE_STORE_PASSWORD").orNull
val releaseKeyAlias = providers.environmentVariable("AIRSHARE_RELEASE_KEY_ALIAS").orNull
val releaseKeyPassword = providers.environmentVariable("AIRSHARE_RELEASE_KEY_PASSWORD").orNull
val hasReleaseSigning = listOf(
    releaseStoreFile,
    releaseStorePassword,
    releaseKeyAlias,
    releaseKeyPassword,
).all { !it.isNullOrBlank() }

android {
    namespace = "com.mux.android.airshare"
    compileSdk = 34

    defaultConfig {
        applicationId = "com.mux.android.airshare"
        minSdk = 21          // Android 5.0 Lollipop
        targetSdk = 34
        versionName = appVersionName
        versionCode = appVersionName.split(".").let { it[0].toInt() * 10000 + it[1].toInt() * 100 + it[2].toInt() }
    }

    // Same debug key on every CI build, so a new APK installs over the old one as an update
    val ks = file("debug.keystore")
    if (ks.exists()) {
        signingConfigs {
            getByName("debug") {
                storeFile = ks
                storePassword = "android"
                keyAlias = "androiddebugkey"
                keyPassword = "android"
            }
        }
    }

    if (hasReleaseSigning) {
        signingConfigs {
            create("release") {
                storeFile = file(releaseStoreFile!!)
                storePassword = requireNotNull(releaseStorePassword)
                keyAlias = requireNotNull(releaseKeyAlias)
                keyPassword = requireNotNull(releaseKeyPassword)
            }
        }
    }

    // ASTP transfer core, shared with the desktop app
    sourceSets["main"].java.srcDir("../shared/src/main/java")

    buildTypes {
        release {
            isMinifyEnabled = false
            if (hasReleaseSigning) {
                signingConfig = signingConfigs.getByName("release")
            }
        }
    }

    lint {
        abortOnError = false
        checkReleaseBuilds = false
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = "17"
    }
    buildFeatures {
        compose = true
    }
    composeOptions {
        kotlinCompilerExtensionVersion = "1.5.14"
    }
    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2024.06.00"))
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.activity:activity-compose:1.9.0")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    // Google Nearby Connections: Bluetooth + BLE discovery, then Wi-Fi Direct / hotspot for the fast transfer
    implementation("com.google.android.gms:play-services-nearby:19.1.0")
}
