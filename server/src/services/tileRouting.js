// server/src/services/tileRouting.js
//
// Routage dynamique MONDE ENTIER : télécharge à la demande les données OSM
// (Overpass) des tuiles nécessaires à l'itinéraire, construit les graphes
// (piéton + voiture), les met en cache sur disque et les conserve jusqu'à
// 30 jours sans utilisation avant de les supprimer (purge horaire).
//
// Cache : <cacheDir>/<x>_<y>/{meta.json, foot.graph.json, car.graph.json}
//   - meta.json : bounds, createdAt, lastUsedAt, statistiques
//   - lastUsedAt est mis à jour à chaque utilisation d'une tuile
//   - une tuile non utilisée depuis `ttlMs` (30 jours par défaut) est
//     supprimée par sweepExpired() (au démarrage + toutes les heures).
//
// Politique Overpass : 1 requête à la fois (file d'attente), User-Agent
// identifiant, bascule automatique entre plusieurs endpoints si échec.

'use strict';

const fs = require('fs');
const fsp = fs.promises;
const path = require('path');
const config = require('../config');
const { routingEngine } = require('./routing');
const { parseOsmGraphsFromXml, mergeGraphs } = require('./osmGraphBuilder');

const DEFAULT_TILE_SIZE_DEG = 0.1; // ~11 km N/S × ~7 km E/O à 50° de latitude
const DEFAULT_TTL_DAYS = 30;
const DEFAULT_MAX_TILES_PER_ROUTE = 6;
const DEFAULT_FETCH_TIMEOUT_MS = 25000;
const DEFAULT_OVERPASS_URLS = [
  'https://overpass-api.de/api/interpreter',
  'https://overpass.kumi.systems/api/interpreter',
];
/// Marge (degrés) ajoutée à la bbox d'une tuile lors du téléchargement :
/// inclut les routes de liaison qui débordent de la tuile (continuité).
const TILE_MARGIN_DEG = 0.02;
const SWEEP_INTERVAL_MS = 60 * 60 * 1000; // purge horaire
const TILE_DIR_RE = /^-?\d+_-?\d+$/;

const tileIndex = (value, sizeDeg) => Math.floor(value / sizeDeg);
const tileKey = (x, y) => `${x}_${y}`;

/** Bornes géographiques d'une tuile (lat/lon en degrés, arrondies à 1e-6). */
function tileBounds(x, y, sizeDeg) {
  const round = (v) => Number(v.toFixed(6));
  return {
    minLat: round(y * sizeDeg),
    maxLat: round((y + 1) * sizeDeg),
    minLon: round(x * sizeDeg),
    maxLon: round((x + 1) * sizeDeg),
  };
}

/** Liste des tuiles {x, y} couvrant la bbox donnée. */
function tilesForBbox(minLat, minLon, maxLat, maxLon, sizeDeg) {
  const x0 = tileIndex(minLon, sizeDeg);
  const x1 = tileIndex(maxLon, sizeDeg);
  const y0 = tileIndex(minLat, sizeDeg);
  const y1 = tileIndex(maxLat, sizeDeg);
  const out = [];
  for (let y = y0; y <= y1; y++) {
    for (let x = x0; x <= x1; x++) out.push({ x, y });
  }
  return out;
}

/** Requête Overpass : uniquement les routes (`way["highway"]`) + leurs nœuds. */
function buildOverpassQuery(bounds, marginDeg = TILE_MARGIN_DEG) {
  const s = (bounds.minLat - marginDeg).toFixed(6);
  const w = (bounds.minLon - marginDeg).toFixed(6);
  const n = (bounds.maxLat + marginDeg).toFixed(6);
  const e = (bounds.maxLon + marginDeg).toFixed(6);
  return `[out:xml][timeout:25];(way["highway"](${s},${w},${n},${e});>;);out body;`;
}

