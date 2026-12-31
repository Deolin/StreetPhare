# 💡 StreetPhare

**Application citoyenne de cartographie collaborative en temps réel**, pensée pour **sécuriser les déplacements piétons** lors d'événements et de rassemblements publics (manifestations, festivals, etc.).

Open source (GPLv3) · Multi-plateforme (Android, iOS, Windows, Linux, macOS, Web).

Soutenez-moi via [![ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/L8X321888R)

---

## 🎯 Objectif

StreetPhare permet aux participants d'un événement de :

- **Signaler des dangers** (barrages, policiers, nasses, autopompes, dangers, groupes de casseurs…) et recevoir les signalements **validés par consensus**.
- Calculer des **itinéraires piétons « safe »** en évitant ou pondérant les zones dangereuses.
- Déclencher des **alertes PANIC** individuelles ou collectives.
- Fonctionner en **offline-first / décentralisé** : mesh P2P (BLE, Wi-Fi Direct, WebSocket relay) prioritaire, serveur central **optionnel**.
- Garantir l'**anonymat et le respect du RGPD** (aucune donnée personnelle, UUID éphémères rotatifs, chiffrement de bout en bout, TTL stricts, droit à l'oubli, kill switch).

---

## 🏗️ Architecture

Le client suit une architecture **feature-first**, organisée en couches :

```text
lib/
├── constants/     # constantes applicatives partagées
├── core/          # auth, cache, config, di, i18n, models, network, router,
│                  #   security, services, theme, utils
├── features/      # splash, start_screen, tutorial, map, reports, alerts,
│                  #   panic, events, geofencing, messaging, routing, admin,
│                  #   bug_report, settings, sandbox, streetmedic, trust_group
├── network/       # P2P (BLE, WebSocket, Wi-Fi Direct, relay), failover, sync
├── services/      # notifications, APK, version, tuiles, permissions,
│                  #   tâche de premier plan
├── database/      # Hive + crypto (AES/HMAC) + politiques TTL/visibilité
├── debug/         # ClientDebugLogger (observabilité locale)
└── l10n/          # fr, en, nl, de (fichiers ARB générés)
```

### Stack technique

