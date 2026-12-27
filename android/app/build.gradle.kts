// Kotlin compilé par le « Built-in Kotlin » d'AGP 9.x (android.builtInKotlin=true
// dans gradle.properties) : le projet NE DOIT PAS appliquer le Kotlin Gradle
// Plugin (org.jetbrains.kotlin.android / kotlin-android) — l'appliquer ferait
// échouer le build avec AGP 9 et Flutter le retirera dans une version future.
//
// Tous les plugins Flutter utilisés sont migrés : reactive_ble_mobile 5.6.0
// (« Support built-in Kotlin, AGP 9.0+ and Android SDK 37 »).
// La legacy DSL est conservée (android.newDsl=false) car des plugins tiers
// (com.google.protobuf 0.9.4 via reactive_ble_mobile) s'appuient encore sur les
// anciens types de DSL.

import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android plugin.
    id("dev.flutter.flutter-gradle-plugin")
}

// ════════════════════════════════════════════════════════════════════════════
// Signature de release — clé STABLE obligatoire pour les mises à jour Android
// ════════════════════════════════════════════════════════════════════════════
// Android n'accepte de mettre à jour une application (sans désinstallation) que
// si le nouvel APK est signé avec le MÊME certificat que la version déjà
// installée. Un keystore de debug diffère d'une machine / d'un runner CI à
// l'autre → INSTALL_FAILED_UPDATE_INCOMPATIBLE (« conflit avec une application
// existante ») → obligation de désinstaller (perte des configurations).
//
// Le keystore de release est résolu, par ordre de priorité :
//   1. variables d'environnement (CI GitHub Actions — secrets du dépôt) :
//        STREETPHARE_KEYSTORE_FILE, STREETPHARE_KEYSTORE_PASSWORD,
//        STREETPHARE_KEY_ALIAS, STREETPHARE_KEY_PASSWORD
//   2. fichier local `android/key.properties` (non versionné) :
//        storeFile=app/streetphare-release.jks
//        storePassword=… / keyAlias=… / keyPassword=…
// Génération : scripts/generate_release_keystore.ps1 (voir docs/SIGNING.md).
// À défaut (fork, build local sans clé), repli sur la signature debug avec
// avertissement : ces APK ne pourront pas mettre à jour une installation
// signée avec la clé de release.
val releaseKeystoreProperties: Properties? = rootProject.file("key.properties")
    .takeIf { it.exists() }
    ?.let { file -> Properties().apply { FileInputStream(file).use { load(it) } } }

fun releaseConfig(envName: String, propName: String): String? =
    (System.getenv(envName) ?: releaseKeystoreProperties?.getProperty(propName))
        ?.trim()
        ?.takeIf { it.isNotEmpty() }

val releaseKeystoreFile = releaseConfig("STREETPHARE_KEYSTORE_FILE", "storeFile")
val releaseStorePassword = releaseConfig("STREETPHARE_KEYSTORE_PASSWORD", "storePassword")
val releaseKeyAlias = releaseConfig("STREETPHARE_KEY_ALIAS", "keyAlias")
val releaseKeyPassword = releaseConfig("STREETPHARE_KEY_PASSWORD", "keyPassword")

if (releaseKeystoreFile != null && !rootProject.file(releaseKeystoreFile).exists()) {
    logger.warn("⚠️ Keystore de release introuvable : $releaseKeystoreFile (repli sur la signature debug).")
}

val hasReleaseKeystore = releaseKeystoreFile != null &&
    releaseStorePassword != null &&
    releaseKeyAlias != null &&
    releaseKeyPassword != null &&
    rootProject.file(releaseKeystoreFile).exists()

