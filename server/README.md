# Serveur StreetPhare — Node.js / Express

> **Stack** : Node.js + Express 5 (v3.0.0 — voir `package.json`)
> **Rôle** : infrastructure serveur **optionnelle** (le mesh P2P BLE/Wi-Fi Direct est prioritaire).

Le serveur joue trois rôles :

1. **Relais WebSocket** `/mesh` — propagation des alertes entre clients hors portée BLE.
2. **API REST** `/api/*` — signalements, événements, PANIC, sync.
3. **Failover** Primary ↔ Backup — haute disponibilité derrière Caddy.

---

## Architecture

```text
[Caddy — TLS/HSTS]
    ├── :443   → 127.0.0.1:3000  (Primary)
    ├── :3001  → 127.0.0.1:3001  (Backup)
    └── :4000  → 127.0.0.1:4000  (Dashboard admin)

Primary (3000)  ⇄  Sync HTTP toutes les 30 s  ⇄  Backup (3001)
```

### Fichiers principaux

| Fichier | Rôle |
|---|---|
| `src/primary.js` | Serveur principal (Express + WebSocket + API) |
| `src/backup.js` | Serveur de secours (failover) |
| `src/sync.js` | Synchronisation Primary ↔ Backup |
| `src/store.js` | Stockage en mémoire + persistance (`data/store.json`) |
| `src/config.js` | Configuration centralisée (.env) + garde-fous production |
| `src/middleware/auth.js` | Authentification JWT + RBAC |
| `src/routes/api.js` | Routes REST + WebSocket `/mesh` et `/admin` |
| `src/services/versionCheck.js` | Kill switch applicatif — réponse de `GET /api/version/check` |
| `scripts/build-sea.js` | Build Single Executable (Node SEA) |

---

## Installation & lancement

```bash
cd server
cp .env.example .env      # renseignez MASTER_KEY, JWT_SECRET, ADMIN_HASH
npm install

npm run dev:primary       # Primary  sur :3000
npm run dev:backup        # Backup   sur :3001
```

> ⚠️ **Production** : `config.js` refuse de démarrer avec les clés par défaut.
> Générez des secrets forts :

> ```bash
> openssl rand -hex 32                       # MASTER_KEY / JWT_SECRET
> node -e "require('bcryptjs').hash('motdepasse', 12).then(console.log)"   # ADMIN_HASH
> ```

---

## Endpoints HTTP

Toutes les routes de ce tableau sont montées **sous `/api`** (`src/primary.js`,
`src/backup.js`) et définies dans **`src/routes/api.js`** — ce fichier est la
source de vérité si une route évolue.

| Méthode | Route | Description |
|---|---|---|
| GET | `/api/ping` | Heartbeat (heartbeat client + failover) |
| GET | `/api/version/check` | Kill switch : version minimale acceptée par l'application |
| GET | `/api/status` | Topologie / état du serveur |
| GET | `/api/config` | Configuration runtime (consensus, TTL, densité…) |
| POST | `/api/alerts` | Créer un signalement |
| GET | `/api/alerts/active` | Signalements actifs |
| GET | `/api/alerts/:id` | Détail d'un signalement |
| POST | `/api/alerts/:id/vote` | Voter (consensus) |
| POST | `/api/alerts/:id/verify`, `/reject`, `/void` | Validation / rejet / annulation (rôles) |
| GET | `/api/alerts/validation-requests` | Demandes de validation en attente |
| GET | `/api/events`, `/api/events/:code` | Catalogue d'événements / détail + QR |
| POST | `/api/events/join`, `/api/events/create` | Rejoindre / créer un événement |
| POST | `/api/events/submit` | Soumission publique d'un événement (page vitrine) |
| POST | `/api/panic/collective` | Alerte PANIC collective |
| POST | `/api/bug-report` | Rapport de bug envoyé par l'application (**persisté** dans `store.json`) |
| GET | `/api/bug-reports`, `/api/bug-reports/:id` | Liste (`?limit=&offset=`) / détail des rapports (admin) |
| DELETE | `/api/bug-reports/:id` | Supprime un rapport (admin) |
| DELETE | `/api/bug-reports?confirm=1` | Supprime **tous** les rapports (admin, confirmation obligatoire) |
| GET | `/api/mesh/sync` | Rattrapage des messages mesh (store-and-forward) |
| GET | `/api/route`, `/api/route/cache` | Itinéraire piéton (graphe + tuiles OSM) / état du cache |
| POST | `/api/auth/login`, `/api/auth/verify`, `/api/auth/change-password` | Authentification (JWT) |
| POST | `/api/sync/alert`, `/api/sync/event`, `/api/sync/tombstone`, `/api/sync-push`, `/api/sync/check`, `/api/sync/full` | Synchronisation Primary ↔ Backup |
| GET | `/api/sync-check` | Test de fraîcheur (failover client) |
| GET | `/api/invite` | Validation d'une invitation |