| Couche | Technologie |
| --- | --- |
| **Client** | Flutter / Dart (SDK ≥ 3.6.0) |
| **Cartographie** | `flutter_map` + `latlong2` (tuiles OpenStreetMap, cache hors-ligne) |
| **Routage** | GraphHopper 7.0 embarqué (Android) + A*/Dijkstra/SPG (Dart) + OsmAnd |
| **Réseau P2P** | BLE (`flutter_reactive_ble`), **Wi-Fi Direct natif Android** (`WifiP2pManager` + TCP, sans point d'accès), Wi-Fi LAN multicast (même réseau IP), relais WebSocket (`ws`) |
| **Stockage local** | Hive CE, `shared_preferences` |
| **Sécurité client** | `cryptography` (AES-256-CBC, Ed25519), `flutter_secure_storage` (Keystore/Keychain OS) |
| **Notifications** | `flutter_local_notifications`, `flutter_foreground_task` |
| **Scan QR** | `mobile_scanner` (MLKit) |
| **Serveur** | Node.js + Express 5 (primary/backup, JWT, rate-limiting) |
| **Reverse proxy** | Caddy (TLS Let's Encrypt, HSTS) |
| **Packaging serveur** | `esbuild` + Node SEA (exécutable autonome) |
| **CI/CD** | GitHub Actions : `ci.yml` (contrainte SDK Dart, format, analyse, tests Flutter + serveur, lint scripts/workflows, branding), `release.yml` (builds Windows/Linux/Android, analyse antivirus ClamAV/VirusTotal, empreintes SHA-256, release GitHub), `static.yml` (site vitrine sur Pages), `verify-signing.yml` (secrets et empreinte de la clé de signature Android) |

### Infrastructure réseau

```text
[Client Flutter Android]
    ├──▶ wss://streetphare.ddns.net/mesh      (WebSocket mesh → Caddy → Node.js :3000)
    ├──▶ https://streetphare.ddns.net/api/*   (API REST → Caddy → Node.js :3000)
    └──▶ https://streetphare.ddns.net:3001/*  (Backup → Caddy → Node.js :3001)

[Caddy — TLS termination, HSTS]
    ├── :443   → 127.0.0.1:3000  (Primary Node.js)
    ├── :3001  → 127.0.0.1:3001  (Backup Node.js)
    └── :4000  → 127.0.0.1:4000  (Dashboard admin)

[Mesh P2P hors-ligne]  BLE / Wi-Fi Direct / relay WebSocket (serveur optionnel)
```

## ✨ Fonctionnalités

| Domaine | Fonctionnalités |
| --- | --- |
| **Onboarding** | Splash + cache 24 h, écran d'accueil, **manuel d'utilisation intégré** (une fiche par fonction : à quoi ça sert, comment faire, à éviter), message de bienvenue aléatoire au démarrage (3 s, ton adapté à l'usage : première visite, retour rapide, habitude, absence) |
| **Carte** | Carte OSM interactive, couche « safe route », marqueur de cap, tuiles hors-ligne |
| **Signalements** | 9 types (barrages, gaz lacrymogènes, policiers, Zone Safe…), alertes avec TTL, validation par consensus (anti-spam) |
| **Panic** | Alerte PANIC individuelle & collective (agrégation par proximité), contacts d'urgence, **effacement d'urgence** (contacts, amis, messages, photos, journal + coupure réseau) |
| **Street-Medic** | Appel du street-medic le plus proche, missions d'intervention, suivi du blessé, alerte 112, partage de position |
| **Événements** | Catalogue d'événements, scan QR d'entrée, géorepérage |
| **Messagerie** | Messagerie P2P (Hive), fils de discussion, blocage d'utilisateurs |
| **Groupe de confiance** | Suivi de position entre amis avec consentement, demandes en attente, effacement d'urgence |
| **Routage** | A*/Dijkstra, graphe SPG, map matching, GraphHopper embarqué, OsmAnd, zones d'évitement |
| **Admin** | Dashboard + carte administrateur (validation des signalements) |
| **Divers** | Rapport de crash offline-first, paramètres, thème clair/sombre, accessibilité, 4 langues, panneau « Nouveautés » (affiché une fois après une mise à jour) |

---

## 🚀 Démarrage

### Client Flutter

```bash
flutter pub get
flutter run          # ou : flutter build apk --release --split-per-abi
```

> `--split-per-abi` (utilisé aussi par la CI de release) produit un APK par
> architecture : ~28 Mo pour `arm64-v8a`, contre ~80 Mo pour un APK universel
> embarquant les 3 ABI (dont `x86_64`, réservé aux émulateurs).

### Serveur Node.js

```bash
cd server
cp .env.example .env          # puis renseignez MASTER_KEY, JWT_SECRET, ADMIN_HASH
npm install
npm run dev:primary           # primary sur :3000
npm run dev:backup            # backup sur :3001
```

> ⚠️ En production, le serveur **refuse de démarrer** avec les clés par défaut
> (voir `server/src/config.js`). Générez des secrets forts :
> `openssl rand -hex 32`.

### Build serveur autonome (Node SEA)

```bash
cd server
npm run build:all             # produit streetphare-primary.exe / -backup.exe
```

### Publier une release (mise à jour automatique des clients)

Quand un tag de release `vX.Y.Z` est poussé, le workflow
`.github/workflows/release.yml` construit automatiquement les exécutables
(Windows EXE, Linux tar.gz, Android APK + AAB) et les publie en tant que
**release GitHub** (non-draft, non-prerelease).

Le gestionnaire de mises à jour embarqué
(`lib/services/github_update_service.dart`) interroge au démarrage la **liste**
des releases — `GET /repos/Deolin/StreetPhare/releases?per_page=100` — et non
`/releases/latest` : cet endpoint exclut les pré-releases (alpha/beta/rc). Il
retient la release non-draft dont le tag sémantique `vX.Y.Z[-pre]` est le plus
élevé, et, si elle est plus récente que la version installée, prévient
l'utilisateur (dialogue + redirection vers la page de la release GitHub).

Pour déclencher une release depuis un poste de travail :

```powershell
# 1. Bumper la version (patch par défaut conseillé) et pousser le tag
powershell -ExecutionPolicy Bypass -File scripts/release.ps1 -Bump patch

# … ou forcer une version précise
powershell -ExecutionPolicy Bypass -File scripts/release.ps1 -Version 2.3.0
```

Le script met à jour `pubspec.yaml` (version + numéro de build), commit, crée le
tag `vX.Y.Z` et le pousse. Le build et la création de la release se font ensuite
sur GitHub Actions :
<https://github.com/Deolin/StreetPhare/actions/workflows/release.yml>.

> 🖱️ **Déclenchement manuel** (Actions → « StreetPhare — Release (exécutables) » →
> *Run workflow*) : si le champ `version` est laissé **vide** ou à `0.0.0`, le
> workflow incrémente automatiquement la **version mineure** de `pubspec.yaml`
> de 1 (patch remis à 0, suffixe pré-release conservé) : `0.6.1-alpha` →
> `0.7.0-alpha`. Une release publiée est donc **toujours une nouvelle version**,
> jamais un rebuild de la version déjà publiée. Règle implémentée par
> `scripts/set_version.sh` (option `--bump minor` par défaut).
>
> 💾 La version retenue est ensuite **committée automatiquement** sur la branche
> par défaut (`chore(release): vX.Y.Z (pubspec X.Y.Z+N)`) **avant** la création
> de la release : le tag créé pointe sur ce commit et la release suivante repart
> de cette base (`0.7.0-alpha` → `0.8.0-alpha`). Le commit n'est pas recréé si
> `pubspec.yaml` porte déjà la version (cas d'un tag poussé via
> `scripts/release.ps1`, qui a déjà commité la montée de version).

> ⚠️ Utilisez toujours des tags au format `vX.Y.Z` (ex : `v2.3.0`) : c'est le
> format attendu par le gestionnaire de mises à jour de l'application.
> Le suffixe pré-release reste en **minuscules** (`v0.6.1-alpha`, pas `v0.6.1-Alpha`) :
> la comparaison de versions de l'application est sensible à la casse.

> 📌 **Sources de vérité des versions** : `pubspec.yaml` (`version:`) pour le
> client Flutter, `server/package.json` (`version`) pour le serveur Node.js.
> Aucun autre numéro de version (ex. l'ancien libellé « v3.3.x ») ne doit être
> utilisé dans la documentation, le `Caddyfile` ou les scripts.

Les artefacts publiés suivent la nomenclature
`streetphare-<tag>-<os>-<arch>.<ext>` (ex. `streetphare-v0.6.0-alpha-android-arm64.apk`,
`streetphare-v0.6.0-alpha-windows-x64.zip`, `streetphare-v0.6.0-alpha-linux-x64.tar.gz`,
`streetphare-v0.6.0-alpha-android.aab`).

### 🛡️ Vérifier un téléchargement (antivirus, SHA-256, provenance)

Chaque release est **analysée automatiquement avant publication** (job
`release` de `.github/workflows/release.yml`) :

| Contrôle | Outil | Coût | Condition |
| --- | --- | --- | --- |
| Antivirus | **ClamAV** (base virale quotidienne) | gratuit, sans clé | toujours exécuté |
| ~70 moteurs | **VirusTotal** (Defender, ESET, Kaspersky…) | API publique gratuite | secret `VIRUSTOTAL_API_KEY` |
| Intégrité | **SHA-256** de chaque fichier | gratuit | toujours exécuté |
| Provenance | **Attestation GitHub** (SLSA, signature Sigstore/OIDC) | gratuit (dépôt public) | toujours exécuté |

Le résultat est visible par tous, directement dans les notes de la release
(section « 🛡️ Analyse antivirus », avec un lien vers le rapport VirusTotal de
chaque fichier) et dans deux assets : `antivirus-report.txt` (détail par
fichier, versions du moteur et de la base virale) et `SHA256SUMS.txt`.

Vérifier qu'un fichier téléchargé est intact :

```powershell
# Windows (PowerShell) — comparer avec la ligne correspondante de SHA256SUMS.txt
Get-FileHash .\streetphare-v0.8.0-alpha-windows-x64.zip -Algorithm SHA256
```

```bash
# Linux / macOS — vérification automatique de tous les fichiers du dossier
sha256sum -c SHA256SUMS.txt --ignore-missing
```

Vérifier que le fichier provient bien du workflow officiel (attestation de
provenance, gratuite sur dépôt public) — nécessite la [GitHub CLI](https://cli.github.com/) :

```bash
# Le fichier a été construit par .github/workflows/release.yml de ce dépôt
gh attestation verify streetphare-v0.8.0-alpha-windows-x64.zip \
  --repo Deolin/StreetPhare \
  --signer-workflow Deolin/StreetPhare/.github/workflows/release.yml
```

> 🔏 L'attestation est un reçu SLSA signé par un certificat Sigstore éphémère
> (OIDC GitHub, aucune clé à gérer) : elle lie l'empreinte du fichier au commit,
> au tag et au workflow qui l'ont produit. Elle est publiée **avant** la release
> (une release n'est créée que si ses fichiers sont attestés) et attachée au
> dépôt — consultable dans l'onglet *Actions* (résumé du run) ou via
> `gh attestation verify`.

> ⚙️ **Activer VirusTotal** (facultatif) : créer une clé gratuite sur
> <https://www.virustotal.com/gui/my-apikey>, puis l'enregistrer dans
> *Settings → Secrets and variables → Actions → New repository secret* sous le
> nom `VIRUSTOTAL_API_KEY`. Sans ce secret, seul ClamAV est exécuté — le rapport
> l'indique explicitement. ⚠️ Un fichier soumis à VirusTotal rejoint son jeu de
> données public (acceptable pour des binaires déjà publiés en release).
>
> 🚦 Une détection ClamAV (ou ≥ 3 moteurs « malicious » sur VirusTotal)
> **bloque la publication** ; une panne de miroir / de base virale ne la bloque
> pas (le rapport mentionne alors « analyse non exécutée »).

> 🔐 **Signature Android** : pour que les mises à jour Android s'installent
> **en place** (sans désinstallation), toutes les releases doivent être signées
> avec la **même clé release**. La clé est générée une fois via
> `scripts/generate_release_keystore.ps1` et fournie au workflow par les secrets
> `STREETPHARE_KEYSTORE_BASE64`, `STREETPHARE_KEYSTORE_PASSWORD`,
> `STREETPHARE_KEY_ALIAS`, `STREETPHARE_KEY_PASSWORD`.
> Voir **[docs/SIGNING.md](docs/SIGNING.md)**.

### Versionner localement (sans publier de release)

Pour travailler en local tout en gardant une version cohérente (et éviter que
l'app affiche « mise à jour disponible » alors que la version compilée ici est
la plus récente), utilisez le script de versionnement local :

```powershell
# Incrémente le patch (0.5.1-alpha -> 0.5.2-alpha) et le numéro de build
powershell -ExecutionPolicy Bypass -File scripts/bump_version.ps1 -Bump patch

# … ou force une version précise
powershell -ExecutionPolicy Bypass -File scripts/bump_version.ps1 -Version 0.5.2-alpha

# … avec commit et tag locaux (sans pousser)
powershell -ExecutionPolicy Bypass -File scripts/bump_version.ps1 -Bump patch -Commit -Tag
```

Ce script met à jour uniquement `pubspec.yaml` (version + numéro de build), sans
pousser sur GitHub par défaut. Le tag n'est créé que si vous ajoutez `-Tag`, et
la release GitHub n'est déclenchée que si vous ajoutez `-Push` (ou si vous
passez par `scripts/release.ps1`).

---

## 🔒 Sécurité & vie privée

- **Anonymat** : UUID éphémères rotatifs (`Random.secure`), aucune donnée personnelle.
- **Confidentialité** : chiffrement de bout en bout AES-256-CBC + HMAC-SHA256.
- **Intégrité** : signatures Ed25519, vérification HMAC.
- **Durée limitée** : TTL stricts par type d'alerte (1 min → 24 h), droit à l'oubli (purge Hive).
- **Kill switch** : `GET /api/version/check` renvoie la version minimale
  acceptée (`min_required`) ; en dessous, l'application affiche un dialogue non
  fermable et coupe ses émissions réseau (réglable à chaud dans l'admin, voir
  `server/README.md`).
- **Serveur** : `helmet`, `express-rate-limit`, JWT + RBAC, TLS/HSTS via Caddy.

> 📄 Voir `SECURITY.md` pour la politique de sécurité détaillée.

---

## 📚 Documentation

| Document | Contenu |
| --- | --- |
| [`docs/README.md`](docs/README.md) | **Index de toute la documentation** (documents vivants + archives) |
| [`SECURITY.md`](SECURITY.md) | Politique de sécurité et modèle de menace |
| [`CONTRIBUTING.md`](CONTRIBUTING.md) | Conventions et workflow de contribution |
| [`server/README.md`](server/README.md) | API, configuration et déploiement du serveur |
| [`docs/SIGNING.md`](docs/SIGNING.md) | Clé de signature Android (mises à jour en place) |
| [`docs/AUDIT_TECHNIQUE_2026-12-30.md`](docs/AUDIT_TECHNIQUE_2026-12-30.md) | Dernier audit technique + plan d'action suivi |

---

## 📦 Plateformes

| Plateforme | Statut |
| --- | --- |
| Android | ✅ (routage GraphHopper embarqué, P2P BLE) |
| iOS | ✅ Bientôt disponible |
| Windows / Linux / macOS | ✅ (cartographie en ligne) |
| Web | ✅ (application Flutter Web hébergée sur GitHub Pages — <https://deolin.github.io/StreetPhare/>) |

---

## 📜 Licence

Application open source — voir le fichier `LICENSE` (GPLv3).

> GraphHopper Core et les composants tiers sont distribués sous leurs licences respectives (Apache 2.0, ODbL pour les données OSM).
