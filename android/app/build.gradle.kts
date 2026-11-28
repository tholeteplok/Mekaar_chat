import java.util.Properties
import java.io.FileInputStream

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
    id("com.google.gms.google-services")
}

android {
    namespace = "com.mekaar.mekaar_chat"
    compileSdk = 37
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
        isCoreLibraryDesugaringEnabled = true
    }

    defaultConfig {
        val isCI = System.getenv("CI") == "true" || System.getenv("GITHUB_ACTIONS") == "true"
        val isExplicitProd = project.hasProperty("prod") || System.getenv("MEKAAR_PROD") == "true"
        val isProduction = isCI || isExplicitProd

        val targetApplicationId = if (isProduction) "com.mekaar.app" else "com.mekaar.dev"
        val targetAppName = if (isProduction) "Mekaar" else "MEKAAR Dev"

        applicationId = targetApplicationId
        manifestPlaceholders["appName"] = targetAppName
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    val keystorePropertiesFile = rootProject.file("key.properties")
    val keystoreProperties = Properties()
    if (keystorePropertiesFile.exists()) {
        keystoreProperties.load(FileInputStream(keystorePropertiesFile))
    }

    signingConfigs {
        create("release") {
            val keystoreFile = file("mekaar_release.jks")
            val envPass: String? = System.getenv("KEYSTORE_PASSWORD")
            val propPass: String? = keystoreProperties.getProperty("storePassword")
            val pass = if (!envPass.isNullOrEmpty()) envPass else (propPass ?: "mekaar_secure_key_2026")

            val isCI = System.getenv("CI") == "true" || System.getenv("GITHUB_ACTIONS") == "true"
            val isExplicitProd = project.hasProperty("prod") || System.getenv("MEKAAR_PROD") == "true"
            val isProduction = isCI || isExplicitProd

            if (isProduction && keystoreFile.exists() && !pass.isNullOrEmpty()) {
                val envKeyPass: String? = System.getenv("KEY_PASSWORD")
                val propKeyPass: String? = keystoreProperties.getProperty("keyPassword")
                val keyPass = if (!envKeyPass.isNullOrEmpty()) envKeyPass else (propKeyPass ?: pass)

                val envAlias: String? = System.getenv("KEY_ALIAS")
                val propAlias: String? = keystoreProperties.getProperty("keyAlias")
                val alias = if (!envAlias.isNullOrEmpty()) envAlias else (propAlias ?: "mekaar")

                storeFile = keystoreFile
                storePassword = pass
                keyAlias = alias
                keyPassword = keyPass
            } else {
                val debugSigning = signingConfigs.getByName("debug")
                storeFile = debugSigning.storeFile
                storePassword = debugSigning.storePassword
                keyAlias = debugSigning.keyAlias
                keyPassword = debugSigning.keyPassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = signingConfigs.getByName("release")
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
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
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")
    implementation("androidx.core:core-ktx:1.13.1")
    implementation(platform("com.google.firebase:firebase-bom:35.2.0"))
    implementation("com.google.firebase:firebase-messaging")
}
