// server/src/services/routing.js
//
// Moteur de routage piéton embarqué côté serveur (Dijkstra en mémoire).
// Charge le graphe compact généré par scripts/build_routing_graph.js
// (server/data/fleurus.graph.json — dossier surchargeable via l'option
// `graphDir` ou la variable ROUTING_GRAPH_DIR) et calcule des itinéraires sans
// dépendance native. Aucune requête vers OSRM/GraphHopper externe.

const fs = require('fs');
const path = require('path');

const PEDESTRIAN_SPEED_MS = 1.2; // ~4.3 km/h
const CAR_SPEED_MS = 8.0; // ~29 km/h (vitesse urbaine moyenne)

/// Distance maximale (mètres) entre un point demandé et le nœud du graphe
/// auquel on l'aimante. Au-delà, le point est considéré HORS de la zone
/// couverte par le graphe (ex : hors de Fleurus) : `nearest()` renvoie -1 et
/// `route()` renvoie null (→ HTTP 404), ce qui laisse la cascade client
/// basculer vers un moteur réseau (OSRM). Sans ce garde-fou, un point hors
/// zone était aimanté sur le nœud Fleurus le plus proche et le serveur
/// répondait 200 avec une ligne droite de 2 points (`distanceMeters: 0`) ou
/// un tracé qui « saute » vers Fleurus — bloquant tout fallback.
const MAX_SNAP_DISTANCE_M = 500;

/// Distance maximale (mètres) entre départ et arrivée lorsque les deux
/// points sont aimantés sur LE MÊME nœud. En deçà, on renvoie un trajet
/// trivial (2 points) ; au-delà, la demande est hors zone / incohérente.
const SAME_NODE_MAX_DISTANCE_M = 150;

/** Distance haversine entre deux points (mètres). */
function haversineMeters(aLat, aLon, bLat, bLon) {
  const R = 6371000;
  const toRad = (d) => (d * Math.PI) / 180;
  const dLat = toRad(bLat - aLat);
  const dLon = toRad(bLon - aLon);
  const s =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(toRad(aLat)) * Math.cos(toRad(bLat)) * Math.sin(dLon / 2) ** 2;
  return 2 * R * Math.asin(Math.sqrt(s));
}

// ── Binary min-heap ────────────────────────────────────────────────────────
class MinHeap {
  constructor() {
    this.heap = []; // [priority, value]
  }
  size() {
    return this.heap.length;
  }
  push(priority, value) {
    const h = this.heap;
    h.push([priority, value]);
    let i = h.length - 1;
    while (i > 0) {
      const p = (i - 1) >> 1;
      if (h[p][0] <= h[i][0]) break;
      [h[p], h[i]] = [h[i], h[p]];
      i = p;
    }
  }
  pop() {
    const h = this.heap;
    const top = h[0];
    const last = h.pop();
    if (h.length > 0) {
      h[0] = last;
      let i = 0;
      const n = h.length;
      for (;;) {
        const l = 2 * i + 1;
        const r = 2 * i + 2;
        let m = i;
        if (l < n && h[l][0] < h[m][0]) m = l;
        if (r < n && h[r][0] < h[m][0]) m = r;
        if (m === i) break;
        [h[m], h[i]] = [h[i], h[m]];
        i = m;
      }
    }
    return top;
  }
}

/** Distance minimale entre un point P et le segment [A, B] (mètres). */
function pointSegDist(px, py, ax, ay, bx, by) {
  const dx = bx - ax;
  const dy = by - ay;
  const lenSq = dx * dx + dy * dy;
  if (lenSq === 0) return Math.hypot(px - ax, py - ay);
  let t = ((px - ax) * dx + (py - ay) * dy) / lenSq;
  if (t < 0) t = 0;
  else if (t > 1) t = 1;
  const cx = ax + t * dx;
  const cy = ay + t * dy;
  return Math.hypot(px - cx, py - cy);
}

/** Liste (mémorisée, non énumérable) des nœuds ayant au moins une arête. */
function connectedNodesOf(g) {
  if (!g || !Array.isArray(g.adj)) return [];
  if (Array.isArray(g.__connected)) return g.__connected;
  const c = [];
  for (let i = 0; i < g.adj.length; i++) {
    if (g.adj[i] && g.adj[i].length > 0) c.push(i);
  }
  Object.defineProperty(g, '__connected', {
    value: c,
    enumerable: false,
    configurable: true,
  });
  return c;
}

/**
 * Nœud connecté le plus proche de (lat, lon) dans un graphe { nodes, adj }.
 * Renvoie -1 si le nœud le plus proche dépasse MAX_SNAP_DISTANCE_M (hors zone).
 */
