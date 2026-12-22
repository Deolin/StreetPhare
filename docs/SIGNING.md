# Signature des APK Android & mises à jour « en place »

## Pourquoi une clé de signature stable est obligatoire

Android n'installe une mise à jour **par-dessus** une application existante que
si le nouvel APK est signé avec **exactement le même certificat** que la version
déjà installée. Sinon le package installer refuse l'installation
(`INSTALL_FAILED_UPDATE_INCOMPATIBLE` — message du type « l'application entre en
conflit avec une autre déjà présente ») et l'utilisateur doit **désinstaller**
l'application, perdant ses données locales (Hive, préférences, événements…).

Historiquement, `android/app/build.gradle.kts` signait le build `release` avec
le **keystore de debug** (`signingConfigs.getByName("debug")`) :

- sur un poste local : `~/.android/debug.keystore` du développeur ;
- sur GitHub Actions : le keystore de debug du runner, **différent à chaque
  runner / image**.

Résultat : chaque release avait un certificat différent → aucune mise à jour en
place possible. Preuve mesurée (SHA-256 du certificat) :

| APK | Certificat | SHA-256 |
|---|---|---|
| Release GitHub `v0.5.2-alpha` | `CN=Android Debug` | `e5736736…` |
| Release GitHub `v0.6.0-alpha` | `CN=Android Debug` | `d10b46dc…` |
| Build local `app-release.apk` | `CN=Android Debug` | `743a4a15…` |

## Ce qui est en place maintenant

- `android/app/build.gradle.kts` utilise un `signingConfigs.create("release")`
  alimenté par :
  1. les **variables d'environnement** (CI) :
     `STREETPHARE_KEYSTORE_FILE`, `STREETPHARE_KEYSTORE_PASSWORD`,
     `STREETPHARE_KEY_ALIAS`, `STREETPHARE_KEY_PASSWORD` ;
  2. sinon le fichier local **`android/key.properties`** (non versionné) :
     ```properties
     storeFile=app/streetphare-release.jks
     storePassword=…
     keyAlias=streetphare
     keyPassword=…
     ```
  3. à défaut (fork, build local sans clé) : repli sur la signature debug avec
     un avertissement Gradle (ces APK ne peuvent pas mettre à jour une
     installation signée avec la clé de release).
- `.github/workflows/release.yml` (job Android) :
  - décode `secrets.STREETPHARE_KEYSTORE_BASE64` vers
    `android/app/streetphare-release.jks` (échec explicite si le secret manque) ;
  - passe les 4 variables aux builds `flutter build apk` / `appbundle` ;
  - **vérifie avec `apksigner`** que l'APK n'est pas signé `CN=Android Debug`
    (échec du job sinon) ;
  - supprime le keystore temporaire en fin de job (`if: always()`).

## Mise en place (une fois)

1. Générer la clé (⚠️ une seule fois pour toute la vie de l'app ; ne jamais la
   régénérer ensuite sous peine de casser les mises à jour) :
   ```powershell
   powershell -ExecutionPolicy Bypass -File scripts/generate_release_keystore.ps1
   ```
   Crée `android/app/streetphare-release.jks` + `android/key.properties`
   (tous deux ignorés par git) et affiche les commandes de copie des secrets.
2. **Sauvegarder** ces 2 fichiers hors du dépôt (gestionnaire de mots de passe) :
   `android/key.properties` contient le mot de passe du keystore.
3. Dans GitHub → **Settings → Secrets and variables → Actions**, ajouter :
   - `STREETPHARE_KEYSTORE_BASE64` : keystore encodé en base64
     (`[Convert]::ToBase64String([IO.File]::ReadAllBytes('android\app\streetphare-release.jks')) | Set-Clipboard`) ;
   - `STREETPHARE_KEYSTORE_PASSWORD` : valeur de `storePassword` ;
   - `STREETPHARE_KEY_ALIAS` : `streetphare` ;
   - `STREETPHARE_KEY_PASSWORD` : valeur de `keyPassword`.
4. Publier la release suivante (tag `vX.Y.Z`) : le job Android échoue si les
   secrets manquent, et vérifie la signature avant publication.

## Migration pour les installations déjà en place

Une installation existante signée avec un ancien keystore de **debug** ne peut
PAS être mise à jour par un APK signé avec la nouvelle clé release : signature
différente = Android refuse. Il faut donc **une dernière désinstallation
manuelle** (chez les testeurs / utilisateurs actuels) avant d'installer le
premier APK signé avec la clé release.

Ensuite, **toutes** les mises à jour suivantes (même clé + `versionCode`
croissant — le workflow incrémente le numéro de build à chaque release) se font
en place, sans désinstallation, en conservant les données.

## Builds locaux

Avec `android/key.properties` présent, `flutter build apk --release` signe
automatiquement avec la clé de release : un APK local peut alors mettre à jour
une installation issue de GitHub, et inversement (même clé). Sans ce fichier,
le build reste signé debug (avertissement Gradle) et n'est pas publiable comme
mise à jour.
