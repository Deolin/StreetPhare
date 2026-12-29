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
| POST | `/api/bug-report` | Rapport de bug envoyé par l'application |
| GET | `/api/bug-reports`, `/api/bug-reports/:id` | Liste / détail des rapports (admin) |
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

> ⚠️ **Kill switch inactif** : `GET /api/version/check` — appelé par le client
> (`lib/services/version_check_service.dart`, réponse attendue
> `{ min_required, url }`) — **n'est pas implémenté côté serveur**. L'appel
> renvoie donc 404 (ignoré silencieusement par l'application). Tant que cette
> route n'existe pas, la désactivation à distance décrite dans `README.md` /
> `SECURITY.md` n'est pas opérationnelle.

## WebSocket

| Route | Description |
|---|---|
| `/mesh` | Relais maillage P2P (propagation des alertes et messages) |
| `/admin-ws` | Flux temps réel du dashboard administrateur (JWT en query) |

Le dashboard admin statique est servi sur `/admin`, les assets sur `/public`.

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

> 🔐 `MASTER_KEY`, `JWT_SECRET` et `ADMIN_HASH` ne sont **jamais** versionnés
> (voir `.gitignore`). Seul `.env.example` sert de modèle.

---

*Licence GPLv3 — voir `../LICENSE`.*