class TileRoutingService {
  constructor(options = {}) {
    const cfg = config.routingTiles || {};
    this.cacheDir =
      options.cacheDir ||
      cfg.cacheDir ||
      path.join(__dirname, '..', '..', 'data', 'tiles');
    this.ttlDays = options.ttlDays ?? cfg.ttlDays ?? DEFAULT_TTL_DAYS;
    this.ttlMs =
      options.ttlMs ?? Math.max(1, this.ttlDays) * 24 * 60 * 60 * 1000;
    this.tileSizeDeg =
      options.tileSizeDeg || cfg.sizeDeg || DEFAULT_TILE_SIZE_DEG;
    this.maxTilesPerRoute =
      options.maxTilesPerRoute ||
      cfg.maxPerRoute ||
      DEFAULT_MAX_TILES_PER_ROUTE;
    this.overpassUrls =
      options.overpassUrls || cfg.overpassUrls || DEFAULT_OVERPASS_URLS;
    this.fetchTimeoutMs =
      options.fetchTimeoutMs || cfg.fetchTimeoutMs || DEFAULT_FETCH_TIMEOUT_MS;
    this.marginDeg = options.marginDeg ?? TILE_MARGIN_DEG;
    // Injectables pour les tests unitaires :
    this.fetchOsmXml = options.fetchOsmXml || null;
    this.now = options.now || (() => Date.now());
    this.log = options.log || console.log;
    this._inflight = new Map();
    this._fetchGate = Promise.resolve();
    this._sweepTimer = null;
    /// Tuiles utilisées par le dernier appel à route() (diagnostic).
    this.lastRouteTiles = [];
  }

  _tileDir(x, y) {
    return path.join(this.cacheDir, tileKey(x, y));
  }

  /**
   * Calcule un itinéraire en chargeant (ou réutilisant) les tuiles couvrant
   * la bbox départ/arrivée. Renvoie { points, distanceMeters, durationSeconds }
   * ou null (hors couverture, trop de tuiles, Overpass indisponible…).
   */
  async route({ fromLat, fromLon, toLat, toLon, avoidPoints = [], profile = 'foot' }) {
    const minLat = Math.min(fromLat, toLat);
    const maxLat = Math.max(fromLat, toLat);
    const minLon = Math.min(fromLon, toLon);
    const maxLon = Math.max(fromLon, toLon);
    const tiles = tilesForBbox(minLat, minLon, maxLat, maxLon, this.tileSizeDeg);
    this.lastRouteTiles = tiles;
    if (tiles.length === 0) return null;
    if (tiles.length > this.maxTilesPerRoute) {
      this.log(
        `[TILES] ⚠ itinéraire sur ${tiles.length} tuiles > limite ` +
          `${this.maxTilesPerRoute} — routage dynamique ignoré`,
      );
      return null;
    }
    const useCar = profile === 'car' || profile === 'vehicle';
    let graphs;
    try {
      const loaded = await Promise.all(
        tiles.map((t) => this.loadOrBuildTile(t.x, t.y)),
      );
      graphs = loaded.map((g) => (useCar ? g.car : g.foot));
    } catch (e) {
      this.log(`[TILES] ⚠ chargement impossible : ${e.message}`);
      return null;
    }
    if (graphs.some((g) => !g)) return null;
    const merged = graphs.length === 1 ? graphs[0] : mergeGraphs(graphs);
    return routingEngine.routeOnGraph(
      merged, fromLat, fromLon, toLat, toLon, avoidPoints, profile,
    );
  }

  /**
   * Charge la tuile (x,y) depuis le cache disque, sinon la télécharge via
   * Overpass et construit ses graphes. Déduplique les chargements
   * concurrents de la même tuile.
   */
  async loadOrBuildTile(x, y) {
    const key = tileKey(x, y);
    const existing = this._inflight.get(key);
    if (existing) return existing;
    const p = this._loadOrBuildTileUnsafe(x, y).finally(() => {
      this._inflight.delete(key);
    });
    this._inflight.set(key, p);
    return p;
  }

  async _loadOrBuildTileUnsafe(x, y) {
    const dir = this._tileDir(x, y);
    const cached = await this._readTileCache(x, y, dir);
    if (cached) {
      await this._touchTile(dir);
      return cached;
    }
    const bounds = tileBounds(x, y, this.tileSizeDeg);
    const query = buildOverpassQuery(bounds, this.marginDeg);
    const xml = await this._fetchTileXml(query, bounds);
    const graphs = parseOsmGraphsFromXml(xml);
    if (!graphs.foot || graphs.foot.meta.nodes === 0) {
      throw new Error(`tuile ${x}_${y} : aucune route OSM (way[highway]) trouvée`);
    }
    await this._writeTileCache(dir, x, y, bounds, graphs);
    this.log(
      `[TILES] ✅ tuile ${x}_${y} téléchargée et mise en cache ` +
        `(${graphs.foot.meta.nodes} nœuds, ${graphs.foot.meta.edges} arêtes piéton, ` +
        `${graphs.car.meta.edges} arêtes voiture)`,
    );
    return graphs;
  }