function nearestInGraph(g, connected, lat, lon) {
  const nodes = g.nodes;
  let best = -1;
  let bestD = Infinity;
  const cos = Math.cos((lat * Math.PI) / 180);
  for (const idx of connected) {
    const n = nodes[idx];
    const d = Math.hypot((n[0] - lat) * 110540, (n[1] - lon) * 111320 * cos);
    if (d < bestD) {
      bestD = d;
      best = idx;
    }
  }
  if (best < 0 || bestD > MAX_SNAP_DISTANCE_M) return -1;
  return best;
}

/**
 * Cœur du calcul d'itinéraire (Dijkstra + pénalités d'évitement) sur un
 * graphe { nodes, adj } quelconque : graphe statique Fleurus ou graphe
 * fusionné des tuiles OSM dynamiques (monde entier).
 */
function routeInGraph(g, connected, fromLat, fromLon, toLat, toLon, avoidPoints, useCar) {
  if (!g || !Array.isArray(g.nodes) || !Array.isArray(g.adj) || g.nodes.length === 0) {
    return null;
  }
  const start = nearestInGraph(g, connected, fromLat, fromLon);
  const end = nearestInGraph(g, connected, toLat, toLon);
  if (start < 0 || end < 0) return null;

  // Départ et arrivée aimantés sur le même nœud : trajet trivial accepté
  // uniquement si les extrémités demandées sont réellement proches.
  if (start === end) {
    const direct = haversineMeters(fromLat, fromLon, toLat, toLon);
    if (direct > SAME_NODE_MAX_DISTANCE_M) return null;
    const distanceMeters = Math.round(direct);
    const speed = useCar ? CAR_SPEED_MS : PEDESTRIAN_SPEED_MS;
    return {
      points: [
        [fromLat, fromLon],
        [toLat, toLon],
      ],
      distanceMeters,
      durationSeconds: Math.round(distanceMeters / speed),
    };
  }

  // Zones à éviter : projection équirectangulaire centrée sur la requête.
  const avoid = [];
  let nodesX = null;
  let nodesY = null;
  const refLat = (fromLat + toLat) / 2;
  const refLon = (fromLon + toLon) / 2;
  const cosRef = Math.cos((refLat * Math.PI) / 180);
  if (avoidPoints && avoidPoints.length > 0) {
    for (const p of avoidPoints) {
      if (!Number.isFinite(p.lat) || !Number.isFinite(p.lon)) continue;
      avoid.push({
        x: (p.lon - refLon) * 111320 * cosRef,
        y: (p.lat - refLat) * 110540,
        radius: Number.isFinite(p.radius) ? p.radius : 25,
        weight: Number.isFinite(p.weight) ? p.weight : 1e6,
      });
    }
    if (avoid.length > 0) {
      const nb = g.nodes.length;
      nodesX = new Float64Array(nb);
      nodesY = new Float64Array(nb);
      for (let i = 0; i < nb; i++) {
        nodesX[i] = (g.nodes[i][1] - refLon) * 111320 * cosRef;
        nodesY[i] = (g.nodes[i][0] - refLat) * 110540;
      }
    }
  }

  const edgeWeight = (u, v, baseDist) => {
    if (avoid.length === 0) return baseDist;
    let mult = 1;
    for (const p of avoid) {
      const d = pointSegDist(p.x, p.y, nodesX[u], nodesY[u], nodesX[v], nodesY[v]);
      if (d <= p.radius) mult = Math.max(mult, p.weight);
    }
    return baseDist * mult;
  };

  const n = g.nodes.length;
  const dist = new Float64Array(n).fill(Infinity);
  const prev = new Int32Array(n).fill(-1);
  const visited = new Uint8Array(n);
  const heap = new MinHeap();

  dist[start] = 0;
  heap.push(0, start);

  while (heap.size() > 0) {
    const [, u] = heap.pop();
    if (visited[u]) continue;
    visited[u] = 1;
    if (u === end) break;
    const adj = g.adj[u] || [];
    for (let i = 0; i < adj.length; i++) {
      const v = adj[i][0];
      if (visited[v]) continue;
      const nd = dist[u] + edgeWeight(u, v, adj[i][1]);
      if (nd < dist[v]) {
        dist[v] = nd;
        prev[v] = u;
        heap.push(nd, v);
      }
    }
  }

  if (!visited[end]) return null; // pas de chemin

  // Reconstruction du chemin.
  const pathIdx = [];
  let cur = end;
  while (cur !== -1) {
    pathIdx.push(cur);
    cur = prev[cur];
  }
  pathIdx.reverse();

  const points = [];
  for (const idx of pathIdx) {
    points.push([g.nodes[idx][0], g.nodes[idx][1]]);
  }

  // On force les extrémités exactes demandées par le client.
  points[0] = [fromLat, fromLon];
  points[points.length - 1] = [toLat, toLon];

  // Distance réelle (somme des distances de base des arêtes traversées),
  // SANS les pénalités d'évitement (×1e6) qui fausseraient le kilométrage.
  // Au passage : métadonnées `highway=*` par segment (alignées sur points).
  let realDistance = 0;
  const segmentRoads = [];
  for (let i = 1; i < pathIdx.length; i++) {
    const a = pathIdx[i - 1];
    const b = pathIdx[i];
    const edge = (g.adj[a] || []).find((e) => e[0] === b);
    if (edge) {
      realDistance += edge[1];
      const hIdx = edge.length > 2 ? edge[2] : undefined;
      const highway =
        Array.isArray(g.highways) && hIdx !== undefined
          ? g.highways[hIdx]
          : null;
      segmentRoads.push(highway || null);
    } else {
      segmentRoads.push(null);
    }
  }
  const distanceMeters = Math.round(realDistance);
  const speed = useCar ? CAR_SPEED_MS : PEDESTRIAN_SPEED_MS;
  const route = {
    points,
    distanceMeters,
    durationSeconds: Math.round(distanceMeters / speed),
  };
  if (segmentRoads.some((h) => h)) {
    route.segments = segmentRoads.map((h) => ({ highway: h }));
  }
  return route;
}

