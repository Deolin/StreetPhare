# Contribuer à StreetPhare 🏮

Merci de votre intérêt pour contribuer à **StreetPhare** — application citoyenne de
cartographie collaborative en temps réel, pensée pour sécuriser les déplacements
piétons lors d'événements et de rassemblements publics.

Ce document fixe la **ligne de conduite** du projet afin que toutes les
contributions restent cohérentes avec l'architecture, les conventions et surtout
les engagements de **sécurité / vie privée** de StreetPhare. Merci de le lire en
entier avant d'ouvrir une issue ou une pull request.

> 📄 À lire aussi : [`README.md`](README.md) (objectif & architecture),
> [`SECURITY.md`](SECURITY.md) (politique de sécurité et RGPD).

---

## 1. Principes non négociables

Ces règles découlent directement de la nature du projet. Aucune contribution ne
sera acceptée si elle les enfreint :

1. **RGPD by design** : StreetPhare ne collecte, ne stocke et ne transmet **aucune
   donnée personnelle identifiable**. Toute fonctionnalité doit préserver
   l'anonymat (UUID éphémères rotatifs, pas de PII).
2. **Aucun SDK de tracking** : l'intégration de Firebase, Crashlytics, Analytics
   ou tout autre traceur tiers est **interdite** (voir `SECURITY.md`, §8).
3. **Offline-first / décentralisé** : le mesh P2P (BLE, Wi-Fi Direct, WebSocket
   relay) reste prioritaire ; le serveur central est **optionnel**. Ne créez pas
   de dépendance qui rendrait l'application inutilisable hors-ligne.
4. **Pas de secret dans le code** : ni clés, ni mots de passe, ni tokens, ni
   `server/.env`. Les secrets serveur passent par variables d'environnement.
5. **Multi-langue** : toute chaîne visible par l'utilisateur doit exister dans les
   **4 langues** (fr, en, nl, de).
6. **Licence** : toute contribution est placée sous **GPLv3** (voir [`LICENSE`](LICENSE)).

---

## 2. Architecture du projet

Le client Flutter suit une architecture **feature-first** :

```text
lib/
├── constants/     # constantes applicatives partagées
├── core/          # auth, cache, config, di, i18n, models, network, router,
│                  #   security, services, theme, utils
├── features/      # splash, start_screen, tutorial, map, reports, alerts,
│                  #   panic, events, geofencing, messaging, routing, admin,
│                  #   bug_report, settings, sandbox, streetmedic, trust_group
├── network/       # P2P (BLE, WebSocket, Wi-Fi Direct, relay), failover, sync
├── services/      # notifications, APK, version, mise à jour GitHub, tuiles…
├── database/      # Hive CE + crypto (AES/HMAC) + politiques TTL/visibilité
├── debug/         # ClientDebugLogger (observabilité locale)
└── l10n/          # fichiers ARB (fr, en, nl, de) + localisations générées
```

Règles de placement :

- Le code **métier** va dans `lib/features/<domaine>/` (en couches `data/`,
  `domain/`, `presentation/` quand pertinent).
- Le code **transverse réutilisable** va dans `lib/core/` ou `lib/services/`.
- Le **réseau P2P** reste dans `lib/network/`.
- Ne créez pas de nouveau dossier racine sans nécessité réelle.

### Stack technique

