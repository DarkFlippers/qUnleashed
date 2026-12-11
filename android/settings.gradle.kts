pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    // 9.1.x, the version Flutter 3.47's own template uses, and the floor
    // `flutter_local_notifications` 23 sets through `androidx.core` 1.19.0. It
    // requires Gradle 9.3.1 (`gradle/wrapper/gradle-wrapper.properties`). #654.
    //
    // Gradle 9 removed `jcenter()` and `Project.exec`, and three dependencies
    // still used one of them. Each is fixed in a DarkFlippers fork:
    // - `flutter_libserialport` and `usb_serial` call `jcenter()`. Their forks
    //   come in through `dependency_overrides` in `pubspec.yaml`, which says
    //   why the override lives there and not in flipperlib.
    // - cargokit, in the irondash and super_native_extensions submodules, read
    //   `compileSdkVersion` as a bare integer (AGP 9 reports `android-37.0`)
    //   and ran its build through `project.exec`.
    //
    // `android.builtInKotlin` and `android.newDsl` stay `false`
    // (`gradle.properties`). Flutter 3.47's Gradle plugin fails to apply with
    // the new DSL on, and the pin block in `build.gradle.kts` casts the
    // `android` extension to `BaseExtension`, which the new DSL replaces. With
    // built-in Kotlin off, Flutter's plugin
    // applies `kotlin-android` to every plugin that does not apply it itself.
    // flipperlib and sentry_flutter still apply it themselves, which Flutter
    // warns about.
    //
    // `flutter analyze --suggestions` checks this against the Gradle version.
    // For AGP 9.1 Flutter 3.47 accepts exactly Gradle 9.3.1: a newer one fails
    // the check until Flutter raises `maxKnownAndSupportedGradleVersion`. Plain
    // `flutter analyze` runs no project validators, so neither does CI.
    id("com.android.application") version "9.1.1" apply false
    // START: FlutterFire Configuration
    id("com.google.gms.google-services") version("4.3.15") apply false
    // END: FlutterFire Configuration
    // 2.3.20: in Flutter's AGP/KGP table (`gradle_utils.dart`), [2.3.10,
    // 2.3.29] is the band that reaches AGP 9.2, and KGP 2.2.x stops at 8.12.
    // 2.3.20 rather than 2.3.10 because it is also the floor Flutter's warning
    // names (`DependencyVersionChecker.kt`). Read the table rather than trust
    // `flutter analyze --suggestions` here: above AGP 9.1.0
    // (`maxKnownAgpVersionWithFullKotlinSupport`) it passes any KGP without
    // looking.
    id("org.jetbrains.kotlin.android") version "2.3.20" apply false
    // The R8 mapping and the UUID that ships in the APK; configured in
    // app/build.gradle.kts, which says why. #343, ADR 0013.
    id("io.sentry.android.gradle") version "6.24.0" apply false
}

include(":app")
