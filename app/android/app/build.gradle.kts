import java.io.File
import java.util.Properties
import org.gradle.api.GradleException

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing credentials may come from app/android/key.properties or environment variables.
val keystoreProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.isFile) {
        file.inputStream().use { load(it) }
    }
}

fun signingValue(propKey: String, envKey: String): String? =
    System.getenv(envKey)?.takeIf { it.isNotBlank() }
        ?: keystoreProperties.getProperty(propKey)?.takeIf { it.isNotBlank() }

val releaseStoreFilePath = signingValue("storeFile", "YAP_ANDROID_KEYSTORE")
val releaseStorePassword = signingValue("storePassword", "YAP_ANDROID_KEYSTORE_PASSWORD")
val releaseKeyAlias = signingValue("keyAlias", "YAP_ANDROID_KEY_ALIAS")
val releaseKeyPassword = signingValue("keyPassword", "YAP_ANDROID_KEY_PASSWORD")

val hasReleaseSigning =
    releaseStoreFilePath != null &&
        releaseStorePassword != null &&
        releaseKeyAlias != null &&
        releaseKeyPassword != null

val allowDebugRelease =
    providers.gradleProperty("yapAllowDebugRelease")
        .map { it.equals("true", ignoreCase = true) }
        .getOrElse(false)

val skipRustBuild =
    providers.gradleProperty("yapSkipRustBuild")
        .map { it.equals("true", ignoreCase = true) }
        .getOrElse(System.getenv("YAP_SKIP_RUST_BUILD") == "1")

// Generate a strict fallback network_security_config.xml for main/release/profile builds;
// src/debug/res/xml/network_security_config.xml automatically overrides it in debug builds.
val generatedNetSecResDir = layout.buildDirectory.dir("generated/yapNetworkSecurityRes")
val generateMainNetworkSecurityConfig = tasks.register("generateMainNetworkSecurityConfig") {
    val outDir = generatedNetSecResDir
    outputs.dir(outDir)
    doLast {
        val xmlDir = outDir.get().asFile.resolve("xml")
        xmlDir.mkdirs()
        xmlDir.resolve("network_security_config.xml").writeText(
            """
            <?xml version="1.0" encoding="utf-8"?>
            <network-security-config>
                <base-config cleartextTrafficPermitted="false" />
            </network-security-config>
            """.trimIndent() + "\n"
        )
    }
}

// Build Rust FFI shared libraries (libyap_ffi.so) with 16 KB ELF page alignment via cargo-ndk.
val repoRootDir: File = rootProject.projectDir.parentFile.parentFile
val buildRustFfi = tasks.register<Exec>("buildRustFfi") {
    group = "build"
    description = "Builds Rust yap-ffi shared libraries for Android ABIs via scripts/build-android-ffi.sh."
    workingDir = repoRootDir
    commandLine("bash", repoRootDir.resolve("scripts/build-android-ffi.sh").absolutePath)
    onlyIf { !skipRustBuild }
}

android {
    namespace = "tech.leafyserver.yappitron"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "tech.leafyserver.yappitron"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
        ndk {
            abiFilters += listOf("arm64-v8a", "x86_64")
        }
    }

    sourceSets {
        getByName("main") {
            res.srcDir(generatedNetSecResDir)
        }
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                val resolvedStore = File(releaseStoreFilePath!!)
                storeFile = if (resolvedStore.isAbsolute) {
                    resolvedStore
                } else {
                    rootProject.file(releaseStoreFilePath)
                }
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
            ndk {
                debugSymbolLevel = "SYMBOL_TABLE"
            }
            signingConfig = when {
                hasReleaseSigning -> signingConfigs.getByName("release")
                allowDebugRelease -> signingConfigs.getByName("debug")
                else -> null
            }
        }
    }

    packaging {
        jniLibs {
            // Keep .so libraries uncompressed and 16 KB page-aligned inside the APK/AAB (Android 15+).
            useLegacyPackaging = false
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    implementation("androidx.core:core-ktx:1.18.0")
    implementation("androidx.exifinterface:exifinterface:1.4.2")
    // Align Firebase BOM with firebase_core so YapFirebaseMessagingService can subclass
    // FlutterFirebaseMessagingService cleanly.
    val firebaseCoreProject = rootProject.findProject(":firebase_core")
    val firebaseBomVersion =
        firebaseCoreProject?.findProperty("FirebaseSDKVersion")?.toString() ?: "35.3.0"
    implementation(platform("com.google.firebase:firebase-bom:$firebaseBomVersion"))
    implementation("com.google.firebase:firebase-messaging")
}

flutter {
    source = "../.."
}

tasks.configureEach {
    if (name == "preBuild") {
        dependsOn(generateMainNetworkSecurityConfig)
        if (!skipRustBuild) {
            dependsOn(buildRustFfi)
        }
    }
}

gradle.taskGraph.whenReady {
    val wantsReleasePackage = allTasks.any { task ->
        task.project == project && (
            task.name.equals("assembleRelease", ignoreCase = true) ||
                task.name.equals("bundleRelease", ignoreCase = true) ||
                task.name.equals("packageRelease", ignoreCase = true) ||
                task.name.equals("packageReleaseBundle", ignoreCase = true)
            )
    }
    if (wantsReleasePackage && !hasReleaseSigning && !allowDebugRelease) {
        throw GradleException(
            "Release signing is not configured. Provide app/android/key.properties or " +
                "YAP_ANDROID_KEYSTORE / YAP_ANDROID_KEYSTORE_PASSWORD / YAP_ANDROID_KEY_ALIAS / " +
                "YAP_ANDROID_KEY_PASSWORD, or pass -PyapAllowDebugRelease=true for a local test release."
        )
    }
}