| Couche | Technologie |
| --- | --- |
| Client | Flutter / Dart (SDK ≥ 3.6.0) |
| Cartographie | `flutter_map` + `latlong2` (tuiles OSM, cache hors-ligne) |
| Routage | GraphHopper 7.0 embarqué (Android) + A*/Dijkstra/SPG (Dart) + OsmAnd |
| Réseau P2P | BLE (`flutter_reactive_ble`), WebSocket (`ws`), Wi-Fi Direct |
| Stockage local | Hive CE, `shared_preferences` |
| Sécurité client | `cryptography` (AES-256-CBC, Ed25519), `flutter_secure_storage` |
| Serveur | Node.js + Express 5 (primary/backup, JWT, rate-limiting) |
| Reverse proxy | Caddy (TLS Let's Encrypt, HSTS) |
| Packaging serveur | `esbuild` + Node SEA |
| CI/CD | GitHub Actions (analyse, tests, builds multi-plateformes, release) |

---

## 3. Prérequis & installation

### Client Flutter

- Flutter **stable** récent (projet validé sur 3.50.x), Dart ≥ 3.6.0.
- Pour les builds Android : **JDK 21** (⚠️ requis par AGP 9.3.x), Android SDK.
- Pour les builds de bureau : toolchains Windows/Linux/macOS (CMake, ninja,
  GTK3, `libsecret-1-dev` sur Linux).

```bash
flutter pub get
flutter run                     # exécution
flutter build apk --release --split-per-abi     # build Android (1 APK par ABI)
flutter build windows --release # build Windows
```

### Serveur Node.js

```bash
cd server
cp .env.example .env            # renseigner MASTER_KEY, JWT_SECRET, ADMIN_HASH
npm install
npm run dev:primary             # primary sur :3000
npm run dev:backup              # backup sur :3001
```

> ⚠️ En production, le serveur **refuse de démarrer** avec les clés par défaut.
> Générez des secrets forts : `openssl rand -hex 32`.

---

## 4. Conventions de code

### Dart / Flutter

- **Analyse stricte** : `flutter analyze` doit rendre **0 issue** (erreurs et
  avertissements). Les règles sont définies dans [`analysis_options.yaml`](analysis_options.yaml)
  (basées sur `flutter_lints` + règles strictes : `unawaited_futures: error`,
  `avoid_print`, `prefer_single_quotes`, `prefer_const_*`, `close_sinks`,
  `always_declare_return_types`, `directives_ordering`, …).
- **Formatage** : `dart format .` (le CI vérifie via
  `dart format --output=none --set-exit-if-changed .`).
- **Logs** : jamais `print()` (règle `avoid_print`). Utilisez `debugPrint` ou
  `ClientDebugLogger.instance.log(...)`.
- **Commentaires** : en **français**, comme le reste du code.
- **Fins de ligne** : **LF** obligatoire (normalisées par `.gitattributes`).
- **Chaînes** : guillemets simples (`prefer_single_quotes`).

### Internationalisation

- Toute chaîne utilisateur va dans `lib/l10n/app_*.arb` (**fr, en, nl, de**).
- Après modification d'un ARB : **`node scripts/dev.mjs l10n`** (ou
  `flutter gen-l10n && dart format lib/l10n` — le générateur n'applique pas
  `dart format`, sans quoi la CI échoue). Détails : [`docs/I18N.md`](docs/I18N.md).

### JavaScript / serveur

- **Lint** : `cd server && npm run lint` (ESLint 10, config `server/eslint.config.js`,
  règles minimales : `no-undef`, `no-unused-vars`, `no-eval`, `eqeqeq`…).
- Garder la structure `server/src/` existante (auth, mesh, sync…).
- Aucun secret en dur ; tout passe par `.env`.

---

## 5. Tests & analyse statique

Avant d'ouvrir une PR, vérifiez au minimum (commandes **cross-platform**,
identiques sous Windows / Linux / macOS) :

```bash
node scripts/dev.mjs check      # format + flutter analyze + branding
node scripts/dev.mjs test       # flutter test
node scripts/dev.mjs server:lint
node scripts/dev.mjs server:test
# … ou tout d'un coup, comme la CI :
node scripts/dev.mjs ci
```

Équivalents « à la main » (ce que fait `dev.mjs`) :

```bash
bash scripts/check_dart_sdk.sh          # SDK Dart compatible avec environment: sdk: (bash)
dart format --output=none --set-exit-if-changed lib test
flutter analyze
flutter test --coverage && node scripts/check_coverage.mjs 18   # cliquet de couverture
node scripts/sync_branding.js --check   # cohérence du branding (le cas échéant)
```

- Si vous touchez au **serveur** : `cd server && npm run lint && npm test`
  (tests `node --test`, sans accès réseau — exécutés par le job `server-tests`
  de `ci.yml`).
- Si vous touchez aux **scripts** (`scripts/*.sh`, `*.js`, `*.ps1`) ou aux
  **workflows** : le job `scripts-lint` de `ci.yml` vérifie leur syntaxe
  (`bash -n`, `node --check`, parseur PowerShell, YAML).
