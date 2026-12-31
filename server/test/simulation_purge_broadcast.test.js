// server/test/simulation_purge_broadcast.test.js
//
// Non-régression : lors de la purge de la simulation, chaque signalement
// simulé supprimé doit être rediffusé en `report_deleted` (dashboard admin
// ET clients mobiles). Sans cela, les marqueurs restaient affichés sur les
// cartes alors que les signalements avaient disparu de la liste (jusqu'au
// prochain rafraîchissement / à l'expiration du TTL).
//
// Lancement : node --test server/test/simulation_purge_broadcast.test.js

const path = require('path');
const os = require('os');
const fs = require('fs');

// Base ISOLÉE : ne jamais toucher au vrai server/data/store.json.
process.env.STORE_PATH = path.join(
  os.tmpdir(), `streetphare-sim-purge-test-${process.pid}.json`,
);
process.env.NODE_ENV = 'test';

const test = require('node:test');
const { after } = require('node:test');
const assert = require('node:assert/strict');

const store = require('../src/store.js');
const broadcastService = require('../src/services/broadcast.js');
const simulation = require('../src/services/simulation.js');

const adminMessages = [];
const meshMessages = [];

broadcastService.setAdminBroadcaster((type, payload = {}) => {
  adminMessages.push({ type, ...payload });
});
broadcastService.setMeshBroadcaster((type, payload = {}) => {
  meshMessages.push({ kind: type, ...payload });
});

test('purge : les signalements simulés sont rediffusés en report_deleted', () => {
  store.alerts = [];
  store.tombstones = [];

  const sim1 = simulation.generateAlert('police', 50.48, 4.54, '[SIM] test 1');
  const sim2 = simulation.generateAlert('danger', 50.49, 4.55, '[SIM] test 2');
  // Un signalement réel ne doit jamais être touché par la purge.
  store.addAlert({
    id: 'real-1',
    type: 'police',
    lat: 50.5,
    lng: 4.6,
    votes: ['u1'],
    status: 'pending',
  });

  adminMessages.length = 0;
  meshMessages.length = 0;

  const removed = simulation.purge();

  assert.equal(removed.alerts, 2, 'seuls les 2 signalements simulés sont purgés');
  assert.equal(store.alerts.some((a) => a.id === 'real-1'), true,
    'le signalement réel est conservé');

  const expected = [sim1.id, sim2.id].sort();
  const adminDeletes = adminMessages
    .filter((m) => m.type === 'report_deleted')
    .map((m) => m.id)
    .sort();
  assert.deepEqual(adminDeletes, expected,
    'le dashboard admin reçoit un report_deleted par signalement simulé');

  const meshDeletes = meshMessages
    .filter((m) => m.kind === 'report_deleted')
    .map((m) => m.id)
    .sort();
  assert.deepEqual(meshDeletes, expected,
    'les clients mobiles reçoivent aussi le report_deleted');
});

test('purge : sans signalement simulé, aucun report_deleted parasite', () => {
  store.alerts = [];
  store.addAlert({
    id: 'real-2',
    type: 'police',
    lat: 50.5,
    lng: 4.6,
    votes: ['u1'],
    status: 'pending',
  });

  adminMessages.length = 0;
  meshMessages.length = 0;

  const removed = simulation.purge();

  assert.equal(removed.alerts, 0);
  assert.equal(adminMessages.filter((m) => m.type === 'report_deleted').length, 0);
  assert.equal(meshMessages.filter((m) => m.kind === 'report_deleted').length, 0);
  assert.equal(store.alerts.some((a) => a.id === 'real-2'), true);
});

after(() => {
  if (store._saveTimer) {
    clearTimeout(store._saveTimer);
    store._saveTimer = null;
  }
  try {
    fs.unlinkSync(process.env.STORE_PATH);
  } catch (_) {}
});
