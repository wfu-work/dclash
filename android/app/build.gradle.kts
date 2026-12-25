import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android plugin.
    id("dev.flutter.flutter-gradle-plugin")
}

val signingProperties = Properties()
val signingPropertiesFile = rootProject.file("key.properties")
if (signingPropertiesFile.isFile) {
    signingPropertiesFile.inputStream().use(signingProperties::load)
}

fun signingValue(key: String, environment: String): String? =
    signingProperties.getProperty(key)?.trim()?.takeIf { it.isNotEmpty() }
        ?: providers.environmentVariable(environment).orNull?.trim()?.takeIf { it.isNotEmpty() }

val releaseStoreFile = signingValue("storeFile", "ANDROID_KEYSTORE_FILE")
val releaseStorePassword = signingValue("storePassword", "ANDROID_KEYSTORE_PASSWORD")
val releaseKeyAlias = signingValue("keyAlias", "ANDROID_KEY_ALIAS")
val releaseKeyPassword = signingValue("keyPassword", "ANDROID_KEY_PASSWORD")
val releaseSigningConfigured = listOf(
    releaseStoreFile,
    releaseStorePassword,
    releaseKeyAlias,
    releaseKeyPassword,
).all { it != null }
val allowDebugReleaseSigning = providers.gradleProperty("allowDebugSigning")
    .map(String::toBoolean)
    .orElse(false)
    .get()

android {
    namespace = "com.cloudrift.dclash"
    compileSdk = libs.versions.compileSdk.get().toInt()
    ndkVersion = libs.versions.ndkVersion.get()

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.cloudrift.dclash"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseSigningConfigured) {
            create("release") {
                storeFile = rootProject.file(requireNotNull(releaseStoreFile))
                storePassword = requireNotNull(releaseStorePassword)
                keyAlias = requireNotNull(releaseKeyAlias)
                keyPassword = requireNotNull(releaseKeyPassword)
                enableV1Signing = true
                enableV2Signing = true
                enableV3Signing = true
            }
        }
    }

    buildTypes {
        release {
            isDebuggable = false
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
            when {
                releaseSigningConfigured -> signingConfig = signingConfigs.getByName("release")
                allowDebugReleaseSigning -> signingConfig = signingConfigs.getByName("debug")
            }
        }
    }
}

androidComponents {
    onVariants(selector().withBuildType("release")) { variant ->
        // Compress native libraries in standalone APKs and let Android extract them on install.
        variant.packaging.jniLibs.useLegacyPackaging.set(true)
    }
}

tasks.configureEach {
    val isReleasePackageTask = name == "assembleRelease" ||
        name == "bundleRelease" ||
        (name.startsWith("package") && name.endsWith("Release"))
    if (isReleasePackageTask) {
        doFirst {
            if (!releaseSigningConfigured && !allowDebugReleaseSigning) {
                throw GradleException(
                    "Release signing is not configured. Run `make android-signing-init` or provide " +
                        "android/key.properties / ANDROID_KEYSTORE_FILE, ANDROID_KEYSTORE_PASSWORD, " +
                        "ANDROID_KEY_ALIAS, ANDROID_KEY_PASSWORD. " +
                        "Use -PallowDebugSigning=true only for local non-distributable builds.",
                )
            }
            if (releaseSigningConfigured && !rootProject.file(requireNotNull(releaseStoreFile)).isFile) {
                throw GradleException("Android keystore does not exist: $releaseStoreFile")
            }
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation(project(":service"))
    implementation(project(":common"))
    implementation(project(":core"))
    implementation(libs.core.splashscreen)
    implementation(libs.gson)
    testImplementation(libs.junit)
}