class RoutingEngine {
  /**
   * @param {{ graphDir?: string }} [options]
   *   `graphDir` : dossier contenant `fleurus.graph.json` (piéton) et
   *   `fleurus.car.graph.json` (voiture). Défaut : `server/data`
   *   (surchargeable par la variable d'environnement `ROUTING_GRAPH_DIR`).
   *   Ce dossier n'étant pas versionné (données d'exécution, cf. `.gitignore`),
   *   les tests injectent un dossier temporaire contenant un graphe de test.
   */
  constructor(options = {}) {
    this.graphDir =
      (options && options.graphDir) ||
      process.env.ROUTING_GRAPH_DIR ||
      path.join(__dirname, '..', '..', 'data');
    this.graph = null; // graphe piéton
    this.carGraph = null; // graphe voiture (optionnel)
    this.connected = [];
    this.carConnected = [];
    this.nodesX = null;
    this.nodesY = null;
    this.refLat = 0;
    this.refLon = 0;
    this.cosRef = 1;
  }

  load() {
    if (this.graph) return this.graph;
    const file = path.join(this.graphDir, 'fleurus.graph.json');
    if (!fs.existsSync(file)) {
      throw new Error(
        `Graphe de routage absent (${file}). ` +
          'Exécutez : node scripts/build_routing_graph.js',
      );
    }
    this.graph = JSON.parse(fs.readFileSync(file, 'utf-8'));
    this.connected = [];
    for (let i = 0; i < this.graph.adj.length; i++) {
      if (this.graph.adj[i].length > 0) this.connected.push(i);
    }
    // Graphe voiture (routes carrossables + sens uniques) — optionnel.
    const carFile = path.join(this.graphDir, 'fleurus.car.graph.json');
    if (fs.existsSync(carFile)) {
      this.carGraph = JSON.parse(fs.readFileSync(carFile, 'utf-8'));
      this.carConnected = [];
      for (let i = 0; i < this.carGraph.adj.length; i++) {
        if (this.carGraph.adj[i].length > 0) this.carConnected.push(i);
      }
    }
    // Pré-calcul des coordonnées planaires (projection équirectangulaire)
    // pour des calculs de distance rapides et l'évitement des zones à risque.
    const nb = this.graph.nodes.length;
    this.refLat = this.graph.nodes[0][0];
    this.refLon = this.graph.nodes[0][1];
    this.cosRef = Math.cos((this.refLat * Math.PI) / 180);
    this.nodesX = new Float64Array(nb);
    this.nodesY = new Float64Array(nb);
    for (let i = 0; i < nb; i++) {
      this.nodesX[i] = (this.graph.nodes[i][1] - this.refLon) * 111320 * this.cosRef;
      this.nodesY[i] = (this.graph.nodes[i][0] - this.refLat) * 110540;
    }
    console.log(
      `[ROUTING] Graphe chargé : ${this.graph.meta.nodes} nœuds, ` +
        `${this.connected.length} connectés, ${this.graph.meta.edges} arêtes` +
        (this.carGraph
          ? ` (voiture: ${this.carConnected.length} connectés, ${this.carGraph.meta.edges} arêtes)`
          : ''),
    );
    return this.graph;
  }

  isReady() {
    return !!this.graph;
  }

  /**
   * Renvoie l'index du nœud connecté le plus proche de (lat, lon).
   *
   * Renvoie -1 si aucun nœud connecté ne se trouve à moins de
   * [MAX_SNAP_DISTANCE_M] mètres : le point est alors hors de la zone
   * couverte par le graphe (ex : hors de Fleurus).
   */
  nearest(lat, lon, useCar = false) {
    const g = useCar && this.carGraph ? this.carGraph : this.graph;
    const conn = useCar && this.carGraph ? this.carConnected : this.connected;
    if (!g) return -1;
    return nearestInGraph(g, conn, lat, lon);
  }