  /**
   * Lit une tuile en cache. Renvoie null si absente, incomplète ou expirée
   * (> ttlMs sans utilisation) — la tuile sera alors re-téléchargée.
   */
  async _readTileCache(x, y, dir) {
    try {
      const meta = JSON.parse(
        await fsp.readFile(path.join(dir, 'meta.json'), 'utf-8'),
      );
      const lastUsed = Number(meta.lastUsedAt) || 0;
      if (this.now() - lastUsed > this.ttlMs) return null;
      const foot = JSON.parse(
        await fsp.readFile(path.join(dir, 'foot.graph.json'), 'utf-8'),
      );
      const car = JSON.parse(
        await fsp.readFile(path.join(dir, 'car.graph.json'), 'utf-8'),
      );
      if (!foot.nodes || !foot.adj || !car.nodes || !car.adj) return null;
      return { foot, car };
    } catch (_) {
      return null; // absent ou incomplet
    }
  }

  /** Met à jour `lastUsedAt` (la tuile reste en cache 30 j après ce touch). */
  async _touchTile(dir) {
    const metaPath = path.join(dir, 'meta.json');
    try {
      const meta = JSON.parse(await fsp.readFile(metaPath, 'utf-8'));
      meta.lastUsedAt = this.now();
      meta.uses = (Number(meta.uses) || 0) + 1;
      await fsp.writeFile(metaPath, JSON.stringify(meta));
    } catch (_) {
      // Best-effort : une tuile reste valide même si le touch échoue.
    }
  }

  /** Écrit les graphes + meta d'une tuile (meta en dernier = écriture atomique). */
  async _writeTileCache(dir, x, y, bounds, graphs) {
    await fsp.mkdir(dir, { recursive: true });
    const footJson = JSON.stringify(graphs.foot);
    const carJson = JSON.stringify(graphs.car);
    await fsp.writeFile(path.join(dir, 'foot.graph.json'), footJson);
    await fsp.writeFile(path.join(dir, 'car.graph.json'), carJson);
    const now = this.now();
    const meta = {
      x,
      y,
      bounds,
      createdAt: now,
      lastUsedAt: now,
      uses: 1,
      tileSizeDeg: this.tileSizeDeg,
      marginDeg: this.marginDeg,
      source: 'overpass',
      nodes: graphs.foot.meta.nodes,
      footEdges: graphs.foot.meta.edges,
      carEdges: graphs.car.meta.edges,
      bytes: footJson.length + carJson.length,
    };
    // meta.json écrit en dernier : un cache partiel (crash) n'est pas utilisé.
    await fsp.writeFile(path.join(dir, 'meta.json'), JSON.stringify(meta));
  }

  /**
   * Télécharge le XML OSM d'une tuile. Injectable (tests) via `fetchOsmXml`,
   * sinon bascule sur les endpoints Overpass configurés.
   */
  async _fetchTileXml(query, bounds) {
    if (this.fetchOsmXml) return this.fetchOsmXml(query, bounds);
    let lastErr = null;
    for (const url of this.overpassUrls) {
      try {
        const xml = await this._withFetchSlot(() => this._postOverpass(url, query));
        if (!xml || !xml.includes('<osm')) {
          throw new Error('réponse Overpass invalide');
        }
        if (/<remark[^>]*>.*(error|timed out)/i.test(xml)) {
          throw new Error('Overpass : requête interrompue (timeout/erreur)');
        }
        return xml;
      } catch (e) {
        lastErr = e;
        this.log(`[TILES] Overpass ${url} : ${e.message}`);
      }
    }
    throw lastErr || new Error('aucun serveur Overpass disponible');
  }