Groupes de routes complémentaires :

| Préfixe | Fichier | Contenu |
|---|---|---|
| `/api/admin/*` | `src/routes/admin.js` | Modération, comptes, configuration (JWT + RBAC) |
| `/api/admin/events/*` | `src/routes/adminEvents.js` | Gestion des événements + file « en attente » (Primary uniquement) |
| `/api/admin/simulation/*` | `src/routes/simulation.js` | Outils de simulation (démo / tests de charge) |
| `/api/streetmedic/*` | `src/routes/streetmedic.js` | Demandes, missions et suivi street-medic |

> ⚠️ Il n'existe **pas de route `/healthz`** : le heartbeat et le failover
> utilisent `GET /api/ping` (cf. `lib/network/failover_manager.dart`,
> `lib/network/server_heartbeat_service.dart`) et la configuration distribuée
> passe par `GET /api/config` (`src/runtimeConfig.js`).

> 🛑 **Kill switch applicatif** — `GET /api/version/check`
> (`src/services/versionCheck.js`) : renvoie la version minimale acceptée par
> l'application, consommée au démarrage par le client
> (`lib/services/version_check_service.dart`).
>
> ```json
> { "min_required": "0.6.2-alpha", "url": "https://github.com/Deolin/StreetPhare/releases",
>   "message": "", "enabled": true, "server_time": "…" }
> ```
>
> En dessous de `min_required`, l'application affiche un dialogue non fermable
> et **coupe ses émissions réseau**. Pilotage :
> - **à chaud** : `PUT /api/admin/config` → `versionCheck.enabled` /
>   `.minRequired` / `.updateUrl` / `.message` (onglet « Kill switch » de
>   `/admin/config.html`) ;
> - **au démarrage** : variables `VERSION_CHECK_ENABLED`, `MIN_REQUIRED_VERSION`,
>   `UPDATE_URL`, `VERSION_CHECK_MESSAGE` (voir `.env.example`).
>
> ⚠️ Par défaut `MIN_REQUIRED_VERSION=0.0.0` : dispositif **armé mais inactif**
> (aucune version publiée n'est inférieure à `0.0.0`). `enabled=false` désarme
> complètement le blocage.

### Rapports de bug — persistance, consultation, suppression

- **Envoi (application)** : `POST /api/bug-report` → enregistré dans le store et
  **écrit sur disque** (`data/store.json`, clé `bugReports`, 1 000 rapports max ;
  au-delà, les plus anciens sont évincés). Le fichier est relu au démarrage : les
  rapports **survivent aux redémarrages**.
- **Synchro Primary ↔ Backup** : `exportAll()` / `importAll()` transportent les
  rapports (fusion par `id`, ni doublon ni perte) → un rapport reçu par le Backup
  reste visible depuis le dashboard du Primary.
- **Côté application** (`lib/features/bug_report/`) : chaque rapport est stocké
  localement (Hive) **avant** tout envoi (store-then-delete). Un rapport qui
  échoue n'est **jamais supprimé** : il reste en file et est réessayé (après 8
  échecs, une tentative toutes les 6 h).
- **Dashboard** (`/admin` → onglet « 🐞 Bugs ») : liste filtrable + compteur,
  détail complet (message, stack, logs, device), bouton 🗑 par rapport,
  « 🧹 Tout supprimer », et mise à jour temps réel (`bug_report_new`,
  `bug_reports_changed` sur le WebSocket admin).

### Journal d'audit — traçabilité des actions d'administration

- Le middleware `services/auditLog.js` enregistre **toute requête mutante**
  (POST / PUT / PATCH / DELETE) sur `/api/admin/*`, `/api/auth/*`,
  `/api/streetmedic/*` et `/api/bug-reports*` dans `store.auditLog`
  (persisté dans `data/store.json`, 2 000 entrées max, synchronisé
  Primary ↔ Backup) avec :
  - **acteur** : nom + rôle (`superadmin`, `admin`, `moderator`,
    `event_admin`, `scout`, ou `anonyme` pour une tentative non authentifiée) ;
  - **action** lisible (« Validation d'un signalement », « Suppression d'une
    zone de géorepérage », « Modification de la configuration (dont kill
    switch) », « Connexion administrateur »…) + route normalisée ;
  - **résultat** (code HTTP, succès/échec, durée), **IP** ;
  - **corps de requête expurgé** : mots de passe, jetons et clés sont remplacés
    par `***` avant stockage.
