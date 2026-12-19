# OpenTripPlanner (OTP) — Itinéraires « transports en commun »

Ce dossier contient le déploiement d'**OpenTripPlanner 2**, le moteur de
routage multi-paliers (marche + bus/tram/train) utilisé par le profil
« transit » de l'application StreetPhare.

Le client Flutter interroge l'**API GTFS GraphQL** d'OTP :

```
POST https://streetphare.ddns.net/otp/gtfs/v1
Content-Type: application/json
{"query": "query plan(...) {...}", "variables": {...}}
```

> ⚠️ L'ancienne **API REST** `/otp/routers/default/plan` a été **supprimée
> d'OTP en 2025**. Le client (`OpenTripPlannerService`) a été migré vers
> `/otp/gtfs/v1` (voir `lib/features/routing/infrastructure/open_trip_planner_service.dart`).

Caddy route `/otp/*` vers le conteneur OTP (`127.0.0.1:8080`) — voir `../Caddyfile`.
Le GraphQL est accessible sur `/otp/gtfs/v1` et le client de test GraphiQL sur `/graphiql`.

---

## Prérequis

- **Docker** (avec docker compose).
- **RAM** : ~4 Go pour une région (Wallonie), ~6-8 Go pour la Belgique entière.
- Ports 80/443 publics déjà gérés par Caddy (OTP n'écoute qu'en local).

## Données d'entrée

| Type | Source par défaut | Remarque |
|---|---|---|
| OSM (réseau viaire) | `https://download.geofabrik.de/europe/belgium-latest.osm.pbf` | Belgique entière (~600 Mo). Pour alléger : utiliser un extrait de Wallonie. |
| GTFS (bus) | `https://opendata.tec-wl.be/GTFSV3/TEC-GTFSV3.zip` | TEC Wallonie (bus). |
| GTFS (train) | `https://gtfs.irail.be/nmbs/gtfs/latest.zip` | SNCB/NMBS (trains) via iRail — optionnel, ignoré si indisponible. |

Les URLs sont surchargeables via les variables d'environnement
`STREETPHARE_OSM_PBF_URL`, `STREETPHARE_GTFS_URL` et
`STREETPHARE_GTFS_SNCB_URL` (valeur vide = pas de flux train).

## 1. Construire le graphe

```bash
cd server/otp
./build-graph.sh
```

Le script télécharge `osm.pbf` + `gtfs-tec.zip` dans `./data`, copie
`build-config.json`, puis construit le graphe via :

```bash
docker run --rm \
  -e JAVA_TOOL_OPTIONS='-Xmx6g' \
  -v "$(pwd)/data:/var/opentripplanner" \
  docker.io/opentripplanner/opentripplanner:latest \
  --build --save
```

> ⚠️ Le nom du fichier GTFS doit contenir « gtfs » (exigence OTP).

## 2. Démarrer le service

### Option A — Docker

```bash
cd server/otp
docker compose up -d
```

### Option B — Sans Docker (Java 25+)

OTP2 ≥ 2.10 requiert **Java 25** (`java -version`). Télécharger le JAR
« shaded » depuis Maven Central :

```
https://repo1.maven.org/maven2/org/opentripplanner/otp-shaded/2.10.0/otp-shaded-2.10.0.jar
```

Construire puis servir le graphe (depuis `server/otp/data`, qui contient
`osm.pbf`, `gtfs-tec.zip`, `gtfs-sncb.zip`, `build-config.json`) :

```powershell
cd server\otp\data
java -Xmx8g -jar ..\otp-shaded-2.10.0.jar --build --save .   # ~10-30 min (Belgique)
java -Xmx8g -jar ..\otp-shaded-2.10.0.jar --load .           # écoute 0.0.0.0:8080
```

`--load` implique `--serve`. Des scripts `.bat` équivalents sont fournis :

- `server\otp\build-graph.bat` — construit `data\graph.obj` (rebuild périodique des GTFS) ;
- `server\otp\run-otp.bat` — démarre le serveur 8080 (ne fait rien s'il écoute déjà).

Pour un démarrage automatique sous Windows : raccourci/`.cmd` dans
`%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup` (utilisateur courant,
sans admin — voir `StreetPhareOTP.cmd`), ou service Windows via NSSM.
Mettre à jour les GTFS TEC/SNCB puis relancer `build-graph.bat` et
`run-otp.bat` environ une fois par semaine.

Vérifier :

```bash
docker compose logs -f otp
```

## 3. Tester

```bash
curl -X POST "https://streetphare.ddns.net/otp/gtfs/v1" \
  -H "Content-Type: application/json" \
  -d '{"query":"query plan($from: InputCoordinates!, $to: InputCoordinates!, $date: String!, $time: String!, $numItineraries: Int!) { plan(from: $from, to: $to, date: $date, time: $time, numItineraries: $numItineraries) { itineraries { duration legs { mode route { shortName } } } } }","variables":{"from":{"lat":50.4828,"lon":4.5492},"to":{"lat":50.4802,"lon":4.5448},"date":"2026-12-19","time":"12:00:00","numItineraries":3}}'
```

Une réponse JSON avec `data.plan.itineraries` non vide = OTP fonctionnel.

## Dépannage

- **HTTP 502 sur `/otp/...`** : le conteneur `streetphare-otp` n'est pas
  démarré (`docker compose up -d`) ou le graphe est absent
  (`./build-graph.sh` n'a pas été exécuté → `data/graphs/` manquant).
- **`itineraries` vide** : vérifier que la date demandée est couverte par
  `transitServiceStart/End` (`build-config.json`) et que les GTFS couvrent
  la région (TEC = Wallonie, SNCB = Belgique).
- Tant qu'OTP est indisponible, le client affiche un itinéraire **piéton de
  repli** avec l'avertissement « Transports en commun indisponibles ».

## 4. Redéployer après mise à jour des données

Re-télécharger + reconstruire le graphe :

```bash
cd server/otp
./build-graph.sh
docker compose restart otp
```

## Remarques

- **Mémoire** : ajuster `JAVA_TOOL_OPTIONS` dans `docker-compose.yml` et
  `build-graph.sh` selon la taille de l'extrait OSM.
- **Région plus légère** : Geofabrik propose des extraits régionaux
  (ex. Wallonie) — remplacer l'URL OSM par l'extrait correspondant pour
  réduire RAM et temps de build.
- **Multi-opérateurs** : déposer plusieurs fichiers `*.gtfs*.zip` dans `./data`
  (ex. TEC + SNCB) avant `./build-graph.sh`.
