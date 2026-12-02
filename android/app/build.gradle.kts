plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
    id("org.jetbrains.kotlin.plugin.compose")
}

android {
    namespace = "com.quan.dichdamthoai"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.quan.dichdamthoai"
        minSdk = 26
        targetSdk = 35
        versionCode = (System.getenv("GITHUB_RUN_NUMBER") ?: "1").toInt()
        versionName = "0.1.0"
        ndk { abiFilters += listOf("arm64-v8a") }
    }

    // Khoá ký cố định ⇒ bản mới cài đè được bản cũ, giữ nguyên dữ liệu.
    // Mặc định dùng keystore/sideload.jks trong repo; có thể thay bằng khoá riêng qua biến môi trường.
    signingConfigs {
        create("release") {
            storeFile = System.getenv("ANDROID_KEYSTORE_FILE")?.let { file(it) } ?: rootProject.file("keystore/sideload.jks")
            storePassword = System.getenv("ANDROID_KEYSTORE_PASSWORD") ?: "dichdamthoai"
            keyAlias = System.getenv("ANDROID_KEY_ALIAS") ?: "dichdamthoai"
            keyPassword = System.getenv("ANDROID_KEYSTORE_PASSWORD") ?: "dichdamthoai"
        }
    }

    buildTypes {
        release {
            isMinifyEnabled = false
            signingConfig = signingConfigs.getByName("release")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    kotlinOptions { jvmTarget = "17" }
    buildFeatures { compose = true }
    packaging { jniLibs { useLegacyPackaging = true } }
}

dependencies {
    val composeBom = platform("androidx.compose:compose-bom:2024.12.01")
    implementation(composeBom)
    implementation("androidx.compose.ui:ui")
    implementation("androidx.compose.foundation:foundation")
    implementation("androidx.compose.material3:material3")
    implementation("androidx.compose.material:material-icons-core")
    implementation("androidx.activity:activity-compose:1.9.3")
    implementation("androidx.core:core-ktx:1.15.0")
    implementation("androidx.lifecycle:lifecycle-viewmodel-compose:2.8.7")
    implementation("androidx.lifecycle:lifecycle-runtime-ktx:2.8.7")
    implementation("androidx.security:security-crypto:1.1.0-alpha06")
    implementation("net.java.dev.jna:jna:5.15.0@aar")
}
