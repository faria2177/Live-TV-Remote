import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing: one permanent key so that every new GitHub Release can be
// installed over the previous one (Android requires the same signature).
// CI supplies it through environment variables (from GitHub Secrets); a local
// build may use android/key.properties instead. Both are git-ignored.
val keystoreProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) FileInputStream(file).use { load(it) }
}
fun signingValue(env: String, prop: String): String? =
    System.getenv(env)?.takeIf { it.isNotBlank() }
        ?: keystoreProperties.getProperty(prop)?.takeIf { it.isNotBlank() }

val releaseStoreFile = signingValue("LTV_KEYSTORE_PATH", "storeFile")
val releaseStorePassword = signingValue("LTV_KEYSTORE_PASSWORD", "storePassword")
val releaseKeyAlias = signingValue("LTV_KEY_ALIAS", "keyAlias") ?: "livetv"
val releaseKeyPassword = signingValue("LTV_KEY_PASSWORD", "keyPassword") ?: releaseStorePassword
val hasReleaseKey = releaseStoreFile != null && releaseStorePassword != null &&
    rootProject.file(releaseStoreFile!!).exists()

android {
    namespace = "com.example.live_tv_remote"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }
    defaultConfig {
        applicationId = "com.example.live_tv_remote"
        minSdk = 24
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }
    signingConfigs {
        if (hasReleaseKey) {
            create("release") {
                storeFile = rootProject.file(releaseStoreFile!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }
    buildTypes {
        debug {
            // Diagnostic build can coexist with the normal release installation.
            applicationIdSuffix = ".diagnostic"
        }
        release {
            // Permanent release key when available. Without it (pull requests,
            // forks) the APK is debug-signed and is never published as a Release.
            signingConfig = if (hasReleaseKey) {
                signingConfigs.getByName("release")
            } else {
                logger.warn("Live TV Remote: release key not configured, using debug signing")
                signingConfigs.getByName("debug")
            }
            // R8 is active in Flutter release builds. The rules below tell it that
            // AndroidX WindowManager's OEM-provided optional APIs may be absent.
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    // FileProvider: hands the downloaded update APK to the system installer.
    implementation("androidx.core:core:1.13.1")
    // ClearKey DASH (PB TV sport.json) — same Media3 stack video_player uses.
    implementation("androidx.media3:media3-exoplayer:1.4.1")
    implementation("androidx.media3:media3-exoplayer-dash:1.4.1")
    implementation("androidx.media3:media3-datasource:1.4.1")
    implementation("androidx.media3:media3-ui:1.4.1")
}
