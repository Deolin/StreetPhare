// server/test/peer_mesh_count.test.js
//
// Comptage « Pairs / Mesh » du dashboard d'administration.
//
// Règle métier (fenêtre de confirmation : 1 minute) :
//   * chaque appareil envoie la liste des pairs auxquels il est DIRECTEMENT
//     connecté (Bluetooth / Wi-Fi) — `POST /api/mesh/peers` ;
//   * chaque LISTE de pairs dédoublonnée et confirmée < 1 min = 1 « mesh » ;
//   * chaque APPAREIL UNIQUE confirmé < 1 min = 1 « pair » : le déclarant ET
//     les ids qu'il déclare (union dédoublonnée).
//
// ⚠️ Le dashboard compte donc TOUS les appareils uniques : un appareil seul
// (liste vide) = 1 pair (lui-même) et 0 mesh. Deux appareils A↔B se
// déclarent mutuellement (A → [B], B → [A]) → 2 pairs.
// (Dans l'application, le compteur `PeerCounterService.value` ne compte que
// les AUTRES appareils : un appareil isolé y affiche 0.)
//
// Lancement : node --test server/test/peer_mesh_count.test.js

const test = require('node:test');
const assert = require('node:assert/strict');

const express = require('express');

const store = require('../src/store');
const apiRouter = require('../src/routes/api');

/// Remet le registre des déclarations à zéro entre deux scénarios.
function resetReports() {
  store.peerReports.clear();
}

test.beforeEach(resetReports);
test.afterEach(resetReports);

// ── Logique de comptage (store) ──────────────────────────────────────────

test('une liste déclarée = 1 mesh, tous les appareils uniques = les pairs', () => {
  // A est connecté à B (BLE) et C (Wi-Fi).
  store.recordPeerList('sp-a', ['sp-b', 'sp-c']);

  const stats = store.getMeshStats();
  assert.equal(stats.meshes, 1, 'une seule liste → 1 mesh');
  // Appareils uniques = A (déclarant) + B + C.
  assert.equal(stats.peers, 3);
  assert.equal(store.getMeshCount(), 1);
  assert.equal(store.getReportedPeerCount(), 3);
});

test('deux appareils reliés A↔B : 2 pairs, 2 listes distinctes', () => {
  store.recordPeerList('sp-a', ['sp-b']);
  store.recordPeerList('sp-b', ['sp-a']);
  // {B} et {A} sont deux listes différentes → 2 meshes ; appareils = {A, B}.
  assert.deepEqual(store.getMeshStats(), { meshes: 2, peers: 2 });
});

test('liste dédoublonnée : doublons et ordre indifférents', () => {
  // Doublons dans la liste déclarée.
  store.recordPeerList('sp-a', ['sp-b', 'sp-b', 'sp-c', 'sp-b']);
  assert.deepEqual(store.getMeshStats(), { meshes: 1, peers: 3 });

  // Même liste dans un autre ordre, déclarée par un autre appareil :
  // c'est LA MÊME liste dédoublonnée → toujours 1 seul mesh.
  store.recordPeerList('sp-d', ['sp-c', 'sp-b']);
  assert.deepEqual(store.getMeshStats(), { meshes: 1, peers: 4 },
    'la liste {B,C} reste un seul mesh ; D est un appareil unique de plus');

  // Liste différente → nouveau mesh.
  store.recordPeerList('sp-e', ['sp-b']);
  assert.deepEqual(store.getMeshStats(), { meshes: 2, peers: 5 });
});

test('rappel d\'une même liste par le même appareil : un seul mesh', () => {
  store.recordPeerList('sp-a', ['sp-b']);
  store.recordPeerList('sp-a', ['sp-b']);
  store.recordPeerList('sp-a', ['sp-b', 'sp-b']);
  assert.deepEqual(store.getMeshStats(), { meshes: 1, peers: 2 });
});

test('appareil seul (liste vide) : 1 pair (lui-même), aucun mesh', () => {
  store.recordPeerList('sp-solo', []);
  assert.deepEqual(store.getMeshStats(), { meshes: 0, peers: 1 });

  // Trois appareils isolés : 3 appareils uniques, toujours aucun mesh.
  store.recordPeerList('sp-solo2', []);
  store.recordPeerList('sp-solo3', []);
  assert.deepEqual(store.getMeshStats(), { meshes: 0, peers: 3 });
});

test('auto-référence et identifiants inutiles ignorés', () => {
  // `sp-a` dans sa propre liste ne crée pas de doublon : A est déjà compté
  // comme déclarant.
  store.recordPeerList('sp-a', ['sp-a', 'unknown', 'anonymous', 'admin', 'sim_bot', '', '  sp-b  ', 42, null]);
  assert.deepEqual(store.getMeshStats(), { meshes: 1, peers: 2 },
    'appareils uniques = {sp-a (déclarant), sp-b}');
});

