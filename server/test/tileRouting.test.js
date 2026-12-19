// server/test/tileRouting.test.js
//
// Tests du routage dynamique mondial : découpage en tuiles, cache disque,
// réutilisation, fusion multi-tuiles, expiration à 30 jours sans utilisation.
// Aucun accès réseau : Overpass est simulé via l'option `fetchOsmXml`.

const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('fs');
const os = require('os');
const path = require('path');

const {
  TileRoutingService,
  tilesForBbox,
  tileBounds,
  tileKey,
  buildOverpassQuery,
} = require('../src/services/tileRouting');
const { parseOsmGraphsFromXml } = require('../src/services/osmGraphBuilder');

function osmXml(nodes, ways) {
  const lines = ['<?xml version="1.0" encoding="UTF-8"?>', '<osm version="0.6">'];
  for (const [id, lat, lon] of nodes) {
    lines.push(`  <node id="${id}" lat="${lat}" lon="${lon}"/>`);
  }
  for (const w of ways) {
    lines.push(`  <way id="${w.id}">`);
    for (const r of w.refs) lines.push(`    <nd ref="${r}"/>`);
    lines.push(`    <tag k="highway" v="${w.highway}"/>`);
    if (w.oneway) lines.push(`    <tag k="oneway" v="${w.oneway}"/>`);
    lines.push('  </way>');
  }
  lines.push('</osm>');
  return lines.join('\n');
}

function tempDir() {
  return fs.mkdtempSync(path.join(os.tmpdir(), 'sp-tiles-'));
}

// Tuile (45,504) : lat 50.4..50.5, lon 4.5..4.6
const TILE_A = osmXml(
  [
    [1, 50.44, 4.54],
    [2, 50.45, 4.545],
    [3, 50.46, 4.55],
    [4, 50.47, 4.555],
  ],
  [{ id: 100, refs: [1, 2, 3, 4], highway: 'residential' }],
);

// Tuile (45,505) : lat 50.5..50.6 — partage le nœud OSM 4 avec la tuile A
const TILE_B = osmXml(
  [
    [4, 50.47, 4.555],
    [5, 50.505, 4.56],
    [6, 50.51, 4.565],
  ],
  [{ id: 200, refs: [4, 5, 6], highway: 'residential' }],
);

test('découpage en tuiles et requête Overpass', () => {
  const tiles = tilesForBbox(50.44, 4.54, 50.51, 4.56, 0.1);
  assert.deepEqual(tiles, [
    { x: 45, y: 504 },
    { x: 45, y: 505 },
  ]);
  assert.equal(tileKey(45, 504), '45_504');
  assert.deepEqual(tileBounds(45, 504, 0.1), {
    minLat: 50.4,
    maxLat: 50.5,
    minLon: 4.5,
    maxLon: 4.6,
  });
  const q = buildOverpassQuery(tileBounds(45, 504, 0.1), 0.02);
  assert.match(
    q,
    /way\["highway"\]\(50\.380000,4\.480000,50\.520000,4\.620000\)/,
  );
});

test('parseOsmGraphsFromXml : piéton bidirectionnel, voiture sens unique', () => {
  const xml = osmXml(
    [
      [1, 50.44, 4.54],
      [2, 50.45, 4.54],
    ],
    [{ id: 10, refs: [1, 2], highway: 'residential', oneway: 'yes' }],
  );
  const { foot, car } = parseOsmGraphsFromXml(xml);
  assert.equal(foot.meta.nodes, 2);
  assert.deepEqual(foot.ids, [1, 2]);
  // Piéton : arête dans les deux sens
  assert.ok(foot.adj[0].some((e) => e[0] === 1));
  assert.ok(foot.adj[1].some((e) => e[0] === 0));
  // Voiture : sens unique 1 -> 2 uniquement
  assert.ok(car.adj[0].some((e) => e[0] === 1));
  assert.equal(car.adj[1].length, 0);
});