  /** POST Overpass (form-urlencoded `data=...`) avec timeout. */
  async _postOverpass(url, query) {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), this.fetchTimeoutMs);
    try {
      const resp = await fetch(url, {
        method: 'POST',
        headers: {
          'Content-Type': 'application/x-www-form-urlencoded',
          Accept: 'application/xml, text/xml, */*',
          'User-Agent':
            'StreetPhare/3.0 (routing tile cache; contact@streetphare.be)',
        },
        body: 'data=' + encodeURIComponent(query),
        signal: controller.signal,
      });
      if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
      return await resp.text();
    } finally {
      clearTimeout(timer);
    }
  }

  /** File d'attente : une seule requête Overpass à la fois (politesse). */
  async _withFetchSlot(fn) {
    const prev = this._fetchGate;
    let release;
    this._fetchGate = new Promise((res) => {
      release = res;
    });
    await prev;
    try {
      return await fn();
    } finally {
      release();
    }
  }

  /**
   * Purge les tuiles inutilisées depuis plus de `ttlMs` (30 jours par défaut)
   * — « dernier accès » = `meta.lastUsedAt`, mis à jour à chaque utilisation.
   * @returns {Promise<number>} nombre de tuiles supprimées
   */
  async sweepExpired() {
    let entries;
    try {
      entries = await fsp.readdir(this.cacheDir, { withFileTypes: true });
    } catch (e) {
      if (e.code === 'ENOENT') return 0;
      throw e;
    }
    const cutoff = this.now() - this.ttlMs;
    let removed = 0;
    for (const entry of entries) {
      if (!entry.isDirectory() || !TILE_DIR_RE.test(entry.name)) continue;
      const dir = path.join(this.cacheDir, entry.name);
      let lastUsed = null;
      try {
        const meta = JSON.parse(
          await fsp.readFile(path.join(dir, 'meta.json'), 'utf-8'),
        );
        lastUsed = Number(meta.lastUsedAt) || null;
      } catch (_) {
        // meta absent/corrompu → on se rabat sur la date de modification
      }
      if (lastUsed === null) {
        try {
          lastUsed = (await fsp.stat(dir)).mtimeMs;
        } catch (_) {
          continue;
        }
      }
      if (lastUsed < cutoff) {
        await fsp.rm(dir, { recursive: true, force: true });
        removed++;
      }
    }
    if (removed > 0) {
      this.log(
        `[TILES] 🧹 ${removed} tuile(s) expirée(s) supprimée(s) ` +
          `(inutilisées depuis > ${this.ttlDays} j)`,
      );
    }
    return removed;
  }

  /** Démarre la purge automatique (au démarrage + toutes les heures). */
  startSweeper(intervalMs = SWEEP_INTERVAL_MS) {
    if (this._sweepTimer) return this._sweepTimer;
    this.sweepExpired().catch((e) =>
      console.warn('[TILES] purge initiale :', e.message),
    );
    this._sweepTimer = setInterval(() => {
      this.sweepExpired().catch((e) =>
        console.warn('[TILES] purge :', e.message),
      );
    }, intervalMs);
    if (typeof this._sweepTimer.unref === 'function') {
      this._sweepTimer.unref();
    }
    return this._sweepTimer;
  }

  stopSweeper() {
    if (this._sweepTimer) {
      clearInterval(this._sweepTimer);
      this._sweepTimer = null;
    }
  }

  /** État du cache (diagnostic / endpoint /api/route/cache). */
  async getStats() {
    let entries;
    try {
      entries = await fsp.readdir(this.cacheDir, { withFileTypes: true });
    } catch (e) {
      if (e.code === 'ENOENT') entries = [];
      else throw e;
    }
    const tiles = [];
    let totalBytes = 0;
    for (const entry of entries) {
      if (!entry.isDirectory() || !TILE_DIR_RE.test(entry.name)) continue;
      const dir = path.join(this.cacheDir, entry.name);
      try {
        const meta = JSON.parse(
          await fsp.readFile(path.join(dir, 'meta.json'), 'utf-8'),
        );
        const bytes = Number(meta.bytes) || 0;
        totalBytes += bytes;
        tiles.push({
          key: entry.name,
          x: meta.x,
          y: meta.y,
          bounds: meta.bounds,
          nodes: meta.nodes,
          bytes,
          uses: meta.uses || 0,
          createdAt: meta.createdAt,
          lastUsedAt: meta.lastUsedAt,
          expiresAt: (Number(meta.lastUsedAt) || 0) + this.ttlMs,
        });
      } catch (_) {
        // tuile incomplète : ignorée du diagnostic
      }
    }
    tiles.sort((a, b) => (b.lastUsedAt || 0) - (a.lastUsedAt || 0));
    return {
      cacheDir: this.cacheDir,
      ttlDays: this.ttlDays,
      tileSizeDeg: this.tileSizeDeg,
      maxTilesPerRoute: this.maxTilesPerRoute,
      tileCount: tiles.length,
      totalBytes,
      tiles,
    };
  }
}

// Singleton partagé (configuré via config.routingTiles / variables d'env).
const tileRouting = new TileRoutingService();

module.exports = {
  tileRouting,
  TileRoutingService,
  tilesForBbox,
  tileBounds,
  tileIndex,
  tileKey,
  buildOverpassQuery,
  DEFAULT_TILE_SIZE_DEG,
  DEFAULT_TTL_DAYS,
  DEFAULT_MAX_TILES_PER_ROUTE,
};