  /**
   * Calcule l'itinéraire le plus court sur le graphe statique pré-chargé
   * (Fleurus) en pénalisant les zones à risque.
   *
   * @param {Array<{lat:number,lon:number,radius?:number,weight?:number}>} avoidPoints
   *   Zones de danger validées : les arêtes passant à moins de `radius` mètres
   *   d'un point sont pondérées (×`weight`, défaut 1e6) pour être évitées sans
   *   être exclues (si aucun contournement n'existe, le chemin traverse).
   * @returns {Object|null} { points: [[lat,lon],...], distanceMeters, durationSeconds }
   */
  route(fromLat, fromLon, toLat, toLon, avoidPoints = [], profile = 'foot') {
    // Charge d'abord les graphes (idempotent) : au premier appel, `carGraph`
    // est encore null, ce qui ferait retomber une demande voiture sur le
    // graphe piéton (bug « voiture affichée à pied » intermittente).
    this.load();
    const useCar =
      (profile === 'car' || profile === 'vehicle') && !!this.carGraph;
    const g = useCar ? this.carGraph : this.graph;
    const connected = useCar && this.carGraph ? this.carConnected : this.connected;
    return routeInGraph(
      g, connected, fromLat, fromLon, toLat, toLon, avoidPoints, useCar,
    );
  }

  /**
   * Calcule un itinéraire sur un graphe fourni { nodes, adj } — typiquement
   * le graphe fusionné des tuiles OSM dynamiques chargées à la demande
   * (monde entier, cf. services/tileRouting.js).
   */
  routeOnGraph(g, fromLat, fromLon, toLat, toLon, avoidPoints = [], profile = 'foot') {
    const useCar = profile === 'car' || profile === 'vehicle';
    const connected = connectedNodesOf(g);
    return routeInGraph(
      g, connected, fromLat, fromLon, toLat, toLon, avoidPoints, useCar,
    );
  }
}

// Singleton partagé.
const routingEngine = new RoutingEngine();
/**
 * Distance minimale (mètres) entre un point (lat, lon) et une polyligne
 * `[[lat, lon], ...]` (projection équirectangulaire locale).
 */
function minDistancePointToPolyline(lat, lon, points) {
  if (!Array.isArray(points) || points.length === 0) return Infinity;
  if (points.length === 1) {
    return haversineMeters(lat, lon, points[0][0], points[0][1]);
  }
  const cos = Math.cos((lat * Math.PI) / 180);
  const px = lon * 111320 * cos;
  const py = lat * 110540;
  let best = Infinity;
  for (let i = 0; i + 1 < points.length; i++) {
    const a = points[i];
    const b = points[i + 1];
    const ax = a[1] * 111320 * cos;
    const ay = a[0] * 110540;
    const bx = b[1] * 111320 * cos;
    const by = b[0] * 110540;
    const dx = bx - ax;
    const dy = by - ay;
    const lenSq = dx * dx + dy * dy;
    let t = lenSq === 0 ? 0 : ((px - ax) * dx + (py - ay) * dy) / lenSq;
    t = Math.max(0, Math.min(1, t));
    const cx = ax + t * dx;
    const cy = ay + t * dy;
    const d = Math.hypot(px - cx, py - cy);
    if (d < best) best = d;
  }
  return best;
}

/**
 * Vrai si l'itinéraire [route] traverse le rayon d'au moins une zone à éviter
 * (`avoidPoints` : `{ lat, lon, radius }`).
 *
 * Utilisé pour détecter qu'un moteur (graphe statique partiel) n'a PAS pu
 * contourner un danger : on peut alors tenter un moteur au réseau plus
 * complet (tuiles OSM dynamiques) avant de se résoudre à traverser la zone.
 */
function routeCrossesAvoid(route, avoidPoints) {
  if (!route || !Array.isArray(route.points)) return false;
  if (!Array.isArray(avoidPoints) || avoidPoints.length === 0) return false;
  for (const p of avoidPoints) {
    if (!Number.isFinite(p.lat) || !Number.isFinite(p.lon)) continue;
    const radius = Number.isFinite(p.radius) ? p.radius : 25;
    if (minDistancePointToPolyline(p.lat, p.lon, route.points) <= radius) {
      return true;
    }
  }
  return false;
}



module.exports = {
  routingEngine,
  RoutingEngine,
  routeInGraph,
  nearestInGraph,
  connectedNodesOf,
  minDistancePointToPolyline,
  routeCrossesAvoid,
  MAX_SNAP_DISTANCE_M,
};
