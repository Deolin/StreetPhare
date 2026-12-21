// server/src/services/osmGraphBuilder.js
//
// Construction des graphes de routage (piéton + voiture) à partir d'un
// document OSM XML (Overpass ou extrait local).
//
// Partagé entre :
//   - scripts/build_routing_graph.js (graphe statique Fleurus) ;
//   - server/src/services/tileRouting.js (tuiles OSM téléchargées à la
//     demande, monde entier, mises en cache 30 jours sans utilisation).
//
// Format de sortie de chaque graphe :
//   {
//     meta: { profile, nodes, ways, edges, generatedAt, source? },
//     nodes: [[lat, lon], ...],
//     ids:   [osmNodeId, ...],          // identité OSM pour fusionner les tuiles
//     adj:   [[[voisin, distanceM], ...], ...],
//   }

'use strict';

// Types de route non praticables à pied.
const NON_WALKABLE = new Set([
  'motorway', 'motorway_link', 'trunk', 'trunk_link',
  'raceway', 'construction', 'proposed',
]);

// Pondération piétonne (multiplicateur de distance) : on préfère les chemins
// piétons aux routes majeures. Valeur par défaut : 1.5 (route inconnue).
const HIGHWAY_WEIGHT = {
  footway: 1.0, pedestrian: 1.0, path: 1.0, steps: 1.1,
  corridor: 1.0, living_street: 1.0, residential: 1.1,
  service: 1.2, track: 1.2, unclassified: 1.2,
  tertiary: 1.4, secondary: 1.6, primary: 1.8,
};

// Types de route carrossables (accessibles en voiture).
const CAR_ACCESSIBLE = new Set([
  'motorway', 'motorway_link', 'trunk', 'trunk_link',
  'primary', 'primary_link', 'secondary', 'secondary_link',
  'tertiary', 'tertiary_link', 'unclassified', 'residential',
  'living_street', 'service',
]);

const ONEWAY_FORWARD = new Set(['yes', 'true', '1']);
const ONEWAY_BACKWARD = new Set(['-1', 'reverse']);

function toRad(d) {
  return (d * Math.PI) / 180;
}

function haversine(aLat, aLon, bLat, bLon) {
  const R = 6371000;
  const dLat = toRad(bLat - aLat);
  const dLon = toRad(bLon - aLon);
  const s =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(toRad(aLat)) * Math.cos(toRad(bLat)) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(s));
}

/**
 * Construit les graphes piéton et voiture depuis un document OSM XML.
 *
 * @param {string} xml Contenu XML (Overpass `out body` ou extrait local).
 * @returns {{foot: object, car: object}}
 */
function parseOsmGraphsFromXml(xml) {
  const lines = String(xml || '').split(/\r?\n/);
  const nodes = []; // [lat, lon]
  const ids = []; // identifiants OSM des nœuds
  const idToIndex = new Map();
  const footAdjMap = new Map(); // index -> Map(voisin -> [distance, highwayIdx]) [piéton]
  const carAdjMap = new Map(); // index -> Map(voisin -> [distance, highwayIdx]) [voiture]

  // Table des valeurs `highway=*` rencontrées (métadonnées par arête).
  const highways = [];
  const highwayIdx = new Map();
  const highwayIndex = (h) => {
    if (!highwayIdx.has(h)) {
      highwayIdx.set(h, highways.length);
      highways.push(h);
    }
    return highwayIdx.get(h);
  };

  let curWay = null;
  let footWayCount = 0;
  let carWayCount = 0;
  let footEdgeCount = 0;
  let carEdgeCount = 0;

  const addFootEdge = (a, b, dist, hIdx) => {
    if (a === b) return;
    if (!footAdjMap.has(a)) footAdjMap.set(a, new Map());
    if (!footAdjMap.has(b)) footAdjMap.set(b, new Map());
    const am = footAdjMap.get(a);
    const bm = footAdjMap.get(b);
    if (dist < ((am.get(b) || [Infinity])[0])) {
      am.set(b, [dist, hIdx]);
      bm.set(a, [dist, hIdx]);
      footEdgeCount++;
    }
  };

  // Arête ORIENTÉE (sens unique) pour le graphe voiture.
  const addCarEdge = (a, b, dist, hIdx) => {
    if (a === b) return;
    if (!carAdjMap.has(a)) carAdjMap.set(a, new Map());
    const am = carAdjMap.get(a);
    if (dist < ((am.get(b) || [Infinity])[0])) {
      am.set(b, [dist, hIdx]);
      carEdgeCount++;
    }
  };

  for (const raw of lines) {
    const t = raw.trim();
    if (t.startsWith('<node ')) {
      const m = t.match(/id="(\d+)"\s+lat="([-\d.]+)"\s+lon="([-\d.]+)"/);
      // Ignore les doublons de nœud (la sortie Overpass peut ré-émettre un
      // nœud déjà présent) pour ne garder qu'un seul index par ID.
      if (m && !idToIndex.has(m[1])) {
        idToIndex.set(m[1], nodes.length);
        nodes.push([parseFloat(m[2]), parseFloat(m[3])]);
        ids.push(Number(m[1]));
      }
    } else if (t.startsWith('<way ')) {
      curWay = { refs: [], highway: null, oneway: null, junction: null };
    } else if (t.startsWith('<nd ') && curWay) {
      const m = t.match(/ref="(\d+)"/);
      if (m) curWay.refs.push(m[1]);
    } else if (t.startsWith('<tag ') && curWay) {
      const m = t.match(/k="([^"]+)"\s+v="([^"]*)"/);
      if (m) {
        if (m[1] === 'highway') curWay.highway = m[2];
        else if (m[1] === 'oneway') curWay.oneway = m[2];
        else if (m[1] === 'junction') curWay.junction = m[2];
      }
    } else if (t.startsWith('</way>')) {
      if (curWay && curWay.highway) {
        const refs = curWay.refs;
        const hIdx = highwayIndex(curWay.highway);

        // ── Graphe piéton ────────────────────────────────────────────
        if (!NON_WALKABLE.has(curWay.highway)) {
          footWayCount++;
          const mult = HIGHWAY_WEIGHT[curWay.highway] || 1.5;
          for (let i = 0; i + 1 < refs.length; i++) {
            const a = idToIndex.get(refs[i]);
            const b = idToIndex.get(refs[i + 1]);
            if (a === undefined || b === undefined) continue;
            const dist = haversine(nodes[a][0], nodes[a][1], nodes[b][0], nodes[b][1]);
            addFootEdge(a, b, Math.round(dist * mult), hIdx);
          }
        }

        // ── Graphe voiture (routes carrossables + sens uniques) ─────
        if (CAR_ACCESSIBLE.has(curWay.highway)) {
          carWayCount++;
          const isOnewayForward =
            ONEWAY_FORWARD.has(curWay.oneway) ||
            curWay.junction === 'roundabout' ||
            curWay.junction === 'circular';
          const isOnewayBackward = ONEWAY_BACKWARD.has(curWay.oneway);
          for (let i = 0; i + 1 < refs.length; i++) {
            const a = idToIndex.get(refs[i]);
            const b = idToIndex.get(refs[i + 1]);
            if (a === undefined || b === undefined) continue;
            const dist = Math.round(
              haversine(nodes[a][0], nodes[a][1], nodes[b][0], nodes[b][1]),
            );
            if (!isOnewayBackward) addCarEdge(a, b, dist, hIdx);
            if (!isOnewayForward) addCarEdge(b, a, dist, hIdx);
          }
        }
      }
      curWay = null;
    }
  }

  const serialize = (adjMap) =>
    nodes.map((_, i) => {
      const m = adjMap.get(i);
      if (!m) return [];
      return Array.from(m.entries()).map(([to, d]) => [to, d[0], d[1]]);
    });

  const nowIso = new Date().toISOString();
  const foot = {
    meta: {
      generatedAt: nowIso,
      profile: 'foot',
      nodes: nodes.length,
      ways: footWayCount,
      edges: footEdgeCount,
    },
    nodes,
    ids,
    highways,
    adj: serialize(footAdjMap),
  };
  const car = {
    meta: {
      generatedAt: nowIso,
      profile: 'car',
      nodes: nodes.length,
      ways: carWayCount,
      edges: carEdgeCount,
    },
    nodes,
    ids,
    highways,
    adj: serialize(carAdjMap),
  };
  return { foot, car };
}

