import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

// Release signing, when android/key.properties exists. CI writes that
// file from repository secrets; locally it is usually absent and the
// build falls back to the debug key.
//
// This matters more than it looks: Android refuses to install an update
// signed with a different key than the installed copy. A CI runner
// generates a fresh debug keystore every run, so without a stable
// release key every build would be un-updatable and users would have to
// uninstall — losing their queue — to move to a new version.
val keystoreProperties = Properties().apply {
    val file = rootProject.file("key.properties")
    if (file.exists()) file.inputStream().use { load(it) }
}
val hasReleaseKeystore = keystoreProperties.getProperty("storeFile") != null

android {
    namespace = "com.mytube.app"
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
        applicationId = "com.mytube.app"
        // youtubedl-android's Python runtime needs API 24+.
        minSdk = maxOf(flutter.minSdkVersion, 24)
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // youtubedl-android execs the Python interpreter out of the native
    // library directory, which only works when the .so files are real
    // files on disk rather than mapped straight out of the APK.
    packaging {
        jniLibs {
            useLegacyPackaging = true
            // youtubedl-android ships its Python and ffmpeg payloads as
            // zips named *.so so the installer extracts them. They are
            // not ELF objects, so the NDK strip step must skip them.
            keepDebugSymbols += setOf(
                "**/libpython.zip.so",
                "**/libffmpeg.zip.so",
                "**/libaria2c.zip.so",
            )
            // arm64 only. --target-platform trims Flutter's own engine
            // but not the native libraries that come from dependencies,
            // and those are the bulk of the payload here: the Python,
            // ffmpeg and libmpv runtimes ship a full copy per ABI.
            excludes += setOf(
                "**/x86/**",
                "**/x86_64/**",
                "**/armeabi-v7a/**",
            )
        }
        resources {
            // Several transitive jars ship the same license/notice
            // entries, which collide when merged.
            excludes += setOf(
                "META-INF/DEPENDENCIES",
                "META-INF/LICENSE*",
                "META-INF/NOTICE*",
                "META-INF/INDEX.LIST",
            )
        }
    }

    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                // Expand $HOME / ~ so one key.properties works across
                // machines (macOS + Linux); .properties files do no shell
                // expansion of their own. A relative path still resolves
                // against android/, which is what CI writes.
                storeFile = keystoreProperties.getProperty("storeFile").let { raw ->
                    val home = System.getProperty("user.home")
                    rootProject.file(
                        raw.replace("\$HOME", home).replaceFirst(Regex("^~"), home)
                    )
                }
                storePassword = keystoreProperties.getProperty("storePassword")
                keyAlias = keystoreProperties.getProperty("keyAlias")
                keyPassword = keystoreProperties.getProperty("keyPassword")
            }
        }
    }

    buildTypes {
        release {
            // R8 runs on release builds and strips reflectively-used
            // classes out of the yt-dlp bridge's dependencies. See
            // proguard-rules.pro for what breaks without this.
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )

            // Falls back to the debug key so a plain `flutter run
            // --release` still works on a machine with no keystore. An
            // APK built that way is fine for local testing but must not
            // be published — see the comment above.
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
        }
    }
}

flutter {
    source = "../.."
}

dependencies {
    // yt-dlp plus a Python runtime, packaged as Android native libraries.
    // Android forbids exec'ing a downloaded binary, so this is how the
    // real yt-dlp runs on a phone.
    implementation("io.github.junkfood02.youtubedl-android:library:0.18.1")
    // Needed to mux the separate video and audio streams YouTube serves
    // at its higher resolutions.
    implementation("io.github.junkfood02.youtubedl-android:ffmpeg:0.18.1")
}