- Les tests utilisent **`mocktail`** (voir `test/`).
- La couverture de tests est encore faible sur les couches critiques
  (`network/`, `routing/`, `database/`) : toute contribution sur ces couches doit
  être **accompagnée de tests**.

---

## 6. Git : branches, commits, tags

### Branches

Le dépôt utilise des branches **par plateforme/domaine** :

| Branche | Usage |
| --- | --- |
| `main` | branche principale — **seule branche déclenchant la CI** (`ci.yml`, `static.yml`) |
| `android` / `ios` | branches de travail par plateforme (aucun workflow CI dédié) |
| `Alpha1` | ancienne lignée conservée pour référence |

Flux recommandé :

1. Créez une branche descriptive : `feature/…` ou `fix/…`.
2. Ouvrez une **pull request** vers `main` (ou la branche plateforme concernée).
3. La CI (`ci.yml`) doit être verte (analyse + tests + format + branding).

### Commits

Gardez des commits **petits et atomiques**, avec un message clair. Exemples de
style déjà utilisés :

```text
fix(android): forcer compileSdk 36 sur reactive_ble_mobile en CI
chore: automatisation des releases GitHub
docs: documenter le processus de publication
```

### Tags de version (⚠️ important)

Les releases sont **uniquement** déclenchées par un tag au format **`vX.Y.Z`**
(ex. `v2.3.0`). C'est ce format qu'attend le gestionnaire de mises à jour de
l'application (`GithubUpdateService`). N'utilisez **pas** d'autre format.

---

## 7. CI/CD & publication d'une release

Workflows GitHub Actions :

| Workflow | Déclencheur | Rôle |
| --- | --- | --- |
| `ci.yml` | push/PR sur `main` | contrainte SDK Dart, format, analyse et tests Flutter, branding, tests serveur (`server/`), lint des scripts et des workflows |
| `release.yml` | tag `v*` (ou manuel) | construit les exécutables **Windows / Linux / Android (APK + AAB)** et crée la release GitHub |
| `static.yml` | push sur `main` (ou manuel) | construit l'application **Flutter Web** (`flutter build web --release`) et la déploie sur GitHub Pages |
| `verify-signing.yml` | manuel (`workflow_dispatch`) | vérifie les 4 secrets de signature Android et l'empreinte de la clé de release |

> La résolution de version des jobs de build de `release.yml` (tag poussé ou
> input `version` → `scripts/set_version.sh` → tag `v<version>`) est factorisée
> dans l'action composite `.github/actions/set-version/action.yml`.
>
> **Release sans version explicite** (`workflow_dispatch` avec `version` vide ou
> `0.0.0`) : `scripts/set_version.sh` incrémente la version **mineure** de
> `pubspec.yaml` de 1 (patch remis à 0, suffixe pré-release conservé —
> `0.6.1-alpha` → `0.7.0-alpha`). Une release est donc toujours une **nouvelle
> version**, jamais un rebuild de la version déjà publiée.
>
> Le job `release` **commite et pousse** ensuite cette version sur la branche par
> défaut (`chore(release): vX.Y.Z (pubspec X.Y.Z+N)`) avant de créer la release
> (le tag pointe sur ce commit). Le commit est ignoré si `pubspec.yaml` porte
> déjà la version — cas d'un tag poussé par `scripts/release.ps1`. `pubspec.yaml`
> reste ainsi la source de vérité de la version publiée.

> Il n'existe **pas** de workflow de build par plateforme : les builds Android,
> Windows et Linux sont tous produits par `release.yml` (déclenché par un tag).

### Publier une version

Depuis un poste de travail :

```powershell
# Bumper la version et pousser le tag (déclenche release.yml)
powershell -ExecutionPolicy Bypass -File scripts/release.ps1 -Bump patch

# … ou forcer une version précise
powershell -ExecutionPolicy Bypass -File scripts/release.ps1 -Version 2.3.0
```

Le script met à jour `pubspec.yaml` (version + numéro de build), commite, crée le
tag `vX.Y.Z` et le pousse. GitHub Actions construit alors **Windows (EXE)**,
**Linux (tar.gz)** et **Android (APK + AAB)** puis publie la release.