/**
 * Fusionne plusieurs graphes (ex : tuiles adjacentes) en un seul graphe.
 *
 * Les nœuds sont dédupliqués par identifiant OSM (`ids`) — les tuiles
 * voisines partagent les mêmes nœuds aux frontières, ce qui assure la
 * connectivité du réseau fusionné. Repli sur les coordonnées si `ids`
 * est absent.
 *
 * @param {Array<object>} graphs
 * @returns {{nodes: Array, adj: Array}}
 */
function mergeGraphs(graphs) {
  const nodes = [];
  const adj = [];
  const keyToIdx = new Map();
  const maps = [];

  // Fusion des tables `highways` (métadonnées par arête).
  const highways = [];
  const highwayKeyToIdx = new Map();
  const mergeHighways = (g) => {
    if (!g || !Array.isArray(g.highways) || g.highways.length === 0) return null;
    return g.highways.map((h) => {
      if (h === undefined || h === null) return -1;
      if (!highwayKeyToIdx.has(h)) {
        highwayKeyToIdx.set(h, highways.length);
        highways.push(h);
      }
      return highwayKeyToIdx.get(h);
    });
  };

  for (const g of graphs) {
    if (!g || !Array.isArray(g.nodes) || !Array.isArray(g.adj)) {
      maps.push(null);
      continue;
    }
    const map = new Int32Array(g.nodes.length).fill(-1);
    for (let i = 0; i < g.nodes.length; i++) {
      const id =
        g.ids && g.ids[i] !== undefined
          ? `i:${g.ids[i]}`
          : `c:${g.nodes[i][0].toFixed(6)},${g.nodes[i][1].toFixed(6)}`;
      let idx = keyToIdx.get(id);
      if (idx === undefined) {
        idx = nodes.length;
        keyToIdx.set(id, idx);
        nodes.push(g.nodes[i]);
        adj.push([]);
      }
      map[i] = idx;
    }
    maps.push(map);
  }

  for (let gi = 0; gi < graphs.length; gi++) {
    const g = graphs[gi];
    const map = maps[gi];
    if (!map) continue;
    const hMap = mergeHighways(g);
    for (let u = 0; u < g.adj.length; u++) {
      const mu = map[u];
      if (mu < 0) continue;
      const list = g.adj[u] || [];
      for (let k = 0; k < list.length; k++) {
        const mv = map[list[k][0]];
        if (mv === undefined || mv < 0) continue;
        const oldHIdx = list[k].length > 2 ? list[k][2] : undefined;
        const newHIdx =
          hMap && oldHIdx !== undefined && oldHIdx >= 0
            ? hMap[oldHIdx]
            : undefined;
        adj[mu].push(
          newHIdx === undefined ? [mv, list[k][1]] : [mv, list[k][1], newHIdx],
        );
      }
    }
  }

  return { nodes, adj, highways };
}

module.exports = {
  parseOsmGraphsFromXml,
  mergeGraphs,
  NON_WALKABLE,
  HIGHWAY_WEIGHT,
  CAR_ACCESSIBLE,
};
