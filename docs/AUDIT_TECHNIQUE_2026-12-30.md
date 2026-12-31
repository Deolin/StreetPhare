# Audit technique StreetPhare — 30/12/2026

> Périmètre : client Flutter (`lib/`, `test/`, `android/`), serveur Node.js (`server/`),
> site vitrine (`web_vitrine/`), CI (`.github/`), outillage (`scripts/`, `.vscode/`) et documentation.
> Toutes les mesures ci-dessous ont été exécutées sur le dépôt local (analyse statique, formatage,
> tests, `npm audit`, `pub outdated`), sur l'état du dépôt au **commit `ef75a588`**.
> Les constats de sécurité ont été revérifiés après le merge de la PR Dependabot #49 : ils tiennent
> tous (seules les plages `nodemon`/`nodemailer` ont été légèrement relevées).

---

## 0. État des lieux vérifié

| Contrôle | Commande | Résultat |
| --- | --- | --- |
| Analyse statique client | `flutter analyze` | ✅ **0 problème** (166 fichiers, ~59 400 lignes) |
| Formatage | `dart format --set-exit-if-changed lib test` | ✅ 0 fichier à reformater (218 fichiers) |
| Tests client | `flutter test` | ✅ **532 tests passés** (52 fichiers, ~8 950 lignes) |
| Tests serveur | `npm test` (`node --test`) | ✅ **83 tests passés** (9 fichiers) — **122** après ajout de `test/auth_middleware.test.js` (12), `test/rate_limits.test.js` (5), `test/http_hardening.test.js` (11) et `test/identity_auth.test.js` (11) |
| Audit dépendances serveur | `npm audit` | 🟠 2 vulnérabilités *moderate* (`pm2` → `semver`, dev uniquement) — **✅ 0 vulnérabilité après l'étape 5** |
| Dépendances serveur obsolètes | `npm outdated` | 🟡 `node-cron` 4.6.2→4.7.0, `nodemailer` 11.4.0→11.4.1, `nodemon` 3.1.14→3.1.15 — **✅ à jour après l'étape 5** (`npm outdated` vide) |
| Dépendances client obsolètes | `flutter pub outdated` | 🟡 `hive_ce` 2.26.7→2.28.1, `hive_ce_flutter` 2.6.4→2.8.0, `hive_ce_generator` 1.13.2→1.13.3, `flutter_svg` 2.5.1→2.6.0, `wakelock_plus` 1.8.0→1.8.2 — **✅ 5 paquets mis à jour après l'étape 5** (`flutter_svg`/`wakelock_plus` restent bloqués par des contraintes transitives) |
| Secrets versionnés | `git ls-files` | ✅ `server/.env`, `server/data/` et `web_vitrine/*_submissions` ne sont **pas** suivis |
| TODO/FIXME/HACK | recherche sensible à la casse | ✅ **0** (les 104 occurrences d'une recherche insensible étaient des faux positifs `toDouble`/`FixMeasuredAt`) |

**Tailles** : client ≈ 59 400 lignes Dart / 166 fichiers ; serveur ≈ 10 000 lignes JS (src) ;
tests ≈ 10 400 lignes cumulées. Ratio tests/production ≈ 1:7 — correct pour la logique métier,
faible sur l'UI (aucun test de widget sur les écrans les plus lourds).

---

## 1. Sécurité

### 1.1 🔴 JWT accepté dans l'URL (`?token=`) → fuite de jetons dans les logs

`server/src/auth/rbac.js:52-54` accepte le jeton d'authentification en paramètre de requête :

```js
if (!token && req.query && req.query.token) {
  token = req.query.token;
}
```

Or **chaque** requête est journalisée avec son URL complète :
`server/src/primary.js:106` (`req.originalUrl`), `morgan` (ligne 120), et le log d'accès Caddy
(`Caddyfile:119`, format JSON incluant l'URI). Un jeton administrateur (8 h de validité, rôle
`superadmin`) se retrouve donc en clair dans `/var/log/caddy/*.log` et `logs/primary-out.log`,
fichiers partagés/basculés/archivés.

**Correctif** (5 min, sans régression fonctionnelle connue) : supprimer ce repli, le client
envoyant déjà `Authorization: Bearer …` ; pour le WebSocket, lire le jeton dans le premier
message ou dans l'en-tête `Sec-WebSocket-Protocol` (déjà implémenté via `verifyWsToken`).

```js
// server/src/auth/rbac.js — à retirer
// if (!token && req.query && req.query.token) { token = req.query.token; }
```

Recommandations complémentaires : ne jamais logger la query des routes `/api/auth/*`
(elider `token=`), et réduire `JWT_EXPIRES_IN` par défaut (`8h` → `2h`) pour les rôles admin.

**✅ Appliqué le 30/12/2026** :
- `rbac.js` : le repli `?token=` est supprimé ; seul `Authorization: Bearer …` est accepté
  (le handshake WebSocket conserve la lecture de l'URL, un navigateur ne pouvant pas définir
  d'en-tête lors d'un `upgrade`) ;
- nouveau module `server/src/httpLogger.js` : `redactUrl()` remplace `?token=…` par `token=***`
  — utilisé par le logger maison, par `morgan` (token `:url-safe`), par la ligne `[UPGRADE]`
  de `primary.js`, par les handlers `RATELIMIT` et par les logs `AUTH` de `rbac.js` ;
  le bloc dupliqué `primary.js` / `backup.js` est remplacé par un appel unique
  `installHttpLogging(app)` (format identique sur les deux serveurs) ;
- `server/Caddyfile` : les journaux d'accès passent par `format filter { wrap json fields { request>uri query { replace token *** } } }` (validé avec `caddy validate` puis vérifié en conditions réelles : `"uri":"/admin-ws?token=%2A%2A%2A&x=1"`) ;
- tests : `server/test/auth_middleware.test.js` (12 tests) — jeton en query refusé (401),
  Bearer accepté, jeton forgé refusé (403), `verifyWsToken` inchangé, masquage effectif des
  deux loggers (dont un test bout en bout via un serveur HTTP jetable).

**Reste à faire (suivi)** : le JWT admin transite toujours en query string lors du handshake
`/admin-ws`. Il n'est plus journalisé, mais reste visible dans l'historique du navigateur et
dans le `Referer` éventuel. Solution cible : passer le jeton par le sous-protocole WebSocket
(`Sec-WebSocket-Protocol: bearer.<jwt>`) ou par un ticket court à usage unique échangé sur
`/api/auth/ws-ticket` ; les logs ne contiendront alors plus aucun jeton du tout.
⚠️ Les serveurs actuellement en fonctionnement (Caddy PID 12528, Backup PID 16364) exécutent
encore l'ancien code : un redémarrage est nécessaire pour activer le correctif.

### 1.2 🔴 Quotas anti-abus contournables (clé de rate-limit fournie par le client)

`server/src/routes/api.js:37-46` dérive la clé de quota de `body.userId` / `body.peerId` /
`x-user-id` — valeurs **entièrement contrôlées par l'appelant** :

```js
const uid = body.userId || body.peerId || headers['x-user-id'] || headers['x-peer-id'];
if (uid && ...) return `u:${uid.trim()}`;
```

Un script qui fait tourner un `userId` aléatoire à chaque requête n'est jamais limité
(le limiteur global de `primary.js:124-156` utilise la même fonction). Les limites
« 3 signalements / 5 min », « 5 soumissions / 15 min » et « 30 messages / min » sont donc
décoratives contre un client malveillant.

Piste initiale envisagée (insuffisante telle quelle, voir la nuance ci-dessous) : composer la clé
IP **+** identifiant.

```js
// ⚠️ Piste NON retenue seule — conservée pour mémoire
function naiveUserKey(req) {
  const uid = (req.body?.userId || req.body?.peerId || req.headers['x-user-id'] || '').trim();
  const ip = ipKeyGenerator(req.ip);
  return uid ? `u:${uid}|ip:${ip}` : `ip:${ip}`;
}
```

Solution alternative (non implémentée, à garder comme cible long terme) : exiger un jeton
éphémère signé par le serveur.

```js
function userKeyGenerator(req) {
  const uid = (req.body?.userId || req.body?.peerId || req.headers['x-user-id'] || req.headers['x-peer-id'] || '').trim();
  const ip = ipKeyGenerator(req.ip);
  return uid ? `u:${uid}|ip:${ip}` : `ip:${ip}`;
}
```

> ⚠️ **Nuance découverte à l'implémentation** : composer `uid + IP` dans une seule clé ne suffit
> pas. L'identifiant étant fourni par le client, un script qui tire un `userId` neuf à chaque
> requête obtient **une clé différente à chaque fois** → compteur remis à zéro → quota toujours
> contourné. Il faut donc **deux couches** : le quota par identité (équité derrière un NAT) **et**
> un plafond par IP (borne absolue). C'est ce qui a été implémenté ci-dessous.

**✅ Appliqué le 30/12/2026** :
- nouveau module `server/src/middleware/rateLimits.js` : `userKeyGenerator` (inchangé),
  `ipKey`, `createIpCeilingLimiter`, et les trois paires de limiteurs
  (`report*`, `eventSubmit*`, `message*`) déplacées depuis `routes/api.js` — qui n'importe plus
  directement `express-rate-limit` (`primary.js` et `backup.js` importent désormais le module :
  plus d'import croisé route → serveur) ;
- **chaque route anti-abus est protégée par les deux couches** : `/api/alerts`,
  `/api/panic/collective`, `/api/sync-push`, `/api/events/submit`, le limiteur global
  (`primary.js` + `backup.js`) et le proxy de tuiles (`/tiles/:z/:x/:y.png`) ;
- le plafond par IP vaut `RATE_LIMIT_IP_MULTIPLIER` (défaut **×10**) fois le quota par identité :
  ex. signalements 3/5 min par personne → **30/5 min par IP**, toutes identités confondues.
  Paramétrable via `RATE_LIMIT_IP_MULTIPLIER` (`config.js` + `.env.example`) ;
- réponse du plafond : même message qu'avant + champ additif `code: 'IP_RATE_LIMITED'`
  (le client ignore les champs inconnus) ; côté serveur, ligne `RATELIMIT` dédiée
  (« Plafond IP atteint ») pour distinguer les deux causes dans les journaux ;
- tests : `server/test/rate_limits.test.js` (5 tests) — clés (`u:`/`ip:`), normalisation IPv6,
  **équité** (alice bloquée à sa 4e requête, bob passe depuis la même IP) et surtout
  **rotation d'identifiants** : 3 requêtes avec des `userId` neufs passent, la 4e est refusée
  par le plafond ;
- vérifié en conditions réelles : `npm test` → **100/100**, démarrage de `primary.js` + requêtes
  (`/api/ping`, `/api/version/check`, `/admin` en 200), **aucun `ValidationError`**
  d'`express-rate-limit` dans les journaux.

**Effet de bord voulu** : un même utilisateur qui change d'IP (4G → Wi-Fi) repart avec un quota
par identité neuf, mais reste borné par le plafond par IP de son nouveau réseau.
⚠️ Les serveurs en fonctionnement doivent être redémarrés pour charger ces limiteurs.

### 1.3 🔴 Street-Medic : identité = `userId` en clair, positions exposées publiquement

`server/src/routes/streetmedic.js` n'utilise **aucun** middleware d'authentification. L'identité
de l'appelant est un `userId` transmis dans le corps/la query, or cet identifiant éphémère
circule en clair dans les charges utiles mesh/WS.

Conséquences :
- `GET /api/streetmedic/active` (ligne 42) renvoie les **positions temps réel** des volontaires
  à n'importe qui, sans authentification ni consentement vérifié par requête ;
- `GET /api/streetmedic/missions?userId=X` (ligne 61) et `GET /api/streetmedic/missions/:id`
  (ligne 68) exposent le lieu de l'appel, la note et le suivi du blessé ;
- `POST /missions/:id/accept|complete|cancel|track` prennent le `userId` comme preuve d'identité :
  un tiers qui connaît l'identifiant peut clôturer ou détourner une mission.

**Recommandations** (par ordre de coût) :
1. Ne publier la position d'un volontaire que si `sharing === true` et restreindre `/active` aux
   clients porteurs d'un jeton d'événement ;
2. émettre côté serveur un **jeton éphémère signé** (`HMAC-SHA256(userId|eventId|exp)`) que le
   client renvoie dans `Authorization` : cela protège d'un coup tous les endpoints « citoyen »
   (alertes, votes, streetmedic, groupe de confiance) sans introduire de compte utilisateur ;
3. vérifier que les GET de `/api/streetmedic/*` sont bien couverts par `auditMiddleware`.

**✅ Appliqué le 30/12/2026** — identité **auto-certifiée** (sans compte, seule solution qui
protège réellement : un jeton émis sans preuve de possession serait aussi usurpable que le
`userId`) :
- **serveur** : `auth/identityService.js` (clé publique Ed25519 par appareil + jeton HMAC
  dérivé de `JWT_SECRET`, TTL `IDENTITY_TOKEN_TTL_MINUTES` = 120 min, purge RGPD après 30 j
  d'inactivité, fichier `server/data/identities.json`, surchargeable par `IDENTITIES_FILE`) ;
  `middleware/identity.js` (`requireIdentity`, 401 sinon) ; `routes/identity.js`
  (`POST /api/identity/register` et `/token`, plafonnés à 120 req/15 min par IP) ;
- **routes street-medic** : `router.use(requireIdentity)` + l'identité vient du jeton
  (`req.identity.userId`) — un `userId` encore présent dans le corps/la query est refusé en
  **403** s'il ne correspond pas. `GET /missions/:id` renvoie 404 à un tiers (ne révèle pas
  l'existence de la mission). `GET /active` est authentifié et **expurgé** (`sanitizeStreetMedic` :
  plus de `contactMessage`/`contactCipher`). Les diffusions `medic_*`/`streetmedics_changed`
  passent de `broadcastToAll` à `broadcast` (clients d'**administration** uniquement) : la position
  du blessé ne part plus vers tous les mobiles (vérifié : aucun code client n'écoutait ces
  messages, le client poll toutes les 20 s) ;
- **client** : `lib/core/auth/identity_token_service.dart` (graine Ed25519 dans le keystore OS,
  enregistrement + demande de jeton, cache avec marge de 5 min) ; `streetmedic_service.dart`
  envoie `Authorization: Bearer …` sur ses 11 appels (8 POST + 3 GET) et n'envoie plus `userId`
  en query ;
- **tests** : `server/test/identity_auth.test.js` (11) — register 400/201/200/409, token
  404/401/200, jeton altéré/expiré rejeté, middleware 401/OK, aller-retour HTTP
  register → token → `/active` (200 authentifié, 401 anonyme) et refus 403 d'un `userId` étranger ;
- **vérifié en direct** (serveur réel, fichier d'identités redirigé) : `register` 201 → `token`
  200 → `/active` **401** sans jeton / **200** avec → `/me` 200 → `/request` avec un `userId`
  étranger **403** → `/request` sans jeton **401** ;
- ⚠️ **changement cassant** pour les applications déjà installées (0.6.x) : leurs appels
  street-medic sans jeton reçoivent désormais 401 → une release client est nécessaire.

**Reste à faire (suivi)** : les autres endpoints « citoyens » (votes d'alertes, groupe de
confiance, `sync-push`) utilisent encore le `userId` du corps ; la même bascule vers
`requireIdentity` est recommandée (le service est prêt, il suffit de l'appliquer route par
route).

### 1.4 🟠 CORS « reflète tout » avec credentials

`server/src/primary.js:83` : `cors({ origin: true, credentials: true })`. Tout site tiers obtient
`Access-Control-Allow-Origin: <son origine>` + `Allow-Credentials: true`. Sur un poste où un
administrateur est connecté au dashboard, cela autorise des appels authentifiés cross-origin.

**Correctif** : liste blanche explicite.

```js
const ALLOWED_ORIGINS = new Set([
  'https://streetphare.ddns.net',
  'https://streetphare.be',
  'http://localhost:3000',
]);
app.use(cors({
  origin: (origin, cb) => cb(null, !origin || ALLOWED_ORIGINS.has(origin)),
  credentials: true,
}));
```
(Les clients Flutter mobiles n'envoient pas d'`Origin` : `!origin` les laisse passer.)

**✅ Appliqué le 30/12/2026** : nouveau module `server/src/middleware/cors.js`
(`buildCorsOptions()`), utilisé par `primary.js` **et** `backup.js` (qui était passé à `cors()`
grand ouvert), avec liste blanche `config.corsAllowedOrigins` — défaut
`https://streetphare.ddns.net,https://streetphare.be,https://www.streetphare.be`
(`https://streetphare.be` est nécessaire : `web_vitrine/create_event.html` poste directement sur
`/api/events/submit`), surchargeable via `CORS_ALLOWED_ORIGINS`. `localhost`/`127.0.0.1` sont
tolérés **hors production** uniquement. Une origine refusée ne reçoit aucun en-tête CORS et est
journalisée (`[CORS] ⛔ Origine refusée : …`) ; les requêtes sans en-tête `Origin` restent
acceptées. Vérifié en direct : `Origin: https://evil.example` → pas d'`Access-Control-Allow-Origin`,
`Origin: https://streetphare.be` → en-tête reflété.

### 1.5 🟠 Corps de requête jusqu'à 10 Mo sur *toutes* les routes

`primary.js:84-85` : `express.json({ limit: '10mb' })` + `urlencoded({ limit: '10mb' })`.
Aucune route n'a besoin de 10 Mo (le plus gros est un rapport de bug, ~100 Ko). Un POST de 10 Mo
répété sature le processus unique (`instances: 1` dans `ecosystem.config.js`).

**Correctif** : `limit: '256kb'` par défaut + limite spécifique sur les routes qui en ont besoin
(`/api/bug-reports`, `/api/admin/events`) et refus explicite `413`.

**✅ Appliqué le 30/12/2026** : module `server/src/middleware/bodyParsers.js`
(`installBodyParsers(app)`), utilisé par `primary.js` et `backup.js` — **256 Ko** par défaut,
**1 Mo** sur `/api/sync-push` (lot de rattrapage : jusqu'à 200 alertes par cycle côté client),
`/api/sync/full` et `/api/bug-reports` (rapport + journal applicatif). Au dépassement :
`413 {"error":"Corps de requête trop volumineux.","code":"PAYLOAD_TOO_LARGE","limit":"256kb"}` ;
JSON malformé : `400 {"error":"JSON invalide"}` (au lieu d'une page HTML). Vérifié en direct :
300 Ko sur `/api/alerts` → 413, 300 Ko sur `/api/sync-push` → accepté par le parseur.

### 1.6 🟠 Proxy de tuiles : paramètres non validés, aucun cache

`primary.js:200-215` : `app.get('/tiles/:z/:x/:y.png')` interpole `z/x/y` **sans validation**
dans l'URL amont `https://tile.openstreetmap.org/${z}/${x}/${y}.png`. Un `z` valant `..` ou un
segment encodé permet de sortir du schéma de tuiles, et chaque requête refait un aller-retour
Internet (aucun cache disque/mémoire ; `Cache-Control` posé uniquement côté client).

**Correctif** : valider `z∈[0,19]`, `x,y` numériques et cohérents avec `2^z` ; ajouter un cache
disque (le dossier `server/data/tiles` existe déjà) ; respecter la politique d'usage OSM
(`User-Agent` déjà présent, mais un cache est exigé en pratique).

```js
if (!/^\d{1,2}$/.test(z) || !/^\d{1,7}$/.test(x) || !/^\d{1,7}$/.test(y)) {
  return res.status(400).json({ error: 'Coordonnées de tuile invalides' });
}
```

**✅ Appliqué le 30/12/2026** : la route et ses limiteurs sont sortis de `primary.js` vers
`server/src/routes/tiles.js` (monté sur `/tiles`), avec `parseTileCoords(z, x, y)` :
chiffres uniquement, `0 ≤ z ≤ 19`, `0 ≤ x, y < 2^z` → `400 {"error":"Coordonnées de tuile
invalides"}` hors schéma (`..`, `1e2`, `+3`, ` 3`, `../x`… tous refusés). Vérifié en direct :
`/tiles/0/1/0.png` → 400, `/tiles/12/2048/1361.png` → 200 `image/png`.
**Reste à faire (suivi)** : aucun cache (disque ou mémoire) — chaque tuile refait un aller-retour
vers `tile.openstreetmap.org`, ce qui reste sous-optimal vis-à-vis de la politique d'usage OSM.

### 1.7 🟡 Endpoints PHP de la vitrine sans limitation ni taille maximale

`web_vitrine/api/report_bug.php` et `submit_event.php` : `php://input` lu sans borne de taille,
écriture disque (`file_put_contents`) sans quota, aucun rate-limit, `Access-Control-Allow-Origin: *`.
Un bot peut remplir `web_vitrine/bug_reports/` et déclencher autant d'appels amont vers
`streetphare.ddns.net`.

**Correctif** : rejeter `strlen($raw) > 64 * 1024`, quota par IP (compteurs fichier ou
`limit_req` côté serveur web), expurger les données personnelles avant écriture.

### 1.8 🟡 `applicationId` encore un placeholder

`android/app/build.gradle.kts:87` : `applicationId = "com.example.flutter_streetphare"`.
Sans conséquence avant publication, mais **après** une première mise en ligne le changer casse la
mise à jour en place (l'app devient une autre app). À figer **avant** la première release publique
(ex. `be.streetphare.app`), et à répercuter (deep-links, `Info.plist` iOS, `web`).

**✅ Appliqué le 30/12/2026** — identifiant définitif **`be.streetphare.app`**, propagé sur
toutes les plateformes (21 occurrences dans 14 fichiers) :
- **Android** : `namespace` + `applicationId` (`android/app/build.gradle.kts`), et les 5 sources
  Kotlin déplacées de `kotlin/com/example/flutter_streetphare/` vers
  `kotlin/be/streetphare/app/` (`git mv` + `package be.streetphare.app`) — le manifeste référence
  `.MainActivity`, résolu relativement au `namespace` ;
- **iOS / macOS** : `PRODUCT_BUNDLE_IDENTIFIER` (Runner + RunnerTests) et
  `PRODUCT_COPYRIGHT` (`macos/Runner/Configs/AppInfo.xcconfig`) ;
- **Linux** : `APPLICATION_ID` (`linux/CMakeLists.txt`) ; **Windows** :
  `CompanyName`/`LegalCopyright` (`windows/runner/Runner.rc`) ;
- **Dart** : `AppShareService.packageName` et `ApkBackupService` (paquet Play Store) ;
- **serveur** : `PLAY_STORE_PACKAGE` dans `routes/api.js` (le lien Play Store et l'`intent://`
  du deep-link `/invite` en dérivent) ; **test** : URL attendue de `qa_consensus_and_share_test`.
- `git grep 'com.example'` → **0 occurrence** hors du présent rapport.
- ⚠️ Un appareil ayant déjà une build `com.example.*` installée devra **désinstaller** avant
  d'installer la nouvelle (identifiants différents) — sans effet sur les installations futures.
- **Suivi (hors périmètre, cosmétique)** : `PRODUCT_NAME = flutter_streetphare` (macOS) et
  `BINARY_NAME = flutter_streetphare` (Linux/Windows) restent des noms *produit* par défaut de
  Flutter (visibles dans la barre de menus macOS / le nom de l'exécutable). Les renommer en
  `StreetPhare` n'a aucun effet sur l'`applicationId` (le workflow de release archive des
  dossiers, pas des noms de binaires) — à faire lors d'un passage « finition desktop ».

### 1.9 🟡 Double journalisation de chaque requête

`primary.js` journalise chaque requête **deux fois** : logger maison (lignes 102-108) **et**
`morgan` (ligne 120). Coût disque/CPU ×2 et deux formats à corréler. Choisir l'un des deux
(enrichir le token `morgan` avec l'IP et l'utilisateur, puis supprimer le logger maison).

### 1.10 🟡 Dépendances — 2 avis *moderate* (dev)

`npm audit` : `semver < 7.8.6` (ReDoS, GHSA-rfgr-cjwv-66j6) embarqué par `pm2@7`. Correctif
proposé par npm : rétrograder `pm2` en 6.0.11 (changement majeur). Options :
- le plus propre : **retirer `pm2` des devDependencies** — le dépôt fournit déjà des unités
  systemd (`server/deploy/*.service`) qui assurent redémarrage et démarrage au boot ;
- sinon `overrides: { "pm2": { "semver": "^7.8.6" } }` + relance des tests.

**✅ Appliqué le 30/12/2026** : `pm2` est en fait l'option de déploiement **recommandée** par
`server/deploy/README.md` (Option A, multi-plateforme) — il a donc été conservé. `pm2@7.1.4`
**épingle** `semver` à `7.7.2` (dépendance exacte, pas de plage) ; un bloc `overrides` dans
`server/package.json` force `semver: ^7.8.6` sous `pm2`. Résultat : `npm ls semver` → **7.8.6
partout** (jsonwebtoken, nodemon, pm2), `npm audit` → **0 vulnérabilité**, `pm2 --version` → 7.1.4
fonctionnel, `npm test` → 122/122. Le daemon PM2 démarré par la vérification a été arrêté
(`pm2 kill`, aucun process supervisé).

**✅ Appliqué le 31/12/2026** (alerte Dependabot « ws ») : même cause, même correctif. `pm2@7.1.4`
est la **dernière** version publiée (aucune 7.1.x corrigée en amont) et elle **épingle** également
`ws` à `8.23.1` et `js-yaml` à `4.3.2` (dépendances exactes, pas de plage). Le bloc `overrides`
force donc `ws: ^8.23.4` (GHSA-rx28-c24h-x234, GHSA-w7p6-25gg-jppr, GHSA-8862-65x6-997w,
GHSA-25qv-j4h4-x525 — toutes corrigées en 8.23.4) et `js-yaml: ^4.3.3` (GHSA-2xrw-5p2q-h55j)
sous `pm2` ; la dépendance directe `ws` passe de `^8.18.0` à `^8.23.4` (plancher corrigé pour
l'application elle-même). Le sous-arbre `node_modules/pm2/node_modules/ws` disparaît (dédupliqué).
Résultat : `npm ls ws` → **8.23.4 partout** (racine, `pm2`, `@pm2/js-api`), `npm ls js-yaml` →
**4.3.3**, `npm audit` → **0 vulnérabilité**, `npm outdated` → vide, `pm2 --version` → 7.1.4
fonctionnel (`pm2 kill` ensuite), `npm test` → **134/134**, `npm run lint` → 0 problème,
`mcp-server` → `npm audit` 0 vulnérabilité.

### 1.11 Points forts à conserver

- `server/src/config.js` **refuse de démarrer** en `NODE_ENV=production` avec `MASTER_KEY`,
  `JWT_SECRET` ou `ADMIN_HASH` par défaut → garde-fou efficace.
- `.env`, `server/data/`, soumissions vitrine correctement ignorés (le rapport du 10/10/2026 qui
  signalait `.env` versionné est **obsolète** — voir §5).
- Chiffrement client cohérent : AES-256-CBC **+ HMAC-SHA256** (chiffrement authentifié via
  `cryptography`), sel unique par ciphertext, PBKDF2 100 000 itérations **délégué à un isolate**
  (`lib/database/crypto_utils.dart:69-89`) → pas de blocage UI / ANR.
- `helmet`, `express-rate-limit`, `trust proxy` borné à 1 saut, TLS/HSTS assurés par Caddy,
  `algorithms: ['HS256']` explicite sur chaque `jwt.verify`.
- Journal d'audit des requêtes mutantes d'administration (`auditMiddleware`) et routes
  `/api/admin/simulation/*` neutralisées en production (double garde `NODE_ENV` + permission
  `simulateAccess`).

---

## 2. Améliorations structurelles

### 2.1 🔴 `map_screen.dart` : 6 140 lignes, 1 seul `build`

| Fichier | Lignes | `setState` | Méthodes privées | `Widget _build…` |
| --- | ---: | ---: | ---: | ---: |
| `lib/features/map/presentation/map_screen.dart` | **6 140** | 37 | 91 | **2** |
| `lib/features/settings/presentation/settings_screen.dart` | 3 284 | 5 | 14 | 0 |

> **État au 30/12/2026** après les paliers 1 à 8 (détail plus bas) : `map_screen.dart` fait
> **4 298 lignes** (35 `setState`, `build` de **118 lignes** qui délègue à 7 `Widget _build…`),
> 9 fichiers voisins ont été créés ou enrichis dans `lib/features/map/presentation/`
> (`map_geo_utils.dart`, `event_layer_signature.dart`, `memoized_value.dart`,
> `widgets/map_*.dart`), et **3 contrôleurs** sont sortis de l'écran :
> `controllers/gps_reliability_monitor.dart` (138 l., 12 tests),
> `controllers/off_route_monitor.dart` (117 l., 13 tests) et
> `controllers/arrival_monitor.dart` (92 l., 10 tests).

Le fichier porte à lui seul : caméra/GPS, marqueurs d'alertes, tuiles, routage, panic, messagerie,
géorepérage, notifications, thème, tutoriel… dans **un unique `build` monolithique**. C'est le
principal frein à l'ajout de fonctionnalités (revue de PR, tests impossibles à cibler, 37
`setState` qui reconstruisent tout l'arbre).

**Cible de refactoring** (sans nouvelle dépendance, en réutilisant les patterns déjà en place) :
1. extraire des **widgets feuilles** (marqueur d'alerte, FAB de signalement, bandeau transport,
   contrôle de zoom, feuille d'itinéraire) dans `features/map/presentation/widgets/` ;
2. extraire les **contrôleurs** dans `features/map/presentation/controllers/` en
   `ChangeNotifier`/`ValueNotifier` (pattern déjà utilisé par `ThemeController`, `AppLocale`,
   `SkinController`) : `MapCameraController`, `AlertOverlayController`, `RouteDisplayController` ;
3. ne garder dans `MapScreen` que la composition + l'abonnement aux contrôleurs.

Effort indicatif : 3 à 5 itérations, chacune testable (592 tests comme filet aujourd'hui).

**🟡 Palier 1 fait le 30/12/2026 — widgets feuilles extraits** :
- 4 nouveaux fichiers dans `lib/features/map/presentation/widgets/` (16 classes devenues
  publiques `Map…`) : `map_dialogs.dart` (175 l.), `map_markers.dart` (171 l.),
  `map_overlays.dart` (689 l.), `map_controls.dart` (263 l.), + `map_event_colors.dart` (19 l.) ;
- `map_screen.dart` : **6 143 → 4 921 lignes (−20 %)** ; `_MapScreenState` reste ~4 800 lignes
  (35 `setState`, 89 méthodes privées) — c'est le palier suivant ;
- au passage : la constante `_kEventColors` était **dupliquée** entre `map_screen.dart` et
  `events_screen.dart` (listes identiques) → unifiée dans `widgets/map_event_colors.dart`
  (`kMapEventColors`), les deux écrans l'importent ;
- vérifié : `flutter analyze` 0 problème, `dart format` 0 changement, `flutter test` 539/539.

**🟡 Palier 2 fait le 30/12/2026 — helpers purs, snackbars et dialogues** (15 méthodes privées
sorties de `_MapScreenState`, aucune n'accédait à son état) :
- `widgets/map_alert_style.dart` (112 l.) : `alertMarkerColor` / `alertMarkerIcon` /
  `alertMarkerLabel` / `marsMarkerAsset` — présentation pure d'un `AlertType` ;
- `map_geo_utils.dart` (115 l.) : `computeBearingDeg`, `splitRouteAtUser(...)` (le cache des
  distances cumulées est désormais **injecté** par l'appelant : `cumulative:`) et
  `transportModeToRoutingProfile` ;
- `widgets/map_snacks.dart` (168 l.) : les 5 `SnackBar` de l'écran (`showRouteSafeProgressSnack`,
  `showNoDestinationErrorSnack`, `showTransitSnack`, `showTileRateLimitedSnack`,
  `showReportSnackBar`) passent désormais par `BuildContext` + garde `context.mounted` ;
- `widgets/map_dialogs.dart` (175 → 342 l.) : + `showEventNoEventWarningDialog`,
  `showTransitAlightDialog`, `showRoadViolationWarningDialog` ;
- **`map_screen.dart` : 4 921 → 4 441 lignes** (78 méthodes privées, 35 `setState`) ;
  **cumulé depuis l'audit : 6 143 → 4 441 lignes (−28 %)** ;
- 3 gardes `mounted` ajoutés dans `map_screen.dart` là où le `context` est maintenant passé
  explicitement (lint `use_build_context_synchronously`) ;
- vérifié : `flutter analyze` 0 problème, `dart format` 0 changement, `flutter test` 539/539.

**🟡 Palier 3 fait le 30/12/2026 — `build` découpé en sous-arbres** :
- `build` : **~745 → 118 lignes** ; il ne fait plus que la composition
  (`ValueListenableBuilder(AppLocale)` → thème → `EventManager` → `Scaffold/SafeArea/Stack`) ;
- 7 sous-arbres extraits en **méthodes privées du State** (le `build` se lit désormais comme une
  liste de couches) : `_buildMapView({s, isDark, tileUrl, layers})` — la carte FlutterMap, ses
  tuiles et ses marqueurs (235 l.) —, `_buildMapLoadingOverlay({s})`, `_buildTopBar({s})`,
  `_buildEventsBar({events})`, `_buildLeftNavDrawer()`, `_buildDestinationIndicator()`,
  `_buildRightToolsDrawer()` ;
- les conditions restent **à l'appel** (`if (!_mapReady)`, `if (events.isNotEmpty)`), donc aucune
  couche conditionnelle ne devient un widget vide inutile ; `context` dans les blocs extraits
  résout vers `State.context` (même élément) ;
- `map_screen.dart` : **4 441 → 4 409 lignes** (8 `Widget _build…` au total avec
  `_buildPlacementTarget`) ; `setState` inchangé (35) ;
- vérifié : `flutter analyze` 0 problème, `dart format` 0 changement, `flutter test` 539/539.

**🟡 Palier 4 fait le 30/12/2026 — premier contrôleur : `GpsReliabilityMonitor`** :
- `lib/features/map/presentation/controllers/gps_reliability_monitor.dart` (138 l., `ChangeNotifier`) :
  porte l'état « position GPS peu fiable » et la **décision d'alerter** — hystérésis de 2 fixes
  consécutifs, anti-spam 60 s, levée de l'état sur un fix fiable, précision inconnue
  (`hasAccuracy == false` / non finie / ≤ 0) ; `registerFix(...)` renvoie un `GpsReliabilityEvent`
  (`reliable`, `recovered`, `pending`, `throttled`, `warn`) et `notifyListeners()` n'est appelé
  qu'aux transitions d'état ; l'horloge est **injectable** (`clock:`) pour les tests ;
- `map_screen.dart` : `_gpsUnreliable` et `_gpsUnreliableAccuracy` deviennent de simples
  **getters** déléguant au contrôleur ; `_updateGpsReliability` ne fait plus que traduire
  l'événement (log debug + SnackBar) ; 4 champs et 2 constantes privées supprimés ;
  `dispose()` libère le contrôleur ;
- **12 nouveaux tests** (`test/gps_reliability_monitor_test.dart`, 172 l.) : la logique
  d'hystérésis / anti-spam était jusqu'ici **non testable** (enfouie dans un `State` de
  4 400 lignes) → **539 → 551 tests** ;
- `map_screen.dart` : 4 409 → **4 383 lignes** ;
- vérifié : `flutter analyze` 0 problème, `dart format` 0 changement, `flutter test` 551/551.

**🟡 Palier 5 fait le 30/12/2026 — deuxième contrôleur : `OffRouteMonitor`** :
- `lib/features/map/presentation/controllers/off_route_monitor.dart` (117 l.) : décide **quand**
  solliciter l'utilisateur après une sortie d'itinéraire — debounce (≥ 4 s **et** ≥ 3 fixes GPS
  réels consécutifs), désarmement après sollicitation (`armed`), réarmement au retour sur le
  tracé, anti-spam 45 s, neutralité des fixes ignorés (`offRoute == null`) et des trous de signal ;
  API : `registerFix({offRoute, promptActive, recalculating})`, `clearDebounce()`, `rearm()`,
  `reset()` ; horloge injectable ;
- `map_screen.dart` : 4 champs (`_offRouteArmed`, `_offRouteSince`, `_offRouteConsecutiveFixes`,
  `_lastOffRoutePromptAt`) et 2 constantes supprimés ; les 7 sites de réinitialisation deviennent
  `_offRoute.rearm()` / `.reset()` / `.clearDebounce()`, et le bloc de décision de 45 lignes
  se réduit à un appel suivi de l'action (recalcul automatique en voiture, sinon demande) ;
- **13 nouveaux tests** (`test/off_route_monitor_test.dart`, 143 l.) → **551 → 564 tests** ;
- `map_screen.dart` : 4 383 → **4 333 lignes** ;
- vérifié : `flutter analyze` 0 problème, `dart format` 0 changement, `flutter test` 564/564.

**🟡 Palier 6 fait le 30/12/2026 — troisième contrôleur : `ArrivalMonitor`** :
- `lib/features/map/presentation/controllers/arrival_monitor.dart` (92 l.) : décide si le fix
  vaut une félicitation de fin de navigation — rayon 25 m **sur fix fiable**, délai de grâce de
  8 s après acceptation de l'itinéraire, et **une seule proposition par itinéraire**
  (`promptShown`, jamais pendant que le dialogue est affiché) ; `checkArrival(...)` renvoie un
  `ArrivalOutcome` (`notArrived`, `arrived`, `arrivedWithPrompt`) ; `reset()` ; horloge
  et `gracePeriod` injectables ;
- `map_screen.dart` : `_checkArrival` réduit à la résolution de la destination + l'appel au
  contrôleur ; `_arrivalPromptShown` et `_kArrivalGracePeriod` supprimés, 3 sites de
  réinitialisation remplacés par `_arrival.reset()` ; 4 333 → **4 322 lignes** ;
- **10 nouveaux tests** (`test/arrival_monitor_test.dart`, 121 l.) → **564 → 574 tests** ;
- vérifié : `flutter analyze` 0 problème, `dart format` 0 changement, `flutter test` 574/574.

**🟡 Palier 7 fait le 30/12/2026 — signature des couches d'événements en fonction pure** :
- `lib/features/map/presentation/event_layer_signature.dart` (49 l.) : `computeEventGeometrySignature({localeCode, events, now, userLatLng})`
  — la clé qui décide si la géométrie des événements (décodage GeoJSON, segments, marqueurs)
  doit être reconstruite. Elle capture la langue, le code + l'identité de chaque événement, la
  visibilité du tracé et l'**étape active** (heure **et** position GPS) ; elle était auparavant
  une méthode privée de `_MapScreenState` mêlant `AppLocale.instance` et `_userPosition` ;
- `map_screen.dart` : `_computeEventGeometrySignature` supprimée, les 2 appelants
  (`_onEventsTick`, `_buildEventLayers`) passent explicitement langue et position utilisateur ;
  4 322 → **4 300 lignes** ;
- **10 nouveaux tests** (`test/event_layer_signature_test.dart`, 161 l.) : liste vide, stabilité,
  langue, code, identité d'instance, visibilité, étape active selon l'heure, étape révélée par
  la proximité GPS (un test a d'ailleurs attrapé un jeu de données où deux étapes partageaient
  les mêmes coordonnées), absence d'étape, concaténation de plusieurs événements → **574 → 584 tests** ;
- vérifié : `flutter analyze` 0 problème, `dart format` 0 changement, `flutter test` 584/584.

**🟡 Palier 8 fait le 30/12/2026 — cache mémoïsé des marqueurs (`MemoizedValue`)** :
- `lib/features/map/presentation/memoized_value.dart` (47 l.) : petite classe pure
  `MemoizedValue<T>` (`lookup(key)`, `store(key, value)`, `invalidate()`, `isFresh(key)`) qui
  remplace le motif recopié **trois fois** dans l'écran (`String? _xxxKey` + `List<Marker>
  _cachedXxx` + comparaison + retour) ;
- `map_screen.dart` : 6 champs supprimés au profit de 3 objets (`_alertMarkersMemo`,
  `_trustMarkersMemo`, `_medicMarkersMemo`) ; les 3 builders (`_buildAlertMarkers`,
  `_buildTrustFriendMarkers`, `_buildStreetMedicMarkers`) passent par `lookup`/`store`/
  `invalidate` ; 4 300 → **4 298 lignes** ;
- **8 nouveaux tests** (`test/memoized_value_test.dart`, 83 l.) : clé inconnue, store/lookup,
  autre clé, remplacement, `invalidate`, liste vide valide (piège classique du « cache vide »),
  motif d'usage (le builder n'est appelé que si la clé change), conservation de l'identité de la
  liste → **584 → 592 tests** ;
- vérifié : `flutter analyze` 0 problème, `dart format` 0 changement, `flutter test` 592/592.

**⚠️ Anomalie repérée au palier 8 (NON corrigée)** — `_onEventsTick` et `_buildEventLayers`
partagent la même signature de cache (`_eventGeometrySignature`) mais avec deux rôles
contradictoires : le tick l'**écrit** avant son `setState`
(`map_screen.dart:3357`) alors que le build ne reconstruit la géométrie que si la signature
**diffère** de ce champ (`map_screen.dart:3382`). Conséquence : quand le tick détecte un
changement horaire réel (tracé devenant visible, étape active franchie), le build qui suit
compare une signature à elle-même et réutilise la géométrie en cache → **le tracé affiché
resterait obsolète** (comportement présent dès le commit `ec868141`, antérieur à l'audit).
Correctif proposé (non appliqué, changement de comportement à valider) : ne plus écrire la
signature dans le tick, mais mémoriser la signature « déjà planifiée » dans un champ séparé
(`_pendingGeometrySignature`) — le build voit alors `signature != _eventGeometrySignature`,
reconstruit et met à jour le cache.

**Paliers suivants (non faits)** : `AlertOverlayController` (regrouper les 3 builders de
marqueurs + tick 1 Hz) puis suppression des `setState` restants (35) en abonnant les sous-arbres
concernés (`AnimatedBuilder`/`ValueListenableBuilder`) aux contrôleurs au lieu de reconstruire
tout l'écran.

### 2.2 🟠 Couches et emplacements de services incohérents

Les services vivent dans **cinq** endroits différents :

| Emplacement | Exemples |
| --- | --- |
| `lib/services/` (18 fichiers) | `notification_service`, `permission_service`, `version_check_service` |
| `lib/core/services/` (2) | `permission_guard_service`, `report_service` |
| `lib/core/network/` (4) | `peer_counter_service`, `shared_http_client` |
| `lib/network/` (20) | `p2p_mesh_service`, `sync_service`, `failover_manager` |
| `lib/features/<f>/presentation/` | `geofencing_service`, `streetmedic_service`, `trust_group_service` |

Deux namespaces réseau coexistent (`core/network` vs `network`), et des services métier sont
placés dans `presentation/` (couche UI). **Convention proposée** (à écrire dans `CONTRIBUTING.md`) :

- `features/<f>/{domain (modèles), data (accès données), application (services), presentation (UI)}` ;
- services transverses → `core/services/` uniquement ; `lib/services/` et `lib/network/` deviennent
  des shims de compatibilité puis disparaissent.

Inutile de tout déplacer d'un coup : un fichier à la fois, avec ré-export pendant la transition —
motif déjà pratiqué par `lib/services/bug_report_service.dart`.

### 2.3 🟠 Doublons et code mort identifiés

| Élément | Constat | Action |
| --- | --- | --- |
| `lib/services/bug_report_service.dart` | Shim `@Deprecated` + accès `(report as dynamic).title` — **0 appelant** | **✅ supprimé le 30/12/2026** (cf. §3.2) |
| `lib/core/i18n/app_localizations.dart` | Classe `S` (`S.init`/`S.current`) **jamais utilisée** (0 appelant) + `static late` non réentrant | **✅ supprimé le 30/12/2026** (cf. §2.4) |
| `lib/l10n/*.dart` (5 fichiers générés, ~140 Ko) | Versionnés sans `l10n.yaml` ; **aucun `AppLocalizations.delegate` dans `MaterialApp`** → pipeline ARB non branché | **✅ `l10n.yaml` + délégué branché le 30/12/2026** (cf. §2.4) |
| `data/{moderators,scouts,eventAdmins}.json` (racine) | Tableaux vides, **doublon** de `server/data/*.json` réellement lu par les services | **✅ supprimé le 30/12/2026** (dossier `data/` racine retiré) |
| `lib/features/alerts/`, `lib/features/panic/` | Ne contiennent qu'un `README.md` | **✅ documenté le 30/12/2026** : bandeau « dossier documentaire — aucun code ici » + chemin `core/models/alert_model.dart` corrigé |

### 2.4 🟠 Deux systèmes d'internationalisation en parallèle

- **`lib/core/i18n/strings.dart`** : 2 151 lignes, 4 langues, **écrit à la main**, consommé via
  `AppLocale.instance.strings` par 8 écrans seulement ;
- **`lib/l10n/app_{fr,en,nl,de}.arb`** + `gen-l10n` : jamais branché au `MaterialApp`
  (`main.dart:612-616` ne contient que les délégués `Global*`).

Mesure : **1 242 chaînes françaises en dur** dans **117 fichiers** de `lib/` (hors `strings.dart`
et `l10n/`). L'application est donc en pratique monolingue tout en embarquant deux
infrastructures de traduction, dont une morte (~140 Ko de Dart généré).

**Décision à prendre (une seule fois)** :
- **Option A (recommandée)** — garder `.arb` : ajouter `l10n.yaml`, enregistrer
  `AppLocalizations.delegate` dans `main.dart`, migrer écran par écran (`settings`, `map`,
  `start_screen` d'abord), puis supprimer `strings.dart` ;
- **Option B** — garder `strings.dart` : supprimer `lib/l10n/*.dart`/`*.arb` et `S`, documenter
  l'i18n manuelle (moins standard, mais zéro code mort).

Garde-fou simple dans les deux cas : un test qui échoue si un écran migré contient à nouveau une
chaîne en dur (`RegExp(r"'[^']*[èéàç][^']*'")`).

**✅ Option A adoptée et ossature en place le 30/12/2026** (détails et workflow :
[`docs/I18N.md`](I18N.md)) :
- `l10n.yaml` créé (arb-dir `lib/l10n`, **template = `app_fr.arb`**, `nullable-getter: false`) ;
- **régénération** des `lib/l10n/*.dart` : ils avaient **dérivé** des ARB (ex.
  `languageSectionDescription` tronqué dans le généré, complet dans l'ARB) — le générateur
  n'applique pas `dart format`, d'où la commande documentée `flutter gen-l10n && dart format lib/l10n` ;
- `AppLocalizations.delegate` **branché** dans `MaterialApp` (`main.dart`) : le pipeline ARB
  est désormais actif (il ne l'était pas du tout) ;
- `lib/core/i18n/app_localizations.dart` (classe `S`, 0 appelant) **supprimé** → la collision
  de fichiers `app_localizations.dart` disparaît (cf. §3.7) ;
- `test/l10n_test.dart` (7 tests) : mêmes clés dans les 4 ARB, aucune valeur vide, placeholders
  cohérents avec le template, délégué fonctionnel et traductions conformes aux ARB ;
- **reste à faire** (2-3 j) : migrer les 9 fichiers qui lisent encore `AppStrings`, puis supprimer
  `lib/core/i18n/strings.dart` ; les ~1 240 chaînes FR en dur dans 117 fichiers suivent la même
  mécanique, écran par écran.

**✅ Migration TERMINÉE le 30/12/2026** (suite de l'ossature) :
- **50 clés ajoutées** aux 4 ARB depuis `strings.dart` (46 relevées par l'inventaire + 4 `skin*`),
  5 avec placeholders (`blockedUsersCount`, `mapGpsUnreliableAccuracy`, `mapGpsUnreliableBadge`,
  `routeRecalculated`, `whatsNewVersionLabel`) → **301 clés × 4 langues** ;
- **9 fichiers migrés** : `events_screen`, `map_screen`, `route_result_sheet`, `settings_screen`,
  `start_screen`, `whats_new_service`, `app_skin`, `theme_controller`, `app_preferences_store`
  (les 4 derniers n'étaient pas dans l'inventaire initial : ils passaient par
  `AppLocale.instance.strings`). Les `State` sans `BuildContext` utilisent
  `lookupAppLocalizations(AppLocale.instance.value.locale)` (synchrone) ; les `replaceFirst('{…}')`
  sur des clés déjà en ARB (`eventsStepActive`, `mapRouteSafeFailover`, `mapPanicModeMessage`…)
  deviennent des appels typés (`l10n.eventsStepActive(2, 5)`) ;
- **`lib/core/i18n/strings.dart` supprimé** (2 151 lignes) ; `AppLocale` réduit à la gestion de la
  langue courante (88 lignes, plus de cache `strings`) ;
- **2ᵉ classe `AppStrings`** (`lib/constants/app_constants.dart`, `adminServerUrl`) **supprimée** :
  la constante est inlinée dans `lib/network/network_config.dart` (fin de la collision de noms) ;
- `test/whats_new_service_test.dart` adapté (délégués de localisation + locale `fr` dans le
  harnais, le panneau lisant `AppLocalizations.of(context)`) ; `flutter analyze` 0 problème,
  `flutter test` 539/539 ;
- **reste** : les ~1 240 chaînes FR en dur (hors périmètre de cet audit).

### 2.5 🟡 Tests : bonne base logique, UI non couverte

532 tests client / 83 tests serveur, tous verts, mais :
- 11 `testWidgets` seulement, et **aucun fichier de test ne référence `map_screen.dart` ni
  `settings_screen.dart`** (les 2 fichiers les plus critiques, 9 400 lignes à eux deux) ;
- pas de seuil de couverture en CI (`flutter test --coverage` n'existe que dans une tâche VS Code) ;
- côté serveur, `streetmedic` et le proxy de tuiles ne sont pas couverts (routage, consensus,
  audit, version check, simulation le sont).

Ajout CI minimal (job `analyze-and-test`, après `flutter test`) :

```yaml
- name: Couverture minimale
  run: flutter test --coverage && bash scripts/check_coverage.sh 35
```

**✅ Appliqué le 30/12/2026** : la couverture **réelle** est mesurée à **19,21 %** de lignes
(3 766 / 19 608, hors `lib/l10n` généré) — le seuil indicatif de 35 % aurait donc échoué. Le
seuil retenu est un **cliquet** : plancher fixé à **18 %** dans la CI, à relever dès que la
couverture progresse. Mise en œuvre : `scripts/check_coverage.mjs` (parse `coverage/lcov.info`,
exclut `lib/l10n`, affiche `%` et échoue en dessous du seuil), étape CI
« Vérifier le seuil de couverture » après `flutter test --coverage`, et `coverage/` ajouté au
`.gitignore`.

### 2.6 🟡 Serveur : logique dupliquée et helpers à centraliser

- Le helper `log(category, message)` (horodatage + `console.log`) est **recopié** dans
  `primary.js:50-62` et `rbac.js:26-38` → extraire `src/logger.js` (format unique, testable) ;
  **✅ fait le 30/12/2026** : `server/src/logger.js` (`log`, `logFor`, `shortTimestamp`) est
  désormais le **seul** journal applicatif — `primary.js`, `backup.js`, `rbac.js`,
  `routes/tiles.js` puis les **11 modules restants** (`store.js`, `sync.js`, `admin.js`,
  `adminEvents.js`, `adminService.js`, `moderators.js`, `mailer.js`, `simulation.js`,
  `scoutService.js`, `eventAdminService.js`, `pendingEventService.js`) ont été basculés.
  Les modules qui préfixaient en dur (`[ADMIN-API]`, `[ADMINS]`, `[PENDING-EVENTS]`…) passent
  par `logFor('MODULE')`, qui produit une catégorie composée `[MODULE/CATEGORIE]` : identité du
  module conservée, horodatage unifié. Les deux seules variantes restantes (`auditLog.js`,
  `simulationGps.js`) sont de simples préfixes mono-argument sans horodatage dupliqué ;
- `userKeyGenerator` et les 3 limiteurs vivent dans `routes/api.js` mais sont consommés par
  `primary.js` (import croisé route → serveur) → `src/middleware/rateLimits.js` ;
- `store.js` (1 429 lignes) cumule persistance JSON, consensus, géorepérage, streetmedic et
  événements → découper par domaine (`store/alerts.js`, `store/events.js`, `store/medic.js`)
  derrière un même mécanisme d'écriture atomique.

### 2.7 🟡 Scripts : dualité bash / PowerShell à rationaliser

`scripts/` contient 22 fichiers, dont des **doublons fonctionnels** : `sync_branding.js` **et**
`sync_branding.ps1` ; `lint.sh`, `test_unit.sh`, `build_runner.sh`, `cleanup.sh` n'existent qu'en
bash (le poste de dev principal est Windows → obligé de passer par `.vscode/tasks.json`, qui
compense avec 24 tâches).

**Proposition** : implémentation unique en Node.js (déjà le cas pour `sync_branding.js`,
`orchestrate.js`), les `.ps1`/`.sh` devenant des enveloppes d'une ligne. Un `scripts/dev.mjs` avec
`dev format|analyze|test|coverage|server-test` remplacerait la moitié des entrées actuelles.

**✅ Appliqué le 30/12/2026** — **`scripts/dev.mjs`** (Node pur, zéro dépendance) est le point
d'entrée cross-platform des tâches courantes :
`format [--check]`, `analyze [--strict]`, `test`, `coverage [seuil]`, `l10n` (gen-l10n +
`dart format lib/l10n`), `gen` (pub get + build_runner), `branding [--check]`, `server:lint`,
`server:test`, `check` (format + analyze + branding), `ci` (tout, dont le seuil de couverture).
Documenté dans `CONTRIBUTING.md` §5 (remplace le bloc de commandes bash qu'il contenait) et
`docs/I18N.md` (`dev l10n`). Vérifié de bout en bout : `check`, `format --check`, `l10n`,
`branding --check`, `server:lint`, `server:test`, `coverage 18` → tous verts ; codes de sortie 1
attendus pour `dev` sans commande et commande inconnue.

> 🔎 **Correction d'audit** : `sync_branding.ps1` n'était **pas** un doublon — c'est déjà une
> enveloppe de 35 lignes qui appelle `sync_branding.js` (utile quand `node` n'est pas dans le
> PATH sous Windows). Les scripts `.sh` restants (`lint.sh`, `test_unit.sh`, `build_runner.sh`,
> `cleanup.sh`, `check_dart_sdk.sh`) sont conservés pour Linux/CI ; `dev.mjs` couvre les mêmes
> besoins sous Windows, et `check_dart_sdk.sh` reste bash-only (vérifié par le job CI dédié).

---

## 3. Respect des normes de codage

### 3.1 Ce qui est déjà exemplaire

- `analysis_options.yaml` : `unawaited_futures: error`, `avoid_print`, `prefer_single_quotes`,
  `prefer_const_*`, `close_sinks`, `always_declare_return_types`, `directives_ordering`,
  `sort_constructors_first` — et **zéro violation** sur 59 k lignes ;
- `dart format` intégré à la CI (`--set-exit-if-changed`) : vert ;
- CI complète et cohérente : lint des scripts shell/Node/PowerShell, validation YAML des
  workflows, vérification de la contrainte SDK, `sync_branding --check` ;
- Serveur : commentaires d'en-tête systématiques sur chaque module, conventions homogènes
  (`require` en tête, `module.exports`, JSDoc `///`), tests `node --test` sans dépendance externe ;
- `package-lock.json` versionné et vérifié par un garde-fou explicite dans la CI.

### 3.2 🟠 Modes stricts du langage non activés

`analysis_options.yaml` n'active pas les analyses strictes du langage :

```yaml
analyzer:
  language:
    strict-casts: true        # pas de cast implicite dynamic → T
    strict-inference: true    # pas d'inférence qui retombe sur dynamic
    strict-raw-types: true     # pas de List/Map sans paramètre de type
```

C'est ce qui aurait détecté `(report as dynamic).title` dans le shim
`lib/services/bug_report_service.dart:26-31`. À activer progressivement : une seule entrée
`strict-casts` d'abord, corriger les remontées, puis les deux autres.

Règles complémentaires à coût quasi nul : `require_trailing_commas` (stabilité des diffs),
`avoid_dynamic_calls`, `prefer_final_locals`, `always_use_package_imports` (le dépôt mélange les
imports relatifs et `package:flutter_streetphare/...`).

**✅ Appliqué le 30/12/2026** — les trois modes sont activés dans `analysis_options.yaml`
(`analyzer.language`), en trois paliers, avec remise à zéro de l'analyse entre chacun :

| Palier | Remontées | Corrections |
| --- | ---: | --- |
| `strict-casts` | 10 erreurs | suppression du shim mort `lib/services/bug_report_service.dart` (4) ; cast explicite `key.toString()` sur `Box.keys` (2) ; paramètre `GeofenceEvent` dans `showAndProcessProximityVote` (3) ; local typé pour `json['t']` dans `p2p_mesh_service` (1) |
| `strict-inference` | 42 avertissements | `MaterialPageRoute<void>` ×19, `showDialog<void>` ×7, `showModalBottomSheet<void>` ×3, `Future<void>.delayed` ×5, callbacks typés `Object`/`StackTrace` ×4, `'intermediateStops': <dynamic>[]` ×3 (tests) |
| `strict-raw-types` | 11 avertissements | `List<StreamSubscription<dynamic>>` ×3, `StreamSubscription<ServerEndpoint>` ×2, `StreamSubscription<RawSocketEvent>`, `StreamSubscription<dynamic>`, `Map<dynamic, dynamic>` ×2, alias `ServiceKey<T>` supprimé au profit de `Type` ×2 |

Résultat : `flutter analyze` → **0 problème** sur ~59 k lignes **avec les trois modes actifs**,
`dart format --set-exit-if-changed` → 0 fichier modifié. Bonus : le shim
`lib/services/bug_report_service.dart` (signalé en §2.3) est supprimé — plus de collision de nom
avec `features/bug_report/presentation/bug_report_service.dart`.

### 3.3 🟠 59 blocs `catch (_) {}` totalement silencieux

Mesure : **59 occurrences** de `catch (_) {}` dans `lib/`. Certaines sont légitimes (nettoyage de
cache), mais dans les chemins réseau/crypto/migration elles masquent des pannes réelles (le projet
dispose pourtant de `lib/debug/client_debug_logger.dart`, disponible partout).

**Règle proposée** : jamais de `catch` vide sans commentaire ; au minimum
`ClientDebugLogger.log('TAG', 'échec x: $e')` sous `kDebugMode`, ou un `// ignore: …` justifié.

**✅ Appliqué le 30/12/2026** : nouveau helper `lib/debug/debug_log.dart` —
`debugIgnored(String tag, Object error)` — qui centralise le `if (kDebugMode) debugPrint(...)`
(pas de `if` sans accolades dans les appelants, aucun import `foundation` ajouté fichier par
fichier, et **rien n'est écrit en release**). Les **59 `catch (_) {}`** recensés dans
**18 fichiers** (`background_surveillance` ×10, `streetmedic_service` ×7, `relay_transport` ×6,
`map_screen` ×6, `scout_certified_badge` ×5, `admin_dashboard_screen` ×4, `map_cache_manager` ×4,
`bug_report_service` ×3, …) sont devenus `catch (e) { debugIgnored('<fichier>', e); }`.
`flutter analyze` → 0 problème, `dart format` → 0 changement, `flutter test` → 539/539.

### 3.4 🟡 Serveur : aucune norme de style outillée

Pas d'ESLint ni de Prettier configuré pour `server/` — un `.prettierignore` existe à la racine du
dépôt mais **orphelin** (aucun `package.json` racine, donc aucune config Prettier ne le lit). Le
serveur représente ~10 000 lignes : ajouter `eslint` + `eslint --max-warnings=0` dans le job
`scripts-lint`, avec un minimum vital : `no-unused-vars`, `no-undef`,
`no-prototype-builtins`, `eqeqeq`, `no-eval`. (Sinon : supprimer le `.prettierignore` orphelin.)

**✅ Appliqué le 30/12/2026** : `eslint@10` + `globals` en `devDependencies`, config
`server/eslint.config.js` (flat config, **règles minimales sans mise en forme** : `no-undef`,
`no-unused-vars` avec `argsIgnorePattern: '^_'`, `no-prototype-builtins`, `no-eval`,
`no-implied-eval`, `no-var`, `no-dupe-*`, `no-unreachable`, `eqeqeq: smart` pour tolérer
`== null`). Un second bloc couvre les scripts navigateur de `public/**` (globals browser +
`vars: 'local'`, car des fonctions de premier niveau sont appelées depuis des `onclick`
générés dans des chaînes HTML). Scripts `npm run lint` / `npm run lint:fix`, **étape CI
« Lint ESLint (serveur) »** ajoutée au job `Tests serveur Node.js`.
93 problèmes au premier passage → **0** : 71 `no-undef` (globals navigateur manquants),
16 `no-unused-vars` legitimes (fonctions appelées depuis le HTML), et 6 vrais nettoyages
(`require('cors')` inutilisé dans `middleware/cors.js`, `require('./sync')` inutilisé dans
`backup.js`, `from` déstructuré sans usage dans `routes/api.js`, `socket`/`head` renommés
`_socket`/`_head` dans `primary.js`, directive `eslint-disable` devenue inutile).

### 3.5 🟡 Imports et conventions hétérogènes côté Dart

- mélange `import 'package:flutter_streetphare/...'` (absolu) et `import '../core/...'`
  (relatif) selon les fichiers ;
- `lib/constants/app_constants.dart` (1 fichier) coexiste avec `lib/core/config/app_config.dart` :
  deux sources de constantes, et `AppConfig` contient des URLs en dur dont un repli
  `http://10.0.2.2:3000` (émulateur) — acceptable, mais ce repli n'est pas gardé par `kDebugMode` :
  à conditionner explicitement pour éviter un repli HTTP en release.

### 3.6 🟡 Versionnage incohérent dans les commentaires

L'application est en `0.6.1-alpha` (`pubspec.yaml`), mais **29 commentaires** portent encore des
libellés `v3.0`/`v3.1`/`v3.2`/`v3.3.4`/`v3.4.0` (`ble_transport.dart`, `relay_transport.dart`,
`hive_messaging_screen.dart`, `primary.js`, `config.js`…). Le `README.md` interdit pourtant
explicitement ces libellés dans la doc. Nettoyage mécanique (remplacer par un renvoi à la date ou
au numéro d'anomalie) pour éviter de fausses pistes de bisect.

### 3.7 🟡 Nommage : collisions de noms de fichiers

Deux fichiers `app_localizations.dart` (un généré dans `lib/l10n/`, un manuel dans
`lib/core/i18n/`) et deux `bug_report_service.dart`. Le lecteur (et les résultats de recherche
globale) ne peut pas trancher sans ouvrir le fichier. Voir §2.3/§2.4 pour la résolution.
**✅ partiellement résolu le 30/12/2026** : le doublon `bug_report_service.dart` a disparu
(shim supprimé, cf. §3.2) ; il reste la collision `app_localizations.dart`, qui sera levée avec
la décision i18n du §2.4.

**✅ résolu le 30/12/2026** : `lib/core/i18n/app_localizations.dart` supprimé (§2.4) — il n'y a
plus qu'un seul fichier `app_localizations.dart` (le généré dans `lib/l10n/`).

---

## 4. Mises à jour possibles

### 4.1 Serveur Node.js (`server/`)

| Paquet | Actuel | Cible | Type |
| --- | --- | --- | --- |
| `node-cron` | 4.6.2 | 4.7.0 | mineure |
| `nodemailer` | 11.4.0 | 11.4.1 | patch |
| `nodemon` (dev) | 3.1.14 | 3.1.15 | patch — **plage déjà bumpée** par Dependabot (PR #49), il reste à faire `npm install` pour matérialiser 3.1.15 dans `node_modules` |
| `pm2` (dev) | 7.0.x | voir §1.10 | avis `moderate` (semver ReDoS) |

```powershell
cd server
npm update node-cron nodemailer nodemon
npm audit          # doit retomber à 0 si pm2 est retiré ou surchargé
npm test           # 83 tests, ~6 s
```

**✅ Fait le 30/12/2026** : `npm update` → `node-cron` 4.7.0, `nodemailer` 11.4.1,
`nodemon` 3.1.15 ; `overrides` → `semver` 7.8.6 sous `pm2` ; **`npm outdated` vide**,
**`npm audit` 0 vulnérabilité**, `npm test` 122/122. (`package-lock.json` mis à jour.)

**✅ Fait le 31/12/2026** (alerte Dependabot `ws`) : `overrides` étendus sous `pm2` à
`ws: ^8.23.4` et `js-yaml: ^4.3.3` ; dépendance directe `ws` bumpée à `^8.23.4` ;
`package-lock.json` régénéré, **`npm audit` 0 vulnérabilité**, `npm test` 134/134 — détail en §1.10.

Node.js 26.3.0 est installé localement ; la CI utilise `node-version: "22"`. Aligner (passer la CI
en 24 LTS, ou fixer `.nvmrc`/`engines` dans `package.json` pour rendre l'attendu explicite).

### 4.2 Client Flutter (`pubspec.yaml`)

| Paquet | Actuel | Résoluble | Dernière | Commentaire |
| --- | --- | --- | --- | --- |
| `hive_ce` | 2.26.7 | 2.28.1 | 2.28.1 | mineure, à prendre |
| `hive_ce_flutter` | 2.6.4 | 2.8.0 | 2.8.0 | mineure, à prendre (couplée à `hive_ce`) |
| `hive_ce_generator` (dev) | 1.13.2 | 1.13.3 | 1.13.3 | patch |
| `flutter_svg` | 2.5.1 | 2.5.1 | 2.6.0 | bloquée par une contrainte transitive |
| `wakelock_plus` | 1.8.0 | 1.8.0 | 1.8.2 | bloquée |
| `shared_preferences_android` | 2.4.27 (override) | — | 2.5.5 | **override volontaire** (cf. `pubspec.yaml:141-150`) |

```powershell
flutter pub upgrade            # applique les 4 mises à jour résolubles
flutter analyze; flutter test  # 0 problème / 532 tests attendus
```

**✅ Fait le 30/12/2026** : `hive_ce` **2.28.1**, `hive_ce_flutter` **2.8.0**,
`hive_ce_generator` **1.13.3** (+ `isolate_channel` 0.6.5, `url_launcher_android` 6.3.36) ;
`pubspec.lock` mis à jour ; `flutter analyze` **0 problème**, `flutter test` **532/532**.
Restent non résolubles (contraintes transitives, inchangées) : `flutter_svg` 2.5.1,
`wakelock_plus` 1.8.0, `cross_file`, `dbus`, `gsettings`, `jni_util`,
`material_color_utilities`, `qr`, `xml`, `vector_graphics_compiler`.

Points d'attention :
- l'`dependency_overrides` `shared_preferences_android: 2.4.27` doit être **daté et suivi** (renvoi
  à l'anomalie « Pigeon JNI / NoSuchMethodError au démarrage ») pour être levé dès que
  `jni`/`AGP 9` seront compatibles — sinon la dette devient invisible ;
- la contrainte `sdk: ">=3.6.0 <4.0.0"` est très large (Dart installé : 3.14.4). La relever
  (ex. `>=3.9.0 <4.0.0`) permet d'utiliser les API récentes et d'éviter des régressions
  silencieuses ; `scripts/check_dart_sdk.sh` vérifie déjà la cohérence en CI ;
- `flutter_launcher_icons` et `build_runner` sont en `dev_dependencies` : rien à faire.

### 4.3 Chaîne d'outils / CI

- `actions/checkout@v7`, `actions/setup-node@v7` : à jour (Dependabot suit déjà) ;
- ajouter `eslint` (§3.4), un seuil de couverture (§2.5) et, si souhaité, un `dart pub outdated`
  informatif ;
- `server/deploy/*.service` : `ExecStart=/usr/bin/node src/primary.js` sans `MemoryMax` ni
  directives de durcissement — ajouter `NoNewPrivileges=true`, `PrivateTmp=true`,
  `ProtectSystem=full` (4 lignes, surface réduite en cas de compromission).

---

## 5. Clarifications (documentation & cohérence)

### 5.1 🔴 `RAPPORT_PROJET.md` est périmé et contredit l'état réel du dépôt

Le rapport daté du 10/10/2026 liste 5 problèmes « 🔴/🟠 » **déjà corrigés** :

| Point du rapport | État vérifié le 30/12/2026 |
| --- | --- |
| « `server/.env` est versionné » | ✅ Non suivi (`git ls-files`), ignoré par `.gitignore` |
| « `server/data/store.json` est versionné » | ✅ `server/data/` entièrement ignoré |
| « `package-lock.json` ignoré » | ✅ Versionné + garde-fou explicite dans `ci.yml` |
| « `README.md` racine obsolète » | ✅ Réécrit (architecture, réseau, releases, signature) |
| « `server/README.md` annonce un serveur Dart » | ✅ Corrigé (Node.js/Express) |
| « `osmand_routing_service.dart` en double » | ✅ Un seul fichier subsiste |
| « `pubspec.yaml` = 0.4.0-alpha+4 » | ✅ `0.6.1-alpha+7`, `SECURITY.md` aligné |

**Action** : déplacer ce document dans `docs/archive/` avec un bandeau « historique », ou le
réécrire — il induit aujourd'hui en erreur (un relecteur y verra une alerte sécurité critique
inexistante).

**✅ Appliqué le 30/12/2026** : `git mv RAPPORT_PROJET.md docs/archive/RAPPORT_PROJET.md` +
bandeau d'archivage en tête (date, points corrigés, lien vers
`docs/AUDIT_TECHNIQUE_2026-12-30.md`) ; les deux rapports de `docs/audit_execution/` reçoivent
eux aussi un bandeau « 📦 ARCHIVE ». Nouveau sommaire **`docs/README.md`** (documents vivants /
archives / conventions) référencé depuis le `README.md` racine (nouvelle section
« 📚 Documentation »).

### 5.2 🟠 Références documentaires cassées

Deux renvois pointent vers des fichiers absents (vérifié) :
- `analysis_options.yaml:4` → `docs/plan_et_audit_complet_28062026.md` ;
- `lib/core/di/injection_container.dart:14` et `lib/services/bug_report_service.dart:9` →
  `docs/STREETPHARE_AUDIT_COMPLET_v2.2.0.md`.

`docs/` ne contient que `SIGNING.md`, `TESTS_HUMAINS_ANDROID.md/.csv`. **Action** : créer un
`docs/README.md` (index des documents vivants) et corriger ou retirer ces renvois.

**✅ Appliqué le 30/12/2026** — le balayage complet a révélé **16 renvois cassés** (et non 2)
vers **3 documents disparus** (`plan_et_audit_complet_28062026.md`,
`STREETPHARE_AUDIT_COMPLET_v2.2.0.md`, `reste_a_faire.md`) répartis dans
`analysis_options.yaml`, 8 `README.md` de dossier (`lib/core/*`, `lib/features/alerts`,
`lib/features/panic`) et 7 fichiers de code/test (`injection_container.dart`, `app_router.dart`,
`bug_report_screen.dart`, `bug_report_service.dart`, `server/src/sync.js`,
`test/hive_alert_database_test.dart`, `test/network_coordinator_test.dart`). Chaque lien
Markdown mort a été remplacé par une mention neutre (« audit de juin 2026 (document non
conservé) — Anomalie N3 ») qui **conserve la traçabilité de l'anomalie** sans pointer vers un
fichier inexistant. Vérification automatisée des liens locaux de la documentation : **25 liens
testés, 0 cassé**.

### 5.3 🟡 Trois sources de vérité pour les réglages côté client

`lib/constants/app_constants.dart`, `lib/core/config/app_config.dart` et
`lib/network/network_config.dart` définissent tous des hôtes/ports/timeouts. Clarifier dans
l'en-tête de chacun qui a autorité (probablement `network_config.dart` pour le réseau,
`app_config.dart` pour le reste) et supprimer les doublons.

### 5.4 🟡 `data/` à la racine : ambiguïté dangereuse

`data/{moderators,scouts,eventAdmins}.json` (vides) vs `server/data/*.json` (réellement écrits par
`moderators.js`, `scoutService.js`, `eventAdminService.js`). Éditer le fichier de la racine n'a
**aucun** effet. Supprimer le dossier racine, ou le renommer (`fixtures/`) s'il sert de jeu de
départ.

**✅ Appliqué le 30/12/2026** : dossier `data/` de la racine **supprimé** (`git rm -r data`,
3 fichiers vides ; aucune référence dans le code — les seules mentions restantes sont deux
commentaires de `server/src/auth/` qui désignent bien `server/data/`).

### 5.5 🟡 Points à expliciter dans le `README.md`

1. `lib/network/` (P2P, sync, failover) et `lib/core/network/` (client HTTP partagé, en-têtes de
   tuiles) sont **deux choses distinctes** ;
2. l'i18n réellement utilisée est `strings.dart` (ou l'inverse après la décision §2.4) ;
3. `lib/features/alerts/` et `lib/features/panic/` sont vides par conception (la logique vit dans
   `map_screen.dart` et `lib/network/collective_panic_service.dart`) ;
4. le rôle de `mcp-server/` (outillage de développement) et son absence de CI.

### 5.6 🟡 Commentaires « FIX vX.Y » : convertir en références pérennes

29 commentaires citent des versions qui n'existent plus dans le schéma de versionnage actuel
(§3.6). Remplacer par une référence stable (n° d'issue, date, nom d'anomalie) : c'est la seule
information exploitable dans six mois.

---

## 6. Plan d'action priorisé

| # | Action | Axe | Effort | Gain |
| --- | --- | --- | --- | --- |
| 1 | Retirer l'acceptation du JWT via `?token=` (`rbac.js:52`) | Sécurité | 15 min | 🔴 Fuite de jetons dans les logs — **✅ fait le 30/12/2026** (cf. §1.1) |
| 2 | Clé de rate-limit = IP + identifiant (`api.js:37-46`) | Sécurité | 30 min | 🔴 Anti-abus réellement effectif — **✅ fait le 30/12/2026** : double couche quota par identité + plafond par IP (cf. §1.2) |
| 3 | CORS liste blanche + `json limit` 256 ko + validation `z/x/y` | Sécurité | 1 h | 🟠 Surface d'attaque serveur — **✅ fait le 30/12/2026** (cf. §1.4, §1.5, §1.6) |
| 4 | Restreindre `/api/streetmedic/active` et les missions (jeton signé) | Sécurité/RGPD | 1 j | 🔴 Positions de volontaires exposées — **✅ fait le 30/12/2026** : identité auto-certifiée Ed25519 + jeton HMAC (cf. §1.3) |
| 5 | `npm update` + traiter `pm2`/`semver` ; `flutter pub upgrade` | MàJ | 30 min | 🟠 2 avis *moderate*, 6 paquets à jour — **✅ fait le 30/12/2026** (`npm audit` 0, `npm outdated` vide, `flutter pub upgrade` 5 paquets, analyze/tests verts) |
| 6 | Archiver `RAPPORT_PROJET.md` + corriger les 2 renvois `docs/` | Doc | 30 min | 🔴 Fausses alertes, liens morts — **✅ fait le 30/12/2026** (16 renvois corrigés, `docs/README.md` créé, 0 lien cassé) |
| 7 | `applicationId` définitif (sortir de `com.example.*`) | Release | 30 min | 🟠 Bloque une future publication — **✅ fait le 30/12/2026** : `be.streetphare.app` partout (Android, iOS, macOS, Linux, Windows, Dart, serveur, test) |
| 8 | Activer `strict-casts`, puis `strict-inference`/`strict-raw-types` | Normes | 1 j | 🟠 Bugs de typage dynamique — **✅ fait le 30/12/2026** : 3 modes actifs, 63 remontées corrigées, `flutter analyze` 0 problème |
| 9 | Trancher l'i18n (option A ou B) et supprimer le système mort | Structure | 2-3 j | 🟠 −140 Ko de code mort, 1 seule source — **✅ TERMINÉ le 30/12/2026** : option A, `l10n.yaml`, délégué branché, 301 clés × 4 ARB, 9 fichiers migrés, `strings.dart` + `S` + 2ᵉ `AppStrings` supprimés (cf. §2.4 et `docs/I18N.md`) |
| 10 | Supprimer `S`, le shim `bug_report_service`, `data/` racine | Structure | 1 h | 🟠 Lisibilité — **✅ fait le 30/12/2026** : `S` (étape 9), shim (étape 8), `data/` racine supprimé + dossiers `alerts`/`panic` documentés |
| 11 | Extraire `src/logger.js` + `src/middleware/rateLimits.js` | Structure | 2 h | 🟡 Dédoublonnage serveur — **✅ fait le 30/12/2026** : `logger.js` (+ `logFor`) importé par 16 modules, `rateLimits.js` (étape 2) |
| 12 | Découper `map_screen.dart` (widgets + contrôleurs) | Structure | 3-5 j | 🔴 Vélocité future — **🟡 paliers 1 à 8 faits le 30/12/2026** : 16 widgets, 15 helpers purs/snackbars/dialogues, `build` découpé en 7 sous-arbres, 3 contrôleurs (`GpsReliabilityMonitor`, `OffRouteMonitor`, `ArrivalMonitor`), signature des couches d'événements en fonction pure et cache mémoïsé `MemoizedValue` (+53 tests) (6 143 → 4 298 lignes, −30 % ; `build` 745 → 118 l. ; 532 → 592 tests) ; ⚠️ anomalie de mémoïsation `_eventGeometrySignature` documentée au §2.1 (à corriger) |
| 13 | ESLint serveur + seuil de couverture en CI | Normes | 2 h | 🟡 Garde-fous durables — **✅ fait le 30/12/2026** : `eslint@10` (0 problème, étape CI), cliquet de couverture 18 % (mesuré 19,21 %) |
| 14 | Remplacer les 59 `catch (_) {}` par un log de debug | Qualité | 2 h | 🟡 Observabilité — **✅ fait le 30/12/2026** : helper `debugIgnored(tag, e)` + 59 sites / 18 fichiers convertis |
| 15 | Script unique `scripts/dev.mjs` (fin de la dualité bash/PS) | DX | 3 h | 🟡 Facilité de codage — **✅ fait le 30/12/2026** : `dev.mjs` (12 commandes) + CONTRIBUTING §5 + docs/I18N |

**Ordonnancement conseillé** : 1 → 2 → 5 → 6 → 3 → 7 (une demi-journée pour un gain immédiat),
puis 4 et 8, puis 9-12 en tâche de fond.

---

### Annexe — commandes de vérification utilisées

```powershell
flutter analyze                                  # 0 issue
dart format --output=none --set-exit-if-changed lib test
flutter test                                     # 592 passés (532 à l'audit)
cd server; npm test                              # 83 passés
cd server; npm audit ; npm outdated --json
flutter pub outdated
git ls-files | Select-String '\.env$|data/|keystore'
```

