# Serveur StreetPhare — Node.js / Express

> **Stack** : Node.js + Express 4 (v3.0.0)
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

| Méthode | Route | Description |
|---|---|---|
| GET | `/api/ping` | Heartbeat (utilisé par le failover client) |
| GET | `/healthz` | Healthcheck failover |
| GET | `/status` | Topologie complète |
| GET | `/api/version/check` | Kill Switch version |
| GET | `/v1/events` | Catalogue événements |
| GET | `/v1/events/:id` | Détail événement + QR |
| POST | `/v1/reports` | Signalement danger |
| GET | `/v1/reports` | Liste signalements |
| POST | `/v1/panic` | Alerte PANIC |

## WebSocket

| Route | Description |
|---|---|
| `/mesh` | Relais maillage P2P (propagation des alertes) |
| `/admin` | Dashboard administrateur (validation des signalements) |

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
