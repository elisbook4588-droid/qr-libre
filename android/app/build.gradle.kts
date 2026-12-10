import java.io.File
import java.util.Properties

plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

// Release signing is optional so a clean checkout and CI can still build.
// Lookup order: QR_LIBRE_KEYSTORE_PROPERTIES, then ../../keystore.properties
// (the repository root). The properties file holds the passwords and lives
// outside version control; nothing secret is written here.
val keystoreEnvPath = System.getenv("QR_LIBRE_KEYSTORE_PROPERTIES")
val repoKeystoreFile = File(projectDir, "../../keystore.properties").canonicalFile
val keystorePropertiesFile: File? = keystoreEnvPath
    ?.takeIf { it.isNotBlank() }
    ?.let { File(it) }
    ?.takeIf { it.isFile }
    ?: repoKeystoreFile.takeIf { it.isFile }

if (!keystoreEnvPath.isNullOrBlank() && !File(keystoreEnvPath).isFile) {
    logger.warn("QR Libre: QR_LIBRE_KEYSTORE_PROPERTIES points to a missing file: $keystoreEnvPath")
}

val keystoreProperties = Properties().apply {
    keystorePropertiesFile?.inputStream()?.use { load(it) }
}

// Only use the file when it carries all four required keys.
val releaseKeystoreFile: File? = keystorePropertiesFile?.takeIf {
    listOf("storeFile", "storePassword", "keyAlias", "keyPassword")
        .all { key -> !keystoreProperties.getProperty(key).isNullOrBlank() }
}

if (releaseKeystoreFile == null) {
    logger.lifecycle(
        "ENVAX Pay: no complete keystore.properties found; release variants are intentionally blocked.",
    )
} else {
    logger.lifecycle("QR Libre: release signing uses $releaseKeystoreFile")
}

android {
    // Keep the Kotlin namespace stable during the package migration; the
    // public application identity is changed below without breaking imports.
    namespace = "co.asssie.qrlibre"
    compileSdk = 35

    defaultConfig {
        applicationId = "co.envax.pay"
        minSdk = 26
        targetSdk = 35
        versionCode = 10
        versionName = "0.8.1"
    }

    signingConfigs {
        val propertiesFile = releaseKeystoreFile
        if (propertiesFile != null) {
            create("release") {
                val storePath = File(keystoreProperties.getProperty("storeFile"))
                storeFile = if (storePath.isAbsolute) {
                    storePath
                } else {
                    propertiesFile.parentFile.resolve(storePath)
                }
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
                // Ship every scheme the platform understands: v1 for old
                // devices, v2 for Android 7+, v3 for key rotation. A v2-only
                // APK looks older to installers and scanners than it is.
                enableV1Signing = true
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    flavorDimensions += "edition"
    productFlavors {
        create("full") {
            dimension = "edition"
            buildConfigField("boolean", "LITE", "false")
            buildConfigField("String", "UPSTREAM_BASE_URL", "\"\"")
        }
        create("lite") {
            dimension = "edition"
            applicationIdSuffix = ".lite"
            versionNameSuffix = "-lite"
            buildConfigField("boolean", "LITE", "true")
            buildConfigField("String", "UPSTREAM_BASE_URL", "\"https://api.asssie.co\"")
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            // A public release must never be installable with the debug key.
            // Configure debug builds without a release key; release packaging is guarded below.
            signingConfig = signingConfigs.findByName("release")
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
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
        buildConfig = true
    }

    packaging {
        resources {
            excludes += "/META-INF/{AL2.0,LGPL2.1}"
        }
    }
}

// Never block debug configuration, but refuse to package unsigned release artifacts.
val requireEnvaxReleaseSigning = tasks.register("requireEnvaxReleaseSigning") {
    doLast {
        check(releaseKeystoreFile != null) {
            "ENVAX Pay release is blocked: provide QR_LIBRE_KEYSTORE_PROPERTIES or ../../keystore.properties"
        }
        val path = File(keystoreProperties.getProperty("storeFile"))
        val resolved = if (path.isAbsolute) path else releaseKeystoreFile!!.parentFile.resolve(path)
        check(resolved.isFile && resolved.canonicalFile != File(System.getProperty("user.home"), ".android/debug.keystore").canonicalFile &&
            keystoreProperties.getProperty("keyAlias")?.equals("androiddebugkey", ignoreCase = true) != true) {
            "ENVAX Pay release requires a valid non-debug keystore"
        }
    }
}
tasks.configureEach {
    if (name.contains("Release", ignoreCase = true) &&
        listOf("assemble", "package", "bundle", "sign", "publish", "validateSigning").any { name.startsWith(it, ignoreCase = true) }) {
        dependsOn(requireEnvaxReleaseSigning)
    }
}

kotlin {
    jvmToolchain(17)
}

dependencies {
    implementation(platform("androidx.compose:compose-bom:2024.11.00"))
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.core:core-ktx:1.13.1")
    implementation("androidx.lifecycle:lifecycle-runtime-compose:2.8.7")
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.ui:ui-graphics")
    implementation("androidx.compose.ui:ui-tooling-preview")
    implementation("androidx.compose.material3:material3")
    implementation("com.google.zxing:core:3.5.3")
    implementation("com.journeyapps:zxing-android-embedded:4.3.0")

    debugImplementation("androidx.compose.ui:ui-tooling")

    testImplementation("junit:junit:4.13.2")
    testImplementation("org.json:json:20240303")
    testImplementation("com.squareup.okhttp3:mockwebserver:4.12.0")
}