test('cache : téléchargement unique puis réutilisation (touch lastUsedAt)', async () => {
  const cacheDir = tempDir();
  let fetchCalls = 0;
  const svc = new TileRoutingService({
    cacheDir,
    tileSizeDeg: 0.1,
    fetchOsmXml: async () => {
      fetchCalls++;
      return TILE_A;
    },
  });

  const r1 = await svc.route({
    fromLat: 50.44, fromLon: 4.54, toLat: 50.47, toLon: 4.555, profile: 'foot',
  });
  assert.ok(r1, 'itinéraire calculé depuis la tuile téléchargée');
  assert.ok(r1.distanceMeters > 1000);
  assert.equal(fetchCalls, 1);

  const dir = path.join(cacheDir, '45_504');
  assert.ok(fs.existsSync(path.join(dir, 'meta.json')));
  assert.ok(fs.existsSync(path.join(dir, 'foot.graph.json')));
  assert.ok(fs.existsSync(path.join(dir, 'car.graph.json')));

  const meta1 = JSON.parse(fs.readFileSync(path.join(dir, 'meta.json'), 'utf-8'));
  assert.equal(meta1.uses, 1);

  // 2e appel : cache disque, aucun nouveau téléchargement, uses incrémenté
  const r2 = await svc.route({
    fromLat: 50.44, fromLon: 4.54, toLat: 50.47, toLon: 4.555, profile: 'foot',
  });
  assert.ok(r2);
  assert.equal(fetchCalls, 1);
  const meta2 = JSON.parse(fs.readFileSync(path.join(dir, 'meta.json'), 'utf-8'));
  assert.equal(meta2.uses, 2);
  assert.ok(meta2.lastUsedAt >= meta1.lastUsedAt);
});

test('purge : tuile inutilisée > 30 jours supprimée, tuile récente conservée', async () => {
  const cacheDir = tempDir();
  let clock = 1_700_000_000_000;
  const svc = new TileRoutingService({
    cacheDir,
    tileSizeDeg: 0.1,
    ttlDays: 30,
    now: () => clock,
    fetchOsmXml: async () => TILE_A,
  });

  // Tuile « ancienne » (45_504)
  await svc.loadOrBuildTile(45, 504);
  // Tuile « récente » (45_505) créée 20 jours plus tard
  clock += 20 * 24 * 3600 * 1000;
  const svc2 = new TileRoutingService({
    cacheDir,
    tileSizeDeg: 0.1,
    ttlDays: 30,
    now: () => clock,
    fetchOsmXml: async () => TILE_B,
  });
  await svc2.loadOrBuildTile(45, 505);

  // 31 jours après la 1re tuile (11 jours après la 2e) :
  // seule l'ancienne est expirée.
  clock += 11 * 24 * 3600 * 1000;
  const removed = await svc2.sweepExpired();
  assert.equal(removed, 1);
  assert.equal(fs.existsSync(path.join(cacheDir, '45_504')), false);
  assert.equal(fs.existsSync(path.join(cacheDir, '45_505')), true);

  // Une tuile expirée non purgée est re-téléchargée au prochain usage
  let fetchCalls = 0;
  const svc3 = new TileRoutingService({
    cacheDir,
    tileSizeDeg: 0.1,
    ttlDays: 30,
    now: () => clock,
    fetchOsmXml: async () => {
      fetchCalls++;
      return TILE_A;
    },
  });
  await svc3.loadOrBuildTile(45, 504);
  assert.equal(fetchCalls, 1);
  const stats = await svc3.getStats();
  assert.equal(stats.tileCount, 2);
});

test('itinéraire multi-tuiles : graphes fusionnés via les nœuds OSM partagés', async () => {
  const cacheDir = tempDir();
  const requested = [];
  const svc = new TileRoutingService({
    cacheDir,
    tileSizeDeg: 0.1,
    maxTilesPerRoute: 6,
    fetchOsmXml: async (_query, bounds) => {
      requested.push(bounds.minLat);
      return bounds.minLat >= 50.5 ? TILE_B : TILE_A;
    },
  });

  const r = await svc.route({
    fromLat: 50.44, fromLon: 4.54, toLat: 50.51, toLon: 4.565, profile: 'foot',
  });
  assert.ok(r, 'itinéraire trouvé à travers deux tuiles');
  assert.equal(requested.length, 2);
  assert.ok(r.points.length >= 4);
  assert.ok(r.distanceMeters > 8000);
});

test('trop de tuiles pour un itinéraire : refus (repli OSRM côté client)', async () => {
  const cacheDir = tempDir();
  let fetchCalls = 0;
  const svc = new TileRoutingService({
    cacheDir,
    tileSizeDeg: 0.1,
    maxTilesPerRoute: 1,
    fetchOsmXml: async () => {
      fetchCalls++;
      return TILE_A;
    },
  });
  const r = await svc.route({
    fromLat: 50.44, fromLon: 4.54, toLat: 50.51, toLon: 4.565, profile: 'foot',
  });
  assert.equal(r, null);
  assert.equal(fetchCalls, 0);
});
