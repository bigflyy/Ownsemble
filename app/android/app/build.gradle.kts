import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing (plan 15 G2). The key and its passwords live outside git, in
// .local/secrets at the repository root: storeFile (relative to that folder),
// storePassword, keyAlias, keyPassword. Without the file (a fresh clone) release
// builds fall back to the debug key and say so: such an apk cannot update an
// installed release, so never publish one.
val releaseSigningFile = rootProject.file("../../.local/secrets/ownsemble-release.properties")
val releaseSigning = Properties().apply {
    if (releaseSigningFile.isFile) releaseSigningFile.inputStream().use { load(it) }
}

fun releaseSigningValue(key: String): String =
    releaseSigning.getProperty(key)?.trim()?.takeIf { it.isNotEmpty() }
        ?: throw GradleException("$key is missing in $releaseSigningFile")

android {
    namespace = "dev.ownsemble.ownsemble"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "dev.ownsemble.ownsemble"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (releaseSigningFile.isFile) {
            create("release") {
                storeFile = releaseSigningFile.parentFile.resolve(releaseSigningValue("storeFile"))
                storePassword = releaseSigningValue("storePassword")
                keyAlias = releaseSigningValue("keyAlias")
                keyPassword = releaseSigningValue("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.findByName("release")
                ?: signingConfigs.getByName("debug").also {
                    logger.warn("Ownsemble: $releaseSigningFile not found, release build signed with the DEBUG key")
                }
        }
    }
}

// The phone release is arm64 only (built with --target-platform android-arm64).
// Plugins still pack their 32-bit ARM and x86_64 libraries, and such a phone would
// install the apk and then crash without libflutter.so, so release packaging drops
// them. An abiFilters line cannot do this: the Flutter plugin sets every Flutter ABI
// on defaultConfig, and a build type's filters only add to those.
androidComponents {
    onVariants(selector().withBuildType("release")) { variant ->
        variant.packaging.jniLibs.excludes.addAll(
            listOf("lib/armeabi-v7a/**", "lib/x86_64/**", "lib/x86/**"),
        )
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
    // The media session, its notification and the foreground service
    // (plan 14 C3, MediaBridge.kt).
    implementation("androidx.media3:media3-session:1.11.1")
}
