// android/settings.gradle.kts
//
// Gestionnaire de plugins pour le projet Android Flutter.
// Ref: https://docs.flutter.dev/release/breaking-changes/migrate-to-built-in-kotlin
// ─────────────────────────────────────────────────────────────────────────────
// Lecture robuste de local.properties (généré par Flutter en local).
//
// Absent sur un runner CI frais (CodeQL, etc.) : on replie sur l'environnement
// au lieu de planter sur FileNotFoundException. Le comportement local est
// inchangé quand le fichier existe.
//
// NB : sdk.dir n'est PAS lu ici — le plugin Android Gradle (AGP) le résout
// lui-même depuis local.properties, puis ANDROID_HOME / ANDROID_SDK_ROOT.
//
// NB : le bloc `pluginManagement {}` est compilé et évalué SÉPARÉMENT par Gradle
// (avant le reste du script) : il ne peut pas référencer une fonction déclarée
// en dehors de lui. Le chemin du SDK Flutter y est donc résolu EN LIGNE.
// ─────────────────────────────────────────────────────────────────────────────

pluginManagement {
    val flutterSdkPath: String = run {
        val localFile = java.io.File(rootDir, "local.properties")
        val fromFile = if (localFile.exists()) {
            runCatching {
                localFile.inputStream().use { input ->
                    val properties = java.util.Properties()
                    properties.load(input)
                    properties.getProperty("flutter.sdk")
                }
            }.getOrNull()?.takeIf { it.isNotBlank() }
        } else {
            null
        }

        fromFile
            ?: System.getenv("FLUTTER_ROOT")?.takeIf { it.isNotBlank() }
            ?: System.getenv("FLUTTER_HOME")?.takeIf { it.isNotBlank() }
            ?: error(
                "flutter.sdk introuvable : ajoutez-le dans android/local.properties " +
                    "ou définissez FLUTTER_ROOT (ou FLUTTER_HOME) dans l'environnement."
            )
    }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

// Résolution du SDK Flutter pour le reste du script (dependencyResolutionManagement).
val flutterSdkPath: String = run {
    val localFile = java.io.File(rootDir, "local.properties")
    val fromFile = if (localFile.exists()) {
        runCatching {
            localFile.inputStream().use { input ->
                val properties = java.util.Properties()
                properties.load(input)
                properties.getProperty("flutter.sdk")
            }
        }.getOrNull()?.takeIf { it.isNotBlank() }
    } else {
        null
    }

    fromFile
        ?: System.getenv("FLUTTER_ROOT")?.takeIf { it.isNotBlank() }
        ?: System.getenv("FLUTTER_HOME")?.takeIf { it.isNotBlank() }
        ?: error(
            "flutter.sdk introuvable : ajoutez-le dans android/local.properties " +
                "ou définissez FLUTTER_ROOT (ou FLUTTER_HOME) dans l'environnement."
        )
}

dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.PREFER_SETTINGS)

    repositories {
        google()
        mavenCentral()
        // Remote Flutter engine artifacts repository for io.flutter:* dependencies.
        maven("https://storage.googleapis.com/download.flutter.io")
        // Local Flutter engine artifacts (AARs) so Gradle can resolve io.flutter:* artifacts
        maven(uri("$flutterSdkPath/bin/cache/artifacts/engine/android"))
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.3.1" apply false
    id("org.jetbrains.kotlin.android") version "2.4.20" apply false
}

include(":app")