- Les lectures (`GET`) ne sont pas journalisées ; les connexions (réussies ou
  non) le sont.
- **Consultation** : `GET /api/admin/audit-log` — **superadmin uniquement**
  (`requireOwner` : l'Admin Global reçoit `403`). Filtres : `actor`, `role`,
  `method`, `status`, `q`, `since`, `until`, `limit`, `offset`.
- **Dashboard** (`/admin` → onglet « 📜 Audit », visible du seul superadmin) :
  liste filtrable, détail d'une entrée, pagination, export JSON, mise à jour
  temps réel (`audit_log` sur le WebSocket admin).

## WebSocket

| Route | Description |
|---|---|
| `/mesh` | Relais maillage P2P (propagation des alertes et messages) |
| `/admin-ws` | Flux temps réel du dashboard administrateur (JWT en query) |

Le dashboard admin statique est servi sur `/admin`, les assets sur `/public`.

### Panneau de simulation (`/admin` → onglet « 🧪 Simulation »)

Désactivé en production (`NODE_ENV=production` → `404` sur
`/api/admin/simulation/*`, onglet masqué). Il permet de tester l'application de
bout en bout **sans se déplacer** :

| Outil | Rôle |
|---|---|
| 🚀 Scénarios 1 clic | `manifestation`, `festival`, `barrage` : alertes + PANIC + bots |
| 🛰 **GPS virtuel** | déplace un appareil fictif le long d'un trajet (vitesse, boucle, pas-à-pas, téléportation) |
| 🖱 Générateur point & clic | pose une entité sur la carte (police, danger, PANIC, safe zone, zone, point de passage, street-medic) |
| 🤖 Bots | utilisateurs virtuels qui errent autour du centre de la carte |
| 🗳 Consensus | votes simulés sur une alerte (ou toutes les alertes `simulated`) |
| 💬 Tchat P2P | injection de messages de tchat |
| 🧾 Journal | historique des actions déclenchées depuis le panneau |
| 🧹 Purge | supprime toutes les entités `simulated: true` (+ arrête le GPS virtuel) |

#### GPS virtuel — routes (`/api/admin/simulation/gps/*`)

| Méthode | Route | Corps / effet |
|---|---|---|
| GET | `/gps` | état complet : trajet, position, cap, trace, progression, ETA, événements |
| POST | `/gps/route` | `{ points: [[lat,lng], …] }` — polyligne (ex. `routes[0].points` de `GET /api/route`) |
| POST | `/gps/point` | `{ lat, lng }` — ajoute un point au trajet (tracé au clic) |
| POST | `/gps/play` · `/gps/pause` · `/gps/stop` | lecture temps réel (1 tick/s) · pause · retour au départ |
| POST | `/gps/step` | `{ seconds }` — avance manuelle (pas-à-pas, sans lecture) |
| POST | `/gps/speed` | `{ kmh }` — 0,1 à 200 (défaut 5 km/h) |
| POST | `/gps/loop` | `{ loop: true }` — lecture en boucle |
| POST | `/gps/teleport` | `{ lat, lng }` — déplace l'appareil (recalé sur le point du trajet le plus proche) |
| POST | `/gps/clear` | efface trajet, trace et journal d'événements |

Chaque tick diffuse :

- aux **admins** : `sim_gps_update` (position, cap, vitesse, progression, ETA,
  trace, zones couvertes) et `sim_gps_event` (entrée/sortie de zone de
  géorepérage, boucle, arrivée, téléportation…) ;
- aux **clients mesh/mobiles** : `{ kind: 'sim_gps', lat, lng, heading,
  speedMps, accuracy }`.

> 📱 **Boucle de bout en bout** : l'application Flutter en **mode debug**
> consomme `kind: 'sim_gps'` et l'injecte dans `GeofencingService`
> (`lib/network/p2p_mesh_service.dart` → `_applySimulatedGps`) : le téléphone
> ou le poste desktop se croit réellement en mouvement (géorepérage, demandes
> de validation de proximité, zones sûres…). En release, l'injection est
> inactive (`kDebugMode`).

**Recette type, sans quitter son bureau** :

1. `/admin` → onglet **Simulation** → « 🛣 Itinéraire A→B » : cliquer le départ
   puis l'arrivée (calcul routier serveur, profil piéton ou voiture) ;
2. poser une **Safe Zone** et une **alerte** sur le trajet (générateur ou scénario) ;
3. « ▶ Lire » (vitesse réglable, boucle possible) : le marqueur se déplace, la
   trace se dessine, le journal du trajet affiche les entrées/sorties de zone ;
4. sur l'appareil (build **debug** connecté au même serveur), vérifier la
   réception : alerte de proximité, question « le danger est-il toujours là ? »,
   missions street-medic…

---

## Routage dynamique mondial (tuiles OSM)

Le serveur peut calculer des itinéraires **partout dans le monde**, sans
fichier de carte pré-construit pour chaque région :

1. **Graphe statique Fleurus** (si présent) : réponse instantanée, hors-ligne.
2. **Tuiles OSM dynamiques** : pour toute autre zone, le serveur découpe la
   bbox départ/arrivée en tuiles (`0.1°` ≈ 11 × 7 km), télécharge via
   **Overpass** uniquement les routes (`way["highway"]`) de chaque tuile,
   construit les graphes piéton + voiture et les **met en cache sur disque** :
   ```
   server/data/tiles/<x>_<y>/{meta.json, foot.graph.json, car.graph.json}
   ```
   Les tuiles voisines sont fusionnées via leurs **nœuds OSM partagés** (IDs),
   ce qui assure la continuité des itinéraires multi-tuiles.
3. **Rétention 30 jours sans utilisation** : chaque utilisation d'une tuile
   met à jour `lastUsedAt` ; une purge horaire (et au démarrage) supprime les
   tuiles inutilisées depuis plus de `ROUTING_TILE_TTL_DAYS` (30 j par défaut).

Limites & repli :
- Un itinéraire nécessitant plus de `ROUTING_MAX_TILES_PER_ROUTE` tuiles
  (6 par défaut, soit ~30-40 km) n'est pas routé par le serveur → **404** →
  le client bascule sur OSRM FOSSGIS (données complètes).
- Overpass indisponible → même repli OSRM.
- Politique Overpass : 1 requête à la fois, User-Agent identifiant, bascule
  automatique entre `ROUTING_OVERPASS_URLS`.

### Configuration (`.env`)

| Variable | Défaut | Description |
|---|---|---|
| `ROUTING_GRAPH_DIR` | `server/data` | Dossier des graphes statiques `fleurus.graph.json` / `fleurus.car.graph.json` (non versionnés — générés par `node scripts/build_routing_graph.js`) |
| `ROUTING_TILE_CACHE_DIR` | `server/data/tiles` | Dossier de cache des tuiles |
| `ROUTING_TILE_TTL_DAYS` | `30` | Jours sans utilisation avant suppression |
| `ROUTING_TILE_SIZE_DEG` | `0.1` | Taille d'une tuile (degrés) |
| `ROUTING_MAX_TILES_PER_ROUTE` | `6` | Tuiles max par itinéraire |
| `ROUTING_OVERPASS_URLS` | overpass-api.de, kumi.systems | Endpoints Overpass |
| `ROUTING_TILE_FETCH_TIMEOUT_MS` | `25000` | Timeout téléchargement tuile |

### Diagnostic

```bash
GET /api/route/cache   # liste des tuiles en cache, dernière utilisation, expiration
```

---

## Build autonome (Node SEA)

```bash
npm run build:all          # produit streetphare-primary.exe / -backup.exe
```

---

## Configuration (.env)

| Variable | Défaut | Description |
|---|---|---|
| `SERVER_TYPE` | `PRIMARY` | `PRIMARY` ou `BACKUP` |
| `SERVER_HOST` / `SERVER_PORT` | `0.0.0.0` / `3000` | Écoute HTTP |
| `PARTNER_URL` | `http://127.0.0.1:3001` | URL du serveur partenaire |
| `MASTER_KEY` | *(dev)* | Clé AES-256-CBC (partagée Primary/Backup) |
| `JWT_SECRET` | *(dev)* | Secret JWT (HS256, min 32 caractères) |
| `ADMIN_HASH` | *(dev)* | Hash bcrypt du mot de passe admin (12 rounds) |
| `CONSENSUS_THRESHOLD` | `3` | Votes requis pour valider un signalement |
| `SYNC_INTERVAL_SECONDS` | `30` | Intervalle de synchronisation |
| `VERSION_CHECK_ENABLED` | `true` | Kill switch : coupe-circuit général (`false` = aucun blocage) |
| `MIN_REQUIRED_VERSION` | `0.0.0` | Kill switch : version minimale acceptée (`0.0.0` = inactif) |
| `UPDATE_URL` | releases GitHub | Kill switch : page ouverte par « Mettre à jour » |
| `VERSION_CHECK_MESSAGE` | *(vide)* | Kill switch : message affiché en complément |

> 🔐 `MASTER_KEY`, `JWT_SECRET` et `ADMIN_HASH` ne sont **jamais** versionnés
> (voir `.gitignore`). Seul `.env.example` sert de modèle.

---

*Licence GPLv3 — voir `../LICENSE`.*
