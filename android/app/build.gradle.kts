plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

android {
    namespace = "com.chincharabincha.chincharabincha"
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
        applicationId = "com.chincharabincha.chincharabincha"
        minSdk = flutter.minSdkVersion
        targetSdk = 34
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        // youtubedl-android ships Python + yt-dlp as native binaries per ABI.
        // arm64-v8a covers every modern physical Android device.
        // armeabi-v7a covers very old 32-bit phones.
        // x86_64 covers Android Studio emulators, BlueStacks, Waydroid, etc.
        // (NDK translation from ARM fails for yt-dlp's bundled Python .so's.)
        ndk {
            abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64")
        }
    }

    // Split the final output so each device only downloads what it needs,
    // and allow an installable "universal" APK for sideloading during dev.
    splits {
        abi {
            isEnable = true
            reset()
            include("arm64-v8a", "armeabi-v7a", "x86_64")
            isUniversalApk = true
        }
    }

    packaging {
        jniLibs {
            // Some youtubedl-android assets are zips masquerading as .so files
            // (notably libpython.zip.so and aria2c zip). They must not be
            // stripped by the NDK toolchain or extracted at install time.
            useLegacyPackaging = true
            keepDebugSymbols += setOf(
                "**/libpython.zip.so",
                "**/libaria2c.zip.so",
            )
        }
        resources {
            excludes += setOf(
                "META-INF/DEPENDENCIES",
                "META-INF/LICENSE",
                "META-INF/LICENSE.txt",
                "META-INF/license.txt",
                "META-INF/NOTICE",
                "META-INF/NOTICE.txt",
                "META-INF/notice.txt",
                "META-INF/ASL2.0",
                "META-INF/*.kotlin_module",
            )
        }
    }


    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
            // Keep native libraries: youtubedl-android unpacks binaries via
            // reflection on package paths; R8 must not touch them.
            isMinifyEnabled = false
            isShrinkResources = false
        }
    }
}

dependencies {
    // yt-dlp wrapper: bundles a Python runtime and the yt-dlp program, plus
    // exposes an idiomatic Kotlin API. Same library Seal uses.
    implementation("io.github.junkfood02.youtubedl-android:library:0.17.4")
    // Kotlin coroutines for the bridge.
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.9.0")
}

flutter {
    source = "../.."
}
