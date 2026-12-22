# Données OSM — Moteur de routage piéton StreetPhare

## Emplacement attendu du fichier

```text
android/app/src/main/assets/osm/fleurus.osm.pbf   ← fourni dans le dépôt (~630 Ko)
android/app/src/main/assets/osm/fleurus.osm       ← XML (Overpass Turbo, non versionné)
```

Le plugin accepte **PBF** (`.osm.pbf`) **ou** XML (`.osm` / `.osm.xml`),
essayés dans cet ordre (cf. `OSM_ASSET_CANDIDATES` dans
`OsmAndBridgePlugin.kt`).

L'extrait **PBF** de la zone de Fleurus (72 182 nœuds, 15 341 ways, ~630 Ko)
est **versionné** : le moteur GraphHopper embarqué fonctionne sans étape
manuelle. Il remplace l'ancien extrait XML `fleurus.osm` (10,7 Mo) — même
contenu, mais ~17× plus léger dans l'APK et bien plus rapide à importer.

---

## Régénérer `fleurus.osm.pbf`

### Option 1 — Script du dépôt (Overpass, recommandée)

```bash
node scripts/fetch_fleurus_osm.js
```

Le script demande l'extrait directement en PBF à Overpass et écrit
`fleurus.osm.pbf` (repli XML si Overpass ne renvoie pas de PBF).

### Option 2 — Geofabrik + osmium

Télécharger l'extrait Belgique puis découper avec `osmium` :

```bash
# 1. Télécharger la Belgique
curl -O https://download.geofabrik.de/europe/belgium-latest.osm.pbf

# 2. Découper la zone de Fleurus (bounding box ~6 km autour)
#    bbox : minLon=4.50 minLat=50.44 maxLon=4.60 maxLat=50.52
osmium extract --bbox 4.50,50.44,4.60,50.52 belgium-latest.osm.pbf --output fleurus.osm.pbf --overwrite

# 3. Copier dans les assets
cp fleurus.osm.pbf android/app/src/main/assets/osm/fleurus.osm.pbf
```

### Option 3 — Convertir un XML existant en PBF (pyosmium)

C'est ainsi que l'extrait versionné a été produit depuis l'ancien
`fleurus.osm` (XML). Pour refaire la conversion depuis un XML frais (export
Overpass Turbo → OpenStreetMap **XML**, ou JOSM) :

```bash
pip install osmium
```

```python
# convert_osm_to_pbf.py — convertit fleurus.osm (XML) en fleurus.osm.pbf
import osmium


class Copy(osmium.SimpleHandler):
    def __init__(self, w):
        super().__init__()
        self.w = w

    def node(self, n):
        self.w.add_node(n)

    def way(self, w):
        self.w.add_way(w)

    def relation(self, r):
        self.w.add_relation(r)


writer = osmium.SimpleWriter('fleurus.osm.pbf')
Copy(writer).apply_file('fleurus.osm')
writer.close()
```

> Le XML doit être ordonné « nœuds avant ways » et sans IDs de nœuds en
> double (GraphHopper l'exige) : `node scripts/fix_osm_order.js fleurus.osm`
> s'en charge. Le PBF produit conserve cet ordre.

Un fichier XML placé directement dans `assets/osm/fleurus.osm` reste accepté
par le plugin (repli si aucun PBF n'est présent).

---

## Attribution obligatoire (ODbL 1.0)

```text
© OpenStreetMap contributors — openstreetmap.org/copyright
Ce fichier est sous licence Open Data Commons Open Database License (ODbL) v1.0.
Voir : https://opendatacommons.org/licenses/odbl/1-0/
```

---

## Comportement si le fichier est absent

- GraphHopper ne peut pas s'initialiser → `engineReady = false`
- `OsmAndRoutingService` bascule automatiquement sur :
  1. GraphHopper HTTP local (`127.0.0.1:8080`)
  2. OSRM public (`router.project-osrm.org`)

Le log Android affichera :

```text
W/StreetPhare.OsmAndBridge: Fichier OSM absent — moteur désactivé.
    Placez le fichier dans assets/osm/fleurus.osm.pbf
```

---

## Taille estimée

| Zone | Taille .pbf |
|------|-------------|
| **Fleurus seul (~6 km²) — extrait du dépôt** | **~0,6 Mo** (PBF) · 10,7 Mo en XML |
| Arrondissement de Charleroi | ~25 MB |
| Province du Hainaut | ~80 MB |

> ⚠️ Les fichiers >50 MB peuvent ralentir le premier démarrage
> (construction du graphe GraphHopper). Le cache est ensuite persistant.
