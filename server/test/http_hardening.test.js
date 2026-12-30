// server/test/http_hardening.test.js
//
// Durcissement HTTP du serveur (middleware/cors.js, middleware/bodyParsers.js,
// routes/tiles.js) :
//   - CORS : liste blanche d'origines (au lieu de `origin: true`) ;
//   - corps de requête : 256 Ko par défaut, 1 Mo sur les routes de
//     rattrapage, 413 JSON au dépassement ;
//   - proxy de tuiles : validation stricte de `z`/`x`/`y` avant toute
//     construction d'URL amont.
//
// Lancement : node --test server/test/http_hardening.test.js

const test = require('node:test');
const assert = require('node:assert/strict');
const http = require('node:http');

const express = require('express');

const cors = require('cors');
const config = require('../src/config');
const { buildCorsOptions } = require('../src/middleware/cors');
const {
  installBodyParsers,
  isLargeBodyPath,
  DEFAULT_BODY_LIMIT,
  LARGE_BODY_LIMIT,
} = require('../src/middleware/bodyParsers');
const tileRoutes = require('../src/routes/tiles');
const { parseTileCoords, MAX_ZOOM } = tileRoutes;

/// Lance [app] sur un port éphémère, exécute [fn(baseUrl)] puis ferme.
async function withServer(app, fn) {
  const server = http.createServer(app);
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  const { port } = server.address();
  try {
    return await fn(`http://127.0.0.1:${port}`);
  } finally {
    await new Promise((resolve) => server.close(resolve));
  }
}

// ── CORS ──────────────────────────────────────────────────────────────────

test('CORS : la liste blanche par défaut contient le serveur, la vitrine et l\'app Web (GitHub Pages)', () => {
  assert.ok(config.corsAllowedOrigins.includes('https://streetphare.ddns.net'));
  assert.ok(config.corsAllowedOrigins.includes('https://streetphare.be'));
  // Application Flutter Web publiée sur GitHub Pages par
  // `.github/workflows/static.yml` : sans cette origine, le navigateur
  // bloquerait tous les appels API de l'app hébergée.
  assert.ok(config.corsAllowedOrigins.includes('https://deolin.github.io'));
});

test('CORS : origine autorisée acceptée, origine inconnue refusée (et signalée)', () => {
  const rejected = [];
  const opts = buildCorsOptions({ allowLocalhost: false, onRejected: (o) => rejected.push(o) });

  const decide = (origin) => new Promise((resolve) => opts.origin(origin, (_err, ok) => resolve(ok)));

  return (async () => {
    assert.equal(await decide('https://streetphare.be'), true);
    assert.equal(await decide('https://streetphare.ddns.net'), true);
    assert.equal(await decide('https://evil.example'), false);
    assert.deepEqual(rejected, ['https://evil.example']);
  })();
});

test('CORS : sans en-tête Origin (app mobile, curl, serveur→serveur) → accepté', async () => {
  const opts = buildCorsOptions({ allowLocalhost: false });
  const ok = await new Promise((resolve) => opts.origin(undefined, (_err, value) => resolve(value)));
  assert.equal(ok, true);
});

test('CORS : localhost autorisé en dev, refusé en production', async () => {
  const decide = (opts, origin) => new Promise((resolve) => opts.origin(origin, (_e, ok) => resolve(ok)));

  const dev = buildCorsOptions({ allowLocalhost: true, onRejected: () => {} });
  assert.equal(await decide(dev, 'http://localhost:3000'), true);
  assert.equal(await decide(dev, 'http://127.0.0.1:4000'), true);

  const prod = buildCorsOptions({ allowLocalhost: false, onRejected: () => {} });
  assert.equal(await decide(prod, 'http://localhost:3000'), false);
});

test('CORS (bout en bout) : aucune en-tête ACAO pour une origine tierce', async () => {
  const app = express();
  app.use(cors(buildCorsOptions({ allowLocalhost: false, onRejected: () => {} })));
  app.get('/ping', (req, res) => res.json({ ok: true }));

  await withServer(app, async (base) => {
    const evil = await fetch(`${base}/ping`, { headers: { Origin: 'https://evil.example' } });
    assert.equal(evil.headers.get('access-control-allow-origin'), null,
      "aucune en-tête CORS ne doit être renvoyée à une origine tierce");

    const allowed = await fetch(`${base}/ping`, { headers: { Origin: 'https://streetphare.be' } });
    assert.equal(allowed.headers.get('access-control-allow-origin'), 'https://streetphare.be');
  });
});

// ── Limites de corps de requête ───────────────────────────────────────────

test('bodyParsers : limite par défaut 256 Ko, limite élargie 1 Mo', () => {
  assert.equal(DEFAULT_BODY_LIMIT, '256kb');
  assert.equal(LARGE_BODY_LIMIT, '1mb');
});