// DSL legacy (android.newDsl=false) — requise par des plugins tiers dont le
// plugin com.google.protobuf 0.9.4 (utilisé par reactive_ble_mobile 5.6.0),
// qui caste l'extension Android vers l'ancien BaseExtension.
android {
    namespace = "com.example.flutter_streetphare"
    // compileSdk 37 = requis par flutter_local_notifications et androidx.core 1.19+
    // (Android 17 / API 37). Les plugins sont épinglés sur des versions stables compatibles.
    compileSdk = 37
    ndkVersion = "28.2.13676358"

    compileOptions {
        // ── Core Library Desugaring ──────────────────────────────────────
        // Requis par flutter_local_notifications pour les APIs java.time.*
        // sur Android < API 26.
        // Note AGP 9+ : la propriété Kotlin DSL s'appelle
        // `isCoreLibraryDesugaringEnabled` (préfixe `is` pour les booléens).
        isCoreLibraryDesugaringEnabled = true
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.example.flutter_streetphare"
        // minSdk 24 requis par BLE, Nearby Connections.
        minSdk = maxOf(flutter.minSdkVersion, 24)
        // Cible Android 16 (API 36)
        targetSdk = 36
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    // Keystore de release stable (voir en-tête du fichier).
    signingConfigs {
        if (hasReleaseKeystore) {
            create("release") {
                storeFile = rootProject.file(releaseKeystoreFile!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            // Clé de release stable si disponible ; sinon repli debug (les
            // mises à jour « en place » ne fonctionneront alors pas).
            signingConfig = if (hasReleaseKeystore) {
                signingConfigs.getByName("release")
            } else {
                logger.warn(
                    "⚠️ Aucun keystore de release : APK signé avec la clé de DEBUG " +
                        "(mises à jour en place impossibles). Voir docs/SIGNING.md."
                )
                signingConfigs.getByName("debug")
            }
            // Enable R8 minification with keep rules for OsmAnd/protobuf classes
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
        debug {
            // R8 applique les règles keep/dontwarn même sans minification.
            // Requis pour éviter le crash ClassNotFoundException au démarrage
            // quand une dépendance (ex: flutter_reactive_ble via ObjectBox,
            // ou graphhopper-core) référence javax.lang.model.SourceVersion.
            isMinifyEnabled = false
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro"
            )
        }
    }

}

// Configuration Kotlin via le bloc `kotlin { compilerOptions }` (AGP 9+)
// — remplace l'ancien bloc `kotlinOptions { jvmTarget }` qui est déprécié.
kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}

dependencies {
    // ── Core Library Desugaring ──────────────────────────────────────────
    // Fournit les implémentations Java 8+ (java.time, streams, etc.)
    // pour les appareils Android < API 26.
    // Version 2.1.4 compatible AGP 9.x + flutter_local_notifications 18.
    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.5")

    // ── RxJava2 — requis côté app pour intercepter les erreurs « non
    // livrables » de flutter_reactive_ble (déconnexion BLE) et éviter les
    // FATAL EXCEPTION sur RxBleThread.
    implementation("io.reactivex.rxjava2:rxjava:2.2.21")

    // ── GraphHopper Core — Moteur de routage piéton embarqué ─────────────
    // Licence Apache 2.0 · https://github.com/graphhopper/graphhopper
    // Remplace l'appel externe OsmAnd pour un calcul 100% in-app & offline.
    // Lit les fichiers .osm.pbf ou .pbf (OpenStreetMap) fournis localement.
    // Version 7.0 testée et stable sur Android API 24+.
    implementation("com.graphhopper:graphhopper-core:7.0") {
        // ── Exclusions des dépendances lourdes inutiles sur Android ─────
        // xmlgraphics-commons : import élévation TIF (inutilisé)
        exclude(group = "org.apache.xmlgraphics")
        // jackson-dataformat-xml : EXCLU (tire JAXB/jakarta.*, lourd et
        // conflictuel sur Android — duplicate META-INF/LICENSE.md).
        // StAX est fourni séparément ci-dessous (woodstox-core).
        exclude(group = "com.fasterxml.jackson.dataformat")
        //
        // ⚠️ protobuf-java et jts-core SONT CONSERVÉS (plus d'exclusion) :
        //   - protobuf-java : requis par osmosis-osm-binary (lecture des .pbf)
        //   - jts-core      : requis par GraphHopper (AreaIndex, custom model « zones »)
    }
    // StAX (javax.xml.stream) : non fourni par Android, requis par GraphHopper
    // pour lire l'asset OSM au format XML (.osm).
    // - woodstox-core : implémentation StAX
    // - stax2-api     : API StAX2 (org.codehaus.stax2)
    // - stax-api      : API StAX (javax.xml.stream.XMLInputFactory) — déclarée
    //   en scope "provided" par stax2-api (JDK) donc ABSENTE d'Android :
    //   à ajouter explicitement.
    implementation("com.fasterxml.woodstox:woodstox-core:7.3.0")
    implementation("org.codehaus.woodstox:stax2-api:4.3.2")
    implementation("javax.xml.stream:stax-api:1.0-2")
    // SLF4J requis par GraphHopper (Android binding)
    implementation("org.slf4j:slf4j-android:1.7.36")
}

// ════════════════════════════════════════════════════════════════════════════
// Résolution du conflit protobuf-java (full) vs protobuf-javalite (lite)
// ════════════════════════════════════════════════════════════════════════════
// MLKit (via mobile_scanner) tire protobuf-javalite, qui partage ~360 classes
// avec protobuf-java (full) → « Duplicate class » sous R8. protobuf-java étant
// un sur-ensemble de protobuf-javalite, on exclut le variant lite : le code
// généré lite (MLKit) reste compatible avec le runtime complet.
configurations.all {
    // Exclut le runtime lite (conflit de classes ~360 classes avec protobuf-java full).
    // flutter_reactive_ble & MLKit (générés en mode lite) s'exécutent donc sur
    // protobuf-java (full). Il faut un protobuf-java RÉCENT (≥3.22) : le format
    // RawMessageInfo a changé (enums = Class au lieu de String), et un runtime
    // trop ancien (3.11.4 via osmosis-osm-binary) provoque un ClassCastException
    // dans MessageSchema.newSchemaForRawMessageInfo (crash BLE flutter_reactive_ble).
    exclude(group = "com.google.protobuf", module = "protobuf-javalite")
    resolutionStrategy {
        force("com.google.protobuf:protobuf-java:3.25.9")
    }
}