### Nouveautés affichées après mise à jour (changelog)

Avant de publier, ajoutez une entrée **en tête** de
`AppChangelog.entries` (`lib/core/changelog/app_changelog.dart`) :

- `version` = la version de `pubspec.yaml` **sans** le `+build` (ex. `0.6.2-alpha`) ;
- `highlights` = les points clés dans les **4 langues** (`fr`, `en`, `nl`, `de`).

Le panneau « Nouveautés » (`WhatsNewService`) est alors affiché **une seule fois**
au premier lancement suivant la mise à jour (version mémorisée dans
`streetphare_whats_new_seen_version`). Une version sans entrée est simplement
mémorisée, sans panneau. Le test `test/whats_new_service_test.dart` échoue si une
langue manque ou si une puce est vide.

---

## 8. Sécurité & vie privée

StreetPhare est conçu en **RGPD by design**. Lisez [`SECURITY.md`](SECURITY.md)
avant de toucher à toute logique réseau, chiffrement, identité ou persistance.

Points essentiels :

- **Anonymat** : UUID éphémères rotatifs (`Random.secure`), aucune donnée personnelle.
- **Confidentialité** : chiffrement de bout en bout AES-256-CBC + HMAC-SHA256.
- **Intégrité** : signatures Ed25519, vérification HMAC.
- **Durée limitée** : TTL stricts par type d'alerte, droit à l'oubli (purge Hive).
- **Kill switch** : désactivation à distance en cas de compromission.

**Interdits** : tout SDK de tracking, toute télémétrie, tout log d'UUID/position,
tout stockage de PII.

### Signaler une vulnérabilité

**N'ouvrez PAS d'issue publique.** Utilisez :

1. L'onglet **Security → Advisories → Report a vulnerability** du dépôt GitHub ; ou
2. `security@streetphare.be`.

---

## 9. Contraintes techniques à ne pas casser (anti-dérive)

Certaines valeurs sont le fruit de compromis documentés. **Ne les modifiez pas
sans validation explicite** :

### Build Android

- **AGP 9.5.3**, **Gradle 9.9.4**, **Kotlin via Built-in Kotlin d'AGP**
  (`android.builtInKotlin=true`). Le projet `:app` **ne doit pas** appliquer
  `org.jetbrains.kotlin.android` (KGP) : ce plugin est incompatible AGP 9 et son
  support sera retiré par Flutter. `kotlin { compilerOptions { jvmTarget } }`
  reste utilisé pour la cible JVM.
- **JDK 21** requis (le lint/R8 d'AGP 9.3 exige des API Java 21).
- `android.newDsl=false` conservé : des plugins tiers (dont
  `com.google.protobuf` 0.9.4, utilisé par `reactive_ble_mobile` 5.6.0)
  s'appuient encore sur les anciens types de DSL.
- Metaspace Gradle à **2048m** (`android/gradle.properties`) : ne pas réduire,
  sous peine d'`OutOfMemoryError: Metaspace`.

### Dépendances épinglées (`pubspec.yaml`)

Les `dependency_overrides` suivants ne doivent **pas être retirés** sans test
complet :

```yaml
dependency_overrides:
  shared_preferences_android: 2.4.27   # évite la migration Pigeon/JNI (incompatible AGP 9 / R8)
```

> `reactive_ble_mobile` n'est plus épinglé en 5.5.0 : la **5.6.0** est requise
> (elle supporte le Built-in Kotlin / AGP 9 / SDK 37 et déclare `compileSdk 37`,
> ce qui rend inutile l'ancien patch CI `scripts/patch_reactive_blemobile.sh`,
> supprimé). Ne pas redescendre en 5.5.0 (elle applique KGP → casse le build
> avec `android.builtInKotlin=true`).

---

## 10. Signaler un bug (non sécurité)

- Ouvrez une **issue GitHub** en décrivant : version de l'app, plateforme, étapes
  de reproduction, comportement attendu vs observé, captures/logs.
- Étiquetez correctement (bug, enhancement, …).

---

## 11. Licence

StreetPhare est distribué sous **GPLv3** (voir [`LICENSE`](LICENSE)). En
contribuant, vous acceptez que vos contributions soient placées sous cette licence.