test('isLargeBodyPath : seules les routes de rattrapage sont élargies', () => {
  assert.equal(isLargeBodyPath({ path: '/api/sync-push' }), true);
  assert.equal(isLargeBodyPath({ path: '/api/sync/full' }), true);
  assert.equal(isLargeBodyPath({ path: '/api/bug-reports' }), true);
  assert.equal(isLargeBodyPath({ path: '/api/bug-reports/abc123' }), true);
  // Tout le reste reste à la limite basse.
  assert.equal(isLargeBodyPath({ path: '/api/alerts' }), false);
  assert.equal(isLargeBodyPath({ path: '/api/sync' }), false);
  assert.equal(isLargeBodyPath({ path: '/api/ping' }), false);
});

test('bodyParsers (bout en bout) : 413 JSON au dépassement, élargi sur /api/bug-reports', async () => {
  const app = express();
  // Limites réduites pour un test rapide et déterministe.
  installBodyParsers(app, { defaultLimit: '1kb', largeLimit: '4kb' });
  app.post('/api/alerts', (req, res) => res.json({ ok: true }));
  app.post('/api/bug-reports', (req, res) => res.json({ ok: true }));

  const post = (url, payload) => fetch(url, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: payload,
  });

  await withServer(app, async (base) => {
    const twoKb = JSON.stringify({ data: 'x'.repeat(2048) });
    const sixKb = JSON.stringify({ data: 'x'.repeat(6144) });

    // Route normale : au-delà de 1 Ko → 413 explicite.
    const tooBig = await post(`${base}/api/alerts`, twoKb);
    assert.equal(tooBig.status, 413);
    const tooBigBody = await tooBig.json();
    assert.equal(tooBigBody.code, 'PAYLOAD_TOO_LARGE');
    assert.equal(tooBigBody.limit, '1kb');

    // Route élargie : 2 Ko passe, 6 Ko est refusé.
    const okLarge = await post(`${base}/api/bug-reports`, twoKb);
    assert.equal(okLarge.status, 200);

    const tooBigLarge = await post(`${base}/api/bug-reports`, sixKb);
    assert.equal(tooBigLarge.status, 413);
    const tooBigLargeBody = await tooBigLarge.json();
    assert.equal(tooBigLargeBody.limit, '4kb');

    // JSON malformé → 400 JSON (et non une page HTML).
    const malformed = await post(`${base}/api/alerts`, '{ "data": ');
    assert.equal(malformed.status, 400);
    assert.deepEqual(await malformed.json(), { error: 'JSON invalide' });
  });
});

// ── Proxy de tuiles : validation z/x/y ────────────────────────────────────

test('parseTileCoords : accepte des coordonnées valides', () => {
  assert.deepEqual(parseTileCoords('12', '2048', '1361'), { z: 12, x: 2048, y: 1361 });
  assert.deepEqual(parseTileCoords('0', '0', '0'), { z: 0, x: 0, y: 0 });
  const max = 2 ** MAX_ZOOM - 1;
  assert.deepEqual(parseTileCoords(String(MAX_ZOOM), String(max), String(max)),
    { z: MAX_ZOOM, x: max, y: max });
});

test('parseTileCoords : refuse toute valeur hors schéma', () => {
  // z hors bornes
  assert.equal(parseTileCoords('20', '0', '0'), null);
  assert.equal(parseTileCoords('-1', '0', '0'), null);
  // x/y hors du domaine 2^z (z=2 → 0..3)
  assert.equal(parseTileCoords('2', '4', '0'), null);
  assert.equal(parseTileCoords('2', '0', '4'), null);
  // z=0 → seule la tuile (0,0) existe
  assert.equal(parseTileCoords('0', '1', '0'), null);
  // Formes non canoniques / injection dans le chemin amont
  assert.equal(parseTileCoords('..', '0', '0'), null);
  assert.equal(parseTileCoords('1e2', '0', '0'), null);
  assert.equal(parseTileCoords(' 3', '0', '0'), null);
  assert.equal(parseTileCoords('+3', '0', '0'), null);
  assert.equal(parseTileCoords('3', '../x', '0'), null);
  assert.equal(parseTileCoords('3', '0', '0.png'), null);
  assert.equal(parseTileCoords('', '0', '0'), null);
});

test('route /tiles : 400 pour des coordonnées invalides (aucun appel amont)', async () => {
  const app = express();
  app.use('/tiles', tileRoutes);

  await withServer(app, async (base) => {
    const bad = await fetch(`${base}/tiles/0/1/0.png`);
    assert.equal(bad.status, 400);
    assert.match((await bad.json()).error, /Coordonnées de tuile invalides/);

    const injection = await fetch(`${base}/tiles/abc/0/0.png`);
    assert.equal(injection.status, 400);
  });
});