test('confirmation valable 1 minute puis oubliée', () => {
  const t0 = 1_000_000_000;
  // Déclaration « datée » de t0.
  store.recordPeerList('sp-a', ['sp-b']);
  store.peerReports.get('sp-a').at = t0;

  // 30 s plus tard : toujours confirmé.
  assert.deepEqual(store.getMeshStats(t0 + 30_000), { meshes: 1, peers: 2 });
  // 59 s : toujours confirmé.
  assert.deepEqual(store.getMeshStats(t0 + 59_000), { meshes: 1, peers: 2 });
  // 61 s : confirmation expirée → plus de mesh ni de pair.
  assert.deepEqual(store.getMeshStats(t0 + 61_000), { meshes: 0, peers: 0 });
  assert.equal(store.peerReports.size, 0, 'la déclaration expirée est purgée');
});

test('un appareil qui re-confirme reste compté (fenêtre glissante)', () => {
  const t0 = 1_000_000_000;
  store.recordPeerList('sp-a', ['sp-b']);
  store.peerReports.get('sp-a').at = t0;
  // A re-déclare 50 s plus tard (B, lui, ne re-confirme pas).
  store.recordPeerList('sp-a', ['sp-b']);
  store.peerReports.get('sp-a').at = t0 + 50_000;

  // À t0+80s : la 1re déclaration serait périmée, la 2e est fraîche.
  assert.deepEqual(store.getMeshStats(t0 + 80_000), { meshes: 1, peers: 2 });
});

test('identifiant de déclarant invalide refusé', () => {
  assert.equal(store.recordPeerList('', ['sp-b']), false);
  assert.equal(store.recordPeerList('   ', ['sp-b']), false);
  assert.equal(store.recordPeerList(null, ['sp-b']), false);
  assert.equal(store.recordPeerList('unknown', ['sp-b']), false);
  assert.equal(store.recordPeerList('sp-a', ['sp-b']), true);
});

// ── Route HTTP POST /api/mesh/peers ──────────────────────────────────────

let server;
let baseUrl;

test.before(() => new Promise((resolve) => {
  const app = express();
  app.use(express.json({ limit: '1mb' }));
  app.use('/api', apiRouter);
  server = app.listen(0, '127.0.0.1', () => {
    baseUrl = `http://127.0.0.1:${server.address().port}`;
    resolve();
  });
}));

test.after(() => new Promise((resolve) => { server.close(resolve); }));

async function postPeers(body) {
  const res = await fetch(`${baseUrl}/api/mesh/peers`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
  let json = null;
  try { json = await res.json(); } catch (_) { /* réponse non JSON */ }
  return { status: res.status, body: json };
}

test('POST /api/mesh/peers : déclare la liste et renvoie le comptage', async () => {
  resetReports();

  const r1 = await postPeers({ peerId: 'sp-a', peers: ['sp-b', 'sp-c'] });
  assert.equal(r1.status, 200);
  assert.equal(r1.body.ok, true);
  assert.equal(r1.body.meshes, 1);
  assert.equal(r1.body.peers, 3, 'appareils uniques = A, B et C');

  // Un second appareil avec une liste différente → 2 meshes.
  const r2 = await postPeers({ peerId: 'sp-d', peers: ['sp-b'] });
  assert.equal(r2.status, 200);
  assert.equal(r2.body.meshes, 2);
  assert.equal(r2.body.peers, 4, 'appareils uniques = A, B, C et D');
});

test('POST /api/mesh/peers : payload invalide rejeté', async () => {
  resetReports();

  assert.equal((await postPeers({ peers: ['sp-b'] })).status, 400, 'peerId manquant');
  assert.equal((await postPeers({ peerId: '  ', peers: [] })).status, 400, 'peerId vide');
  assert.equal((await postPeers({ peerId: 'sp-a', peers: 'sp-b' })).status, 400, 'peers non tableau');
  assert.equal((await postPeers({ peerId: 'unknown', peers: ['sp-b'] })).status, 400, 'peerId réservé');

  // Liste vide acceptée : appareil en ligne, seul → 1 pair (lui), 0 mesh.
  const ok = await postPeers({ peerId: 'sp-a' });
  assert.equal(ok.status, 200);
  assert.equal(ok.body.meshes, 0);
  assert.equal(ok.body.peers, 1);
});

test('métriques et /api/status exposent meshCount et peerCount', async () => {
  resetReports();
  await postPeers({ peerId: 'sp-a', peers: ['sp-b', 'sp-c'] });

  const metrics = store.getMetrics();
  assert.equal(metrics.meshCount, 1);
  assert.equal(metrics.peerCount, 3);
  assert.equal(store.getConnectionsInfo().meshCount, 1);
  assert.equal(store.getConnectionsInfo().peerCount, 3);

  const res = await fetch(`${baseUrl}/api/status`);
  const status = await res.json();
  assert.equal(status.meshCount, 1);
  assert.equal(status.peerCount, 3);
});
