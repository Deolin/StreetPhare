// server/test/alert_display_reset.test.js
//
// Comportement métier : « lors d'une confirmation, le temps d'apparition
// du signalement est RESET ».
//
// Côté serveur, l'ancre de la fenêtre d'affichage est
// `max(createdAt, lastVoteAt)` : une confirmation positive (vote,
// vérification de proximité, fusion) repousse l'expiration du TTL métier,
// si bien qu'un signalement confirmé ne disparaît plus à l'expiration de
// son TTL initial.
//
// Lancement : node --test server/test/alert_display_reset.test.js

const path = require('path');
const os = require('os');
const fs = require('fs');

// Base ISOLÉE : ne jamais toucher au vrai server/data/store.json.
const STORE_FILE = path.join(
  os.tmpdir(), `streetphare-display-reset-test-${process.pid}.json`,
);
process.env.STORE_PATH = STORE_FILE;

const test = require('node:test');
const { after, beforeEach } = require('node:test');
const assert = require('node:assert/strict');
const store = require('../src/store.js');

const minutesAgo = (m) => new Date(Date.now() - m * 60 * 1000).toISOString();

function makeAlert(id, overrides = {}) {
  return {
    id,
    type: 'police',
    lat: 50.48263,
    lng: 4.53903,
    status: 'pending',
    votes: [],
    ...overrides,
  };
}

beforeEach(() => {
  store.alerts = [];
  store.tombstones = [];
});

test('alertDisplayOriginMs = max(createdAt, lastVoteAt)', () => {
  const createdAt = '2026-01-01T12:00:00.000Z';
  const lastVoteAt = '2026-01-01T12:05:00.000Z';

  assert.equal(
    store.alertDisplayOriginMs({ createdAt }),
    new Date(createdAt).getTime(),
  );
  assert.equal(
    store.alertDisplayOriginMs({ createdAt, lastVoteAt }),
    new Date(lastVoteAt).getTime(),
  );
  // Un `lastVoteAt` antérieur (réplication tardive) ne fait pas reculer l'ancre.
  assert.equal(
    store.alertDisplayOriginMs({
      createdAt: lastVoteAt,
      lastVoteAt: createdAt,
    }),
    new Date(lastVoteAt).getTime(),
  );
});

test('TTL statique (1 min) : un signalement non confirmé disparaît', () => {
  store.addAlert(
    makeAlert('s1', {
      status: 'validated',
      votes: ['u1', 'u2', 'u3'],
      createdAt: minutesAgo(5),
      lastVoteAt: minutesAgo(5),
    }),
  );
  assert.equal(store.getActiveAlerts().some((a) => a.id === 's1'), false);
});

test('confirmation : le TTL repart → le signalement redevient actif', () => {
  store.addAlert(
    makeAlert('s2', {
      status: 'validated',
      votes: ['u1', 'u2', 'u3'],
      createdAt: minutesAgo(5),
      lastVoteAt: minutesAgo(5),
    }),
  );
  assert.equal(store.getActiveAlerts().some((a) => a.id === 's2'), false);

  // Confirmation de proximité (vote OUI) → lastVoteAt = maintenant.
  const res = store.recordValidationVote('s2', 'u4', true);
  assert.equal(res.purged, false);
  assert.equal(
    store.getActiveAlerts().some((a) => a.id === 's2'),
    true,
    'un signalement confirmé doit rester affiché (TTL remis à zéro)',
  );
});

test('re-confirmation par un votant déjà compté : lastVoteAt est rafraîchi', () => {
  const alert = store.addAlert(
    makeAlert('s3', {
      status: 'validated',
      votes: ['u1', 'u2', 'u3'],
      createdAt: minutesAgo(5),
      lastVoteAt: minutesAgo(5),
    }),
  );
  assert.equal(store.getActiveAlerts().some((a) => a.id === 's3'), false);

  store.recordValidationVote('s3', 'u1', true);
  assert.ok(
    new Date(alert.lastVoteAt).getTime() > new Date(minutesAgo(5)).getTime(),
  );
  assert.equal(store.getActiveAlerts().some((a) => a.id === 's3'), true);
});

test('purgeExpiredPendingAlerts : un pending confirmé récemment est conservé', () => {
  store.addAlert(
    makeAlert('p1', {
      votes: ['u1'],
      createdAt: minutesAgo(45),
      lastVoteAt: minutesAgo(45),
    }),
  );
  store.addAlert(
    makeAlert('p2', {
      votes: ['u1', 'u2'],
      createdAt: minutesAgo(45),
      lastVoteAt: minutesAgo(1),
    }),
  );

  const removed = store.purgeExpiredPendingAlerts();
  const ids = store.alerts.map((a) => a.id);
  assert.equal(removed, 1);
  assert.equal(ids.includes('p1'), false, 'pending jamais confirmé → purgé');
  assert.equal(ids.includes('p2'), true, 'pending confirmé → conservé');
  assert.ok(store.isTombstoned('p1'));
});

test('réplication : un lastVoteAt plus ancien ne fait pas reculer la fenêtre', () => {
  const recent = new Date().toISOString();
  store.addAlert(makeAlert('r1', { votes: ['u1'], lastVoteAt: recent }));
  // Copie obsolète venue d'un Backup.
  store.addAlert(
    makeAlert('r1', {
      votes: ['u1'],
      lastVoteAt: minutesAgo(10),
    }),
  );
  const alert = store.alerts.find((a) => a.id === 'r1');
  assert.equal(alert.lastVoteAt, recent);
});

test('mergeNearbyIdentical (nouveau signalement identique) → fenêtre repoussée', () => {
  store.addAlert(
    makeAlert('m1', {
      votes: ['u1'],
      createdAt: minutesAgo(6),
      lastVoteAt: minutesAgo(6),
    }),
  );
  const before = store.alerts[0].lastVoteAt;
  const merged = store.mergeNearbyIdentical(makeAlert('m2', { votes: ['u2'] }));
  assert.ok(merged);
  assert.ok(new Date(merged.lastVoteAt).getTime() > new Date(before).getTime());
});

after(() => {
  if (store._saveTimer) {
    clearTimeout(store._saveTimer);
    store._saveTimer = null;
  }
  try {
    fs.unlinkSync(STORE_FILE);
  } catch (_) {}
});
