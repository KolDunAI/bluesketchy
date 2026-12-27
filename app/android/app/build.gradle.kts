plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// OCCT под Android собирается core/tools/build_occt.cmake -DPLATFORM=android-<abi>
// в core/third_party/occt/jniLibs/<abi>/libTK*.so.

android {
    namespace = "com.bluesketch.bluesketch"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.bluesketch.bluesketch"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        // Ядро: NDK + c++_shared, Android 7.0+.
        minSdk = maxOf(24, flutter.minSdkVersion)
        targetSdk = flutter.targetSdkVersion
        // Uses the version code from pubspec.yaml. When using split APKs, 1000 * ABI_VERSION
        // is added automatically by Flutter. (https://developer.android.com/studio/build/configure-apk-splits#configure-APK-versions)
        // You can force using the value of versionCode by specifying the `-P force-version-code-ignoring-abi=true`
        // flag during build.
        versionCode = flutter.versionCode
        versionName = flutter.versionName

        externalNativeBuild {
            cmake {
                arguments += listOf("-DANDROID_STL=c++_shared", "-DBS_BUILD_TESTS=OFF")
                // Список targets не задаём: собираются все цели. bs_occt есть только
                // для ABI, где собран OCCT (есть jniLibs/<abi>); на остальных 3D просто выключен.
                // Явный targets += "bs_occt" ломал бы сборку этих ABI.
            }
        }
        ndk {
            abiFilters += listOf("arm64-v8a", "armeabi-v7a", "x86_64")
        }
    }

    // OCCT (libTK*.so) собирается заранее core/tools/build_occt.cmake; пока
    // его нет, папка пуста и bs_has_3d() = 0.
    sourceSets["main"].jniLibs.srcDirs("../../../core/third_party/occt/jniLibs")

    // BlueSketch core (libbluesketch.so, libplanegcs.so, libbs_occt.so) собирается CMake из ../../../core.
    externalNativeBuild {
        cmake {
            path = file("../../../core/CMakeLists.txt")
            version = "3.22.1"
        }
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

dependencies {
    // вход в Google Drive (GoogleSignIn.kt)
    implementation("com.google.android.gms:play-services-auth:21.4.0")
}

flutter {
    source = "../.."
}